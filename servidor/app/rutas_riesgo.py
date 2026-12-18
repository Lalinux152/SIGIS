"""Opciones de ruta rápida, segura y mixta usando el índice 2022-2025.

Una sola ruta óptima solo si la de menor riesgo es también la más corta.
En cualquier otro caso se muestran las opciones. Se descartan vueltas,
pasos repetidos por el mismo lugar y recorridos alargados.
"""

from __future__ import annotations

import json
import math
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime
from zoneinfo import ZoneInfo

UMBRAL_METROS = 75.0
PASO_MUESTRA_M = 80.0
MAX_MUESTRAS = 140
RADIO_REPETICION_M = 50.0
SEPARACION_REPETICION_M = 200.0
RETROCESO_MAX_M = 750.0
FACTOR_LARGO = 1.85
TABLA_PERFIL_TRAMO = "perfil_siniestro_tramo_rm"

COLORES = {
    "bajo": "bajo",
    "moderado": "medio",
    "medio": "medio",
    "alto": "alto",
    "muy_alto": "alto",
}


# Las franjas del índice son horas de Chile. Con el reloj local del servidor,
# uno instalado en la nube (casi siempre en UTC) correría las franjas 3 o 4 h.
ZONA_HORARIA = ZoneInfo("America/Santiago")


def ahora_en_santiago() -> datetime:
    return datetime.now(ZONA_HORARIA)


def ventana_temporal(ahora: datetime) -> tuple[str, str]:
    tipo = "laboral" if ahora.weekday() < 5 else "fin_semana"
    hora = ahora.hour
    if 6 <= hora <= 11:
        franja = "06_11"
    elif 12 <= hora <= 17:
        franja = "12_17"
    elif 18 <= hora <= 21:
        franja = "18_21"
    else:
        franja = "22_05"
    return tipo, franja


def metros(a: list[float], b: list[float]) -> float:
    radio = 6_371_000.0
    lat1 = math.radians(a[1])
    lat2 = math.radians(b[1])
    dlat = math.radians(b[1] - a[1])
    dlng = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlng / 2) ** 2
    return 2 * radio * math.asin(min(1.0, math.sqrt(h)))


def muestrear(coordenadas: list[list[float]], paso_m: float = PASO_MUESTRA_M, max_puntos: int = MAX_MUESTRAS) -> list[dict]:
    if len(coordenadas) < 2:
        return []
    total = 0.0
    tramos = []
    for origen, destino in zip(coordenadas, coordenadas[1:]):
        largo = metros(origen, destino)
        tramos.append((origen, destino, largo))
        total += largo
    if total <= 0:
        return [{"lng": coordenadas[0][0], "lat": coordenadas[0][1], "s": 0.0}]
    paso = max(paso_m, total / max(1, max_puntos - 1))
    puntos = [{"lng": coordenadas[0][0], "lat": coordenadas[0][1], "s": 0.0}]
    recorrido = 0.0
    siguiente = paso
    for origen, destino, largo in tramos:
        if largo <= 0:
            continue
        while siguiente <= recorrido + largo + 1e-6:
            t = (siguiente - recorrido) / largo
            if t > 1:
                break
            puntos.append(
                {
                    "lng": origen[0] + (destino[0] - origen[0]) * t,
                    "lat": origen[1] + (destino[1] - origen[1]) * t,
                    "s": siguiente,
                }
            )
            siguiente += paso
        recorrido += largo
    fin = coordenadas[-1]
    if metros([puntos[-1]["lng"], puntos[-1]["lat"]], fin) > 5:
        puntos.append({"lng": fin[0], "lat": fin[1], "s": total})
    return puntos


def nivel_color(nivel: str | None) -> str:
    if not nivel:
        return "bajo"
    return COLORES.get(nivel, "bajo")


def resumir_muestras(muestras: list[dict]) -> dict:
    peso = 0.0
    acumulado = 0.0
    altas: set[int] = set()
    medias: set[int] = set()
    anterior = None
    for muestra in muestras:
        if anterior is not None:
            largo = max(0.0, muestra["s"] - anterior["s"])
            if largo > 0:
                peso += largo
                acumulado += largo * float(muestra.get("indice") or 0)
        tramo = muestra.get("tramo_id")
        color = muestra.get("color") or "bajo"
        if tramo is not None and muestra.get("distancia_m", 0) <= UMBRAL_METROS:
            if color == "alto":
                altas.add(int(tramo))
            elif color == "medio":
                medias.add(int(tramo))
        anterior = muestra
    if peso <= 0 and muestras:
        peso = 1.0
        acumulado = float(muestras[-1].get("indice") or 0)
    riesgo = (acumulado / peso) if peso else 0.0
    return {
        "riesgo": riesgo,
        "zonas_altas": len(altas),
        "zonas_medias": len(medias),
    }


def zona_de_muestra(clase_via: str | None, zona_carabineros: str | None) -> str:
    """Contexto que decide el radio de aviso: autopista, rural o urbana.

    La autopista sale de OSM (motorway). Rural o urbana sale de la zona que
    registró Carabineros en los siniestros del tramo (sql/025), no de
    clase_via_preliminar: esa clase llama 'rural' a toda vía principal.
    """
    if clase_via == "autopista":
        return "autopista"
    if zona_carabineros == "rural":
        return "rural"
    return "urbana"


def _mas_repetido(valores: list[str | None], defecto: str | None) -> str | None:
    """Valor más repetido de un grupo (sin contar vacíos); [defecto] si no hay."""
    conteo: dict[str, int] = {}
    for valor in valores:
        if valor:
            conteo[valor] = conteo.get(valor, 0) + 1
    if not conteo:
        return defecto
    return max(conteo, key=lambda valor: conteo[valor])


def pintar(coordenadas: list[list[float]], muestras: list[dict]) -> list[dict]:
    """Corta la ruta en grupos de igual nivel, en orden de recorrido.

    Cada grupo lleva su zona (urbana, rural o autopista), para que la app
    decida a qué distancia avisar, y el tipo de siniestro más frecuente
    (o None), para mostrarlo en el aviso. También lleva cuántos siniestros
    2022-2025 tienen sus tramos (o None), para el panel de zona al pasar.
    """
    if len(coordenadas) < 2 or not muestras:
        return []
    acc = [0.0]
    for origen, destino in zip(coordenadas, coordenadas[1:]):
        acc.append(acc[-1] + metros(origen, destino))
    niveles = []
    zonas = []
    tipos = []
    cursor = 0
    for s in acc:
        while cursor + 1 < len(muestras) and abs(muestras[cursor + 1]["s"] - s) <= abs(muestras[cursor]["s"] - s):
            cursor += 1
        niveles.append(muestras[cursor].get("color") or "bajo")
        zonas.append(muestras[cursor].get("zona"))
        tipos.append(muestras[cursor].get("tipo"))

    def grupo(nivel: str, coords: list, zonas_g: list, tipos_g: list, desde: float, hasta: float) -> dict:
        return {
            "nivel": nivel,
            "zona": _mas_repetido(zonas_g, "urbana"),
            "tipo": _mas_repetido(tipos_g, None),
            "siniestros": siniestros_de_grupo(muestras, nivel, desde, hasta),
            "coordinates": coords,
        }

    grupos: list[dict] = []
    actual = niveles[0]
    coords = [coordenadas[0]]
    zonas_grupo = [zonas[0]]
    tipos_grupo = [tipos[0]]
    desde = acc[0]
    for coordenada, s, nivel, zona, tipo in zip(coordenadas[1:], acc[1:], niveles[1:], zonas[1:], tipos[1:]):
        coords.append(coordenada)
        if nivel != actual:
            if len(coords) >= 2:
                grupos.append(grupo(actual, coords, zonas_grupo, tipos_grupo, desde, s))
            actual = nivel
            coords = [coordenada]
            zonas_grupo = []
            tipos_grupo = []
            desde = s
        zonas_grupo.append(zona)
        tipos_grupo.append(tipo)
    if len(coords) >= 2:
        grupos.append(grupo(actual, coords, zonas_grupo, tipos_grupo, desde, acc[-1]))
    elif grupos:
        grupos[-1]["coordinates"].append(coords[-1])
    return grupos


def siniestros_de_grupo(muestras: list[dict], nivel: str, desde: float, hasta: float) -> int | None:
    """Siniestros 2022-2025 de los tramos que recorre un grupo de la ruta.

    Suma una vez cada tramo distinto de las muestras del mismo nivel que caen
    en el grupo (con medio paso de margen, porque un grupo corto puede quedar
    entre dos muestras). None si no hay datos.
    """
    margen = PASO_MUESTRA_M / 2
    por_tramo: dict[int, int] = {}
    for muestra in muestras:
        if muestra.get("color") != nivel:
            continue
        if not (desde - margen <= muestra.get("s", -1e9) <= hasta + margen):
            continue
        tramo_id = muestra.get("tramo_id")
        siniestros = muestra.get("siniestros")
        if tramo_id is None or siniestros is None:
            continue
        por_tramo[tramo_id] = int(siniestros)
    return sum(por_tramo.values()) if por_tramo else None


def _xy(origen: list[float], lng: float, lat: float) -> tuple[float, float]:
    cos = math.cos(math.radians(origen[1])) or 1.0
    return (
        (lng - origen[0]) * 111_320 * cos,
        (lat - origen[1]) * 111_320,
    )


def ruta_con_vuelta(coordenadas: list[list[float]]) -> bool:
    """True si el trazo repite una ubicación o se aleja mucho del destino."""
    if len(coordenadas) < 3:
        return False
    puntos = muestrear(coordenadas, paso_m=40, max_puntos=500)
    if len(puntos) < 3:
        return False
    origen = coordenadas[0]
    planos = [(_xy(origen, punto["lng"], punto["lat"]), punto["s"]) for punto in puntos]
    return _repite_ubicacion(planos) or _retrocede(planos)


def _repite_ubicacion(planos: list[tuple[tuple[float, float], float]]) -> bool:
    largo = planos[-1][1]
    celda = RADIO_REPETICION_M
    celdas: dict[tuple[int, int], list[int]] = {}
    for indice, ((x, y), _) in enumerate(planos):
        clave = (math.floor(x / celda), math.floor(y / celda))
        celdas.setdefault(clave, []).append(indice)
    radio2 = RADIO_REPETICION_M ** 2
    for indice, ((x, y), recorrido) in enumerate(planos):
        cx, cy = math.floor(x / celda), math.floor(y / celda)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for otro in celdas.get((cx + dx, cy + dy), []):
                    if otro <= indice:
                        continue
                    (ox, oy), recorrido_otro = planos[otro]
                    if recorrido_otro - recorrido < SEPARACION_REPETICION_M:
                        continue
                    if recorrido <= 70 and recorrido_otro >= largo - 70:
                        continue
                    if (ox - x) ** 2 + (oy - y) ** 2 <= radio2:
                        return True
    return False


def _retrocede(planos: list[tuple[tuple[float, float], float]]) -> bool:
    fx, fy = planos[-1][0]

    def queda(punto: tuple[float, float]) -> float:
        return math.hypot(punto[0] - fx, punto[1] - fy)

    mejor = queda(planos[0][0])
    peor = 0.0
    for (punto, _) in planos:
        distancia = queda(punto)
        if distancia < mejor:
            mejor = distancia
        else:
            peor = max(peor, distancia - mejor)
    return peor >= RETROCESO_MAX_M


def _demasiado_larga(distancia: float, referencia: float) -> bool:
    if referencia <= 0:
        return False
    return distancia > referencia * FACTOR_LARGO


def filtrar_caminos(caminos: list[dict]) -> list[dict]:
    """Quita vueltas, ubicaciones repetidas y recorridos mucho más largos que el más corto."""
    if not caminos:
        return []
    limpias = [camino for camino in caminos if not ruta_con_vuelta(camino["coordenadas"])]
    base = limpias or [min(caminos, key=lambda camino: (camino["distancia_metros"], camino["duracion_segundos"]))]
    corta = min(camino["distancia_metros"] for camino in base)
    utiles = [camino for camino in base if not _demasiado_larga(camino["distancia_metros"], corta)]
    return utiles or [min(base, key=lambda camino: camino["distancia_metros"])]


def _distancia(ruta: dict) -> float:
    if ruta.get("distancia_metros") is not None:
        return float(ruta["distancia_metros"])
    return float(ruta["duracion_segundos"])


def asignar_roles(rutas: list[dict]) -> list[dict]:
    if not rutas:
        return []
    for ruta in rutas:
        ruta.pop("rol", None)
    por_tiempo = sorted(
        rutas,
        key=lambda ruta: (ruta["duracion_segundos"], ruta["riesgo"], _distancia(ruta)),
    )
    por_riesgo = sorted(
        rutas,
        key=lambda ruta: (ruta["riesgo"], _distancia(ruta), ruta["duracion_segundos"]),
    )
    por_distancia = sorted(
        rutas,
        key=lambda ruta: (_distancia(ruta), ruta["riesgo"], ruta["duracion_segundos"]),
    )
    rapida = por_tiempo[0]
    segura = por_riesgo[0]
    corta = por_distancia[0]
    if segura is corta:
        segura["rol"] = "optima"
        return [segura]
    if rapida is segura:
        rapida = next(ruta for ruta in por_tiempo if ruta is not segura)
    resto = [ruta for ruta in rutas if ruta is not segura and ruta is not rapida]
    if resto:
        def balance(ruta: dict) -> float:
            tiempos = [item["duracion_segundos"] for item in rutas]
            riesgos = [item["riesgo"] for item in rutas]
            return _normalizar(ruta["duracion_segundos"], tiempos) + _normalizar(ruta["riesgo"], riesgos)

        min(resto, key=balance)["rol"] = "mixta"
    segura["rol"] = "segura"
    rapida["rol"] = "rapida"
    orden = {"segura": 0, "mixta": 1, "rapida": 2}
    return sorted((ruta for ruta in rutas if ruta.get("rol")), key=lambda ruta: orden[ruta["rol"]])


# Un solo nombre para la ruta de menor riesgo, sea o no la más rápida. En el
# piloto, «Recomendada» y «Ruta óptima (segura y rápida)» parecían cosas
# distintas, y «segura» daba a entender que no había riesgo.
ETIQUETA_MENOR_RIESGO = "Menor riesgo histórico"


def textos(ruta: dict) -> tuple[str, str, str]:
    rol = ruta.get("rol")
    altas = int(ruta.get("zonas_altas") or 0)
    medias = int(ruta.get("zonas_medias") or 0)
    if rol == "optima":
        if altas == 0 and medias == 0:
            detalle = "Sin zonas de riesgo en el trayecto"
        else:
            detalle = f"La más corta y la de menor riesgo · {altas} alta, {medias} media"
        return ETIQUETA_MENOR_RIESGO, "También es la más rápida", detalle
    if rol == "rapida":
        detalle = (
            "Sin zonas de riesgo alto"
            if altas == 0 and medias == 0
            else f"Cruza {altas} zona{'s' if altas != 1 else ''} alta y {medias} media"
        )
        return "Más directa", "Mayor exposición", detalle
    if rol == "mixta":
        return (
            "Mixta",
            "Equilibrio",
            f"Mezcla tiempo y exposición · {altas} alta, {medias} media",
        )
    if altas == 0 and medias == 0:
        detalle = "0 zonas saltadas en el trayecto"
    elif altas == 0:
        detalle = f"Sin zonas altas · cruza {medias} media"
    else:
        detalle = f"La de menor riesgo · {altas} zona alta"
    return ETIQUETA_MENOR_RIESGO, "Menor exposición", detalle


def _normalizar(valor: float, valores: list[float]) -> float:
    piso = min(valores)
    techo = max(valores)
    if techo <= piso:
        return 0.0
    return (valor - piso) / (techo - piso)


def _pasos(route: dict) -> list[dict]:
    pasos = []
    for leg in route.get("legs") or []:
        for step in leg.get("steps") or []:
            maneuver = step.get("maneuver") or {}
            instruccion = str(maneuver.get("instruction") or "").strip()
            if not instruccion:
                continue
            lugar = maneuver.get("location") or [None, None]
            pasos.append(
                {
                    "instruccion": instruccion,
                    "calle": str(step.get("name") or "").strip(),
                    "distancia_metros": float(step.get("distance") or 0),
                    "duracion_segundos": float(step.get("duration") or 0),
                    "lng": lugar[0] if len(lugar) > 1 else None,
                    "lat": lugar[1] if len(lugar) > 1 else None,
                }
            )
    return pasos


def _coordenadas(route: dict) -> list[list[float]]:
    geometry = route.get("geometry") or {}
    crudas = geometry.get("coordinates") or []
    coordenadas = []
    for par in crudas:
        if isinstance(par, list) and len(par) >= 2:
            coordenadas.append([float(par[0]), float(par[1])])
    return coordenadas


def desvio(origen: tuple[float, float], destino: tuple[float, float], lado: int, distancia_m: float = 700) -> tuple[float, float]:
    medio_lng = (origen[0] + destino[0]) / 2
    medio_lat = (origen[1] + destino[1]) / 2
    cos = math.cos(math.radians(medio_lat)) or 1
    metros_x = (destino[0] - origen[0]) * 111_320 * cos
    metros_y = (destino[1] - origen[1]) * 111_320
    norma = math.hypot(metros_x, metros_y) or 1
    perpendicular_x = -metros_y / norma
    perpendicular_y = metros_x / norma
    desplazamiento_x = lado * distancia_m * perpendicular_x
    desplazamiento_y = lado * distancia_m * perpendicular_y
    return (
        medio_lng + desplazamiento_x / (111_320 * cos),
        medio_lat + desplazamiento_y / 111_320,
    )


def _parecida(una: dict, otra: dict) -> bool:
    return (
        abs(una["duracion_segundos"] - otra["duracion_segundos"]) < 25
        and abs(una["distancia_metros"] - otra["distancia_metros"]) < 120
    )


def _alternativa_util(candidato: dict, caminos: list[dict]) -> bool:
    if any(_parecida(candidato, existente) for existente in caminos):
        return False
    if ruta_con_vuelta(candidato["coordenadas"]):
        return False
    referencia = [camino for camino in caminos if not ruta_con_vuelta(camino["coordenadas"])] or caminos
    corta = min(camino["distancia_metros"] for camino in referencia)
    return not _demasiado_larga(candidato["distancia_metros"], corta)


def pedir_caminos(token: str, puntos: list[tuple[float, float]], perfil: str) -> list[dict]:
    trazo = ";".join(f"{lng:.6f},{lat:.6f}" for lng, lat in puntos)
    query = urllib.parse.urlencode(
        {
            "alternatives": "true",
            "geometries": "geojson",
            "overview": "full",
            "steps": "true",
            "language": "es",
            "access_token": token,
        }
    )
    url = f"https://api.mapbox.com/directions/v5/mapbox/{perfil}/{trazo}?{query}"
    pedido = urllib.request.Request(url, headers={"User-Agent": "sigis"})
    try:
        with urllib.request.urlopen(pedido, timeout=20) as respuesta:
            cuerpo = json.loads(respuesta.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detalle = exc.read().decode("utf-8", errors="replace")
        try:
            mensaje = json.loads(detalle).get("message") or detalle
        except json.JSONDecodeError:
            mensaje = detalle
        raise RuntimeError(mensaje or f"Mapbox respondió {exc.code}") from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"No llegué a Mapbox. {exc.reason}") from exc
    if cuerpo.get("code") not in (None, "Ok"):
        if cuerpo.get("code") == "NoRoute":
            raise RuntimeError("No hay un camino entre esos dos puntos.")
        raise RuntimeError(cuerpo.get("message") or "Mapbox no pudo trazar la ruta.")
    rutas = []
    for route in cuerpo.get("routes") or []:
        coordenadas = _coordenadas(route)
        if len(coordenadas) < 2:
            continue
        rutas.append(
            {
                "distancia_metros": float(route.get("distance") or 0),
                "duracion_segundos": float(route.get("duration") or 0),
                "coordenadas": coordenadas,
                "pasos": _pasos(route),
            }
        )
    if not rutas:
        raise RuntimeError("Mapbox no devolvió un camino.")
    return rutas[:3]


def puntuar_ruta(cur, coordenadas: list[list[float]], tipo_dia: str, franja: str) -> dict:
    muestras = muestrear(coordenadas)
    if not muestras:
        raise RuntimeError("La ruta no tiene trazo.")
    ids = list(range(len(muestras)))
    lngs = [muestra["lng"] for muestra in muestras]
    lats = [muestra["lat"] for muestra in muestras]
    # Zona urbana/rural de Carabineros (sql/025). Sin la tabla, todo queda
    # urbano salvo las autopistas: el aviso sale más cerca, no se pierde.
    cur.execute("SELECT to_regclass(%s) IS NOT NULL AS existe", (TABLA_PERFIL_TRAMO,))
    fila_perfil = cur.fetchone()
    hay_perfil = bool(fila_perfil["existe"] if isinstance(fila_perfil, dict) else fila_perfil[0])
    zona_sql = (
        "pf.zona_predominante, pf.tipo_predominante, COALESCE(pf.siniestros_total, 0) AS siniestros_total"
        if hay_perfil
        else "NULL::text AS zona_predominante, NULL::text AS tipo_predominante, NULL::int AS siniestros_total"
    )
    join_perfil = f"LEFT JOIN {TABLA_PERFIL_TRAMO} pf ON pf.tramo_id = v.id" if hay_perfil else ""
    cur.execute(
        f"""
        WITH puntos AS (
          SELECT i, ST_SetSRID(ST_MakePoint(lng, lat), 4326) AS geom
          FROM unnest(%s::int[], %s::float8[], %s::float8[]) AS p(i, lng, lat)
        )
        SELECT
          p.i,
          v.id AS tramo_id,
          v.clase_via_preliminar,
          {zona_sql},
          ST_Distance(v.geom::geography, p.geom::geography) AS distancia_m,
          d.indice_0_1,
          d.nivel_4
        FROM puntos p
        JOIN LATERAL (
          SELECT c.id, c.geom, c.clase_via_preliminar
          FROM red_vial_osm_rm_clasificada c
          ORDER BY c.geom <-> p.geom
          LIMIT 1
        ) v ON true
        LEFT JOIN indice_tramo_ventana_rm d
          ON d.tramo_id = v.id
         AND d.tipo_dia = %s
         AND d.franja_horaria = %s
        {join_perfil}
        ORDER BY p.i
        """,
        (ids, lngs, lats, tipo_dia, franja),
    )
    por_indice = {int(fila["i"]): fila for fila in cur.fetchall()}
    for i, muestra in enumerate(muestras):
        fila = por_indice.get(i) or {}
        distancia = float(fila["distancia_m"]) if fila.get("distancia_m") is not None else 1e9
        muestra["distancia_m"] = distancia
        muestra["tipo"] = fila.get("tipo_predominante") if distancia <= UMBRAL_METROS else None
        muestra["siniestros"] = fila.get("siniestros_total") if distancia <= UMBRAL_METROS else None
        muestra["zona"] = (
            zona_de_muestra(fila.get("clase_via_preliminar"), fila.get("zona_predominante"))
            if distancia <= UMBRAL_METROS
            else None
        )
        if distancia <= UMBRAL_METROS and fila.get("indice_0_1") is not None:
            muestra["indice"] = float(fila["indice_0_1"])
            muestra["nivel"] = fila.get("nivel_4") or "bajo"
            muestra["tramo_id"] = int(fila["tramo_id"]) if fila.get("tramo_id") is not None else None
        else:
            muestra["indice"] = 0.0
            muestra["nivel"] = "bajo"
            muestra["tramo_id"] = None
        muestra["color"] = nivel_color(muestra["nivel"])
    resumen = resumir_muestras(muestras)
    return {
        "riesgo": resumen["riesgo"],
        "zonas_altas": resumen["zonas_altas"],
        "zonas_medias": resumen["zonas_medias"],
        "tramos": pintar(coordenadas, muestras),
    }


def _opcion_red(origen_lng: float, origen_lat: float, destino_lng: float, destino_lat: float) -> dict:
    from .red import RedError, envolver_opcion, obtener_red, planificar_puntos

    try:
        plan = planificar_puntos(obtener_red(), origen_lat, origen_lng, destino_lat, destino_lng)
    except RedError as exc:
        return {"ok": False, "paso": "red", "detalle": str(exc)}
    except Exception as exc:
        return {"ok": False, "paso": "red", "detalle": f"No pude armar el recorrido RED. {exc}"}
    return envolver_opcion(plan)


def calcular_opciones(
    *,
    origen_lng: float,
    origen_lat: float,
    destino_lng: float,
    destino_lat: float,
    perfil: str,
    conninfo: str,
    token: str,
    ahora: datetime | None = None,
) -> dict:
    import psycopg
    from psycopg.rows import dict_row

    perfil = (perfil or "auto").strip().lower()
    if perfil in {"red", "bus", "metro"}:
        return _opcion_red(origen_lng, origen_lat, destino_lng, destino_lat)
    if perfil not in {"auto", "pie"}:
        return {"ok": False, "paso": "filtro", "detalle": "Perfil inválido. Usa auto, pie o red."}
    for valor, nombre in (
        (origen_lng, "origen"),
        (destino_lng, "destino"),
    ):
        if valor < -180 or valor > 180:
            return {"ok": False, "paso": "filtro", "detalle": f"Longitud de {nombre} fuera de rango."}
    for valor, nombre in (
        (origen_lat, "origen"),
        (destino_lat, "destino"),
    ):
        if valor < -90 or valor > 90:
            return {"ok": False, "paso": "filtro", "detalle": f"Latitud de {nombre} fuera de rango."}
    if not token:
        return {
            "ok": False,
            "paso": "mapbox",
            "detalle": "Falta ACCESSTOKEN en servidor/.env para calcular las rutas.",
        }

    momento = ahora or ahora_en_santiago()
    tipo_dia, franja = ventana_temporal(momento)
    mapas = ["walking"] if perfil == "pie" else ["driving-traffic", "driving"]
    extremos = [(origen_lng, origen_lat), (destino_lng, destino_lat)]
    caminos = None
    codigo_usado = mapas[0]
    error = None
    for codigo in mapas:
        try:
            caminos = pedir_caminos(token, extremos, codigo)
            codigo_usado = codigo
            break
        except RuntimeError as exc:
            error = str(exc)
    if not caminos:
        return {"ok": False, "paso": "mapbox", "detalle": error or "No pude trazar la ruta."}
    caminos = filtrar_caminos(caminos)
    if len(caminos) < 3:
        for lado in (1, -1):
            if len(caminos) >= 3:
                break
            via = desvio(extremos[0], extremos[1], lado)
            try:
                extra = pedir_caminos(token, [extremos[0], via, extremos[1]], codigo_usado)
            except RuntimeError:
                continue
            for candidato in extra:
                if not _alternativa_util(candidato, caminos):
                    continue
                caminos.append(candidato)
                break
    caminos = filtrar_caminos(caminos)

    try:
        conn = psycopg.connect(conninfo)
    except Exception as exc:
        return {"ok": False, "paso": "postgres", "detalle": f"No se pudo conectar a la base. {exc}"}

    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET statement_timeout = '40s'")
            try:
                cur.execute(
                    """
                    SELECT version_indice, COUNT(*)::int AS n
                    FROM indice_tramo_ventana_rm
                    WHERE tipo_dia = %s AND franja_horaria = %s
                    GROUP BY version_indice
                    """,
                    (tipo_dia, franja),
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return {
                    "ok": False,
                    "paso": "tabla",
                    "detalle": "Falta indice_tramo_ventana_rm. Ejecuta el índice histórico de la fase 1.",
                }
            fila_indice = cur.fetchone() or {}
            if not fila_indice.get("n"):
                return {
                    "ok": False,
                    "paso": "datos",
                    "detalle": "No hay índice de riesgo 2022-2025 para esta ventana.",
                }
            version_indice = fila_indice.get("version_indice") or "rm_2022_2025"
            puntuadas = []
            for camino in caminos:
                puntaje = puntuar_ruta(cur, camino["coordenadas"], tipo_dia, franja)
                puntuadas.append({**camino, **puntaje})
    finally:
        conn.close()

    elegidas = asignar_roles(puntuadas)
    opciones = []
    for ruta in elegidas:
        etiqueta, subtitulo, detalle = textos(ruta)
        opciones.append(
            {
                "rol": ruta["rol"],
                "etiqueta": etiqueta,
                "subtitulo": subtitulo,
                "detalle": detalle,
                "duracion_segundos": ruta["duracion_segundos"],
                "distancia_metros": ruta["distancia_metros"],
                "riesgo": round(float(ruta["riesgo"]), 4),
                "indice_0_100": round(100 * float(ruta["riesgo"]), 1),
                "zonas_altas": ruta["zonas_altas"],
                "zonas_medias": ruta["zonas_medias"],
                "pasos": ruta["pasos"],
                "tramos": ruta["tramos"],
            }
        )
    return {
        "ok": True,
        "paso": "listo",
        "detalle": "Rutas puntuadas con el índice de riesgo 2022-2025.",
        "perfil": perfil,
        "ventana": {
            "tipo_dia": tipo_dia,
            "franja_horaria": franja,
            "anios": "2022-2025",
            "version": version_indice,
        },
        "opciones": opciones,
    }
