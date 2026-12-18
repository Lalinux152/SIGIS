"""Recorridos de la Red Metropolitana de Movilidad de Santiago.

Los trazados, paraderos y servicios salen del GTFS vigente que publica el
DTPM, la misma base que usa la aplicación RED. El archivo se descarga una vez
y queda en servidor/datos.
"""

from __future__ import annotations

import csv
import io
import math
import re
import threading
import urllib.request
import zipfile
from pathlib import Path

PAGINA_GTFS = "https://dtpm.cl/index.php/gtfs-vigente"
DATOS = Path(__file__).resolve().parent.parent / "datos"
ARCHIVO = DATOS / "red-gtfs.zip"
MARCA_URL = DATOS / "red-gtfs.url"

RADIO_METROS = 800
RADIO_HOLGADO = 1300
CAMINA_METROS_POR_SEGUNDO = 1.25
VELOCIDAD = {"bus": 5.2, "metro": 9.0, "tren": 12.0}
ESPERA = {"bus": 300.0, "metro": 150.0, "tren": 180.0}
NOTA = (
    "Recorrido con los servicios programados de RED: "
    "buses, metro y tren de Santiago."
)

_candado = threading.Lock()
_red: Red | None = None
_error: str | None = None


class RedError(Exception):
    pass


class Parada:
    __slots__ = ("id", "nombre", "lat", "lon", "padre")

    def __init__(self, id_: str, nombre: str, lat: float, lon: float, padre: str) -> None:
        self.id = id_
        self.nombre = nombre or id_
        self.lat = lat
        self.lon = lon
        self.padre = padre


class Recorrido:
    __slots__ = ("nombre", "hacia", "modo", "paradas", "trazado", "acumulado")

    def __init__(
        self,
        nombre: str,
        hacia: str,
        modo: str,
        paradas: list[str],
        trazado: list[tuple[float, float]],
    ) -> None:
        self.nombre = nombre
        self.hacia = hacia
        self.modo = modo
        self.paradas = paradas
        self.trazado = trazado
        self.acumulado: list[float] = []


class Red:
    def __init__(
        self,
        paradas: dict[str, Parada],
        recorridos: list[Recorrido],
        por_parada: dict[str, list[tuple[int, int]]],
        familia: dict[str, list[str]],
        version: str,
    ) -> None:
        self.paradas = paradas
        self.recorridos = recorridos
        self.por_parada = por_parada
        self.familia = familia
        self.version = version


def precargar() -> None:
    try:
        obtener_red()
    except Exception:
        return


def obtener_red() -> Red:
    global _red, _error
    if _red is not None:
        return _red
    with _candado:
        if _red is not None:
            return _red
        try:
            _red = cargar_red()
            _error = None
        except Exception as exc:
            _error = str(exc)
            raise
    return _red


def cargar_red() -> Red:
    ruta = asegurar_gtfs()
    return leer_gtfs(ruta)


def asegurar_gtfs() -> Path:
    url = enlace_vigente()
    if ARCHIVO.exists() and MARCA_URL.exists() and MARCA_URL.read_text(encoding="utf-8").strip() == url:
        return ARCHIVO
    DATOS.mkdir(parents=True, exist_ok=True)
    temporal = ARCHIVO.with_suffix(".zip.parcial")
    pedido = urllib.request.Request(url, headers={"User-Agent": "SIGIS/1.0"})
    try:
        with urllib.request.urlopen(pedido, timeout=90) as respuesta:
            temporal.write_bytes(respuesta.read())
        with zipfile.ZipFile(temporal) as paquete:
            if "routes.txt" not in paquete.namelist():
                raise RedError("El archivo del DTPM no trae las rutas RED.")
        temporal.replace(ARCHIVO)
        MARCA_URL.write_text(url, encoding="utf-8")
    finally:
        temporal.unlink(missing_ok=True)
    return ARCHIVO


def enlace_vigente() -> str:
    pedido = urllib.request.Request(PAGINA_GTFS, headers={"User-Agent": "SIGIS/1.0"})
    try:
        with urllib.request.urlopen(pedido, timeout=30) as respuesta:
            html = respuesta.read().decode("utf-8", "replace")
    except Exception as exc:
        if ARCHIVO.exists():
            return MARCA_URL.read_text(encoding="utf-8").strip() if MARCA_URL.exists() else ""
        raise RedError(f"No pude consultar el GTFS vigente del DTPM. {exc}") from exc
    hallados = re.findall(r'href="(/descargas/gtfs/GTFS_[^"]+\.zip)"', html)
    if not hallados:
        raise RedError("El DTPM no publicó el enlace del GTFS vigente.")
    return "https://dtpm.cl" + hallados[0]


def leer_gtfs(ruta: Path) -> Red:
    with zipfile.ZipFile(ruta) as paquete:
        rutas = _tabla(paquete, "routes.txt")
        viajes = _tabla(paquete, "trips.txt")
        paradas_txt = _tabla(paquete, "stops.txt")
        version = _version(paquete)
        conteo = _contar_paradas(paquete)
        ganadores = _elegir_viajes(viajes, conteo)
        secuencias = _secuencias(paquete, ganadores)
        formas = _formas(
            paquete,
            {
                viajes[viaje]["shape_id"]
                for viaje in ganadores.values()
                if viajes[viaje].get("shape_id")
            },
        )
    return armar(rutas, viajes, paradas_txt, ganadores, secuencias, formas, version)


def armar(
    rutas: dict[str, dict[str, str]],
    viajes: dict[str, dict[str, str]],
    paradas_txt: dict[str, dict[str, str]],
    ganadores: dict[tuple[str, str], str],
    secuencias: dict[str, list[str]],
    formas: dict[str, list[tuple[float, float]]],
    version: str,
) -> Red:
    crudas: dict[str, Parada] = {}
    for id_, fila in paradas_txt.items():
        try:
            lat = float(fila["stop_lat"])
            lon = float(fila["stop_lon"])
        except (TypeError, ValueError):
            continue
        if not (-90 <= lat <= 90 and -180 <= lon <= 180):
            continue
        crudas[id_] = Parada(id_, _limpio(fila.get("stop_name", "")), lat, lon, fila.get("parent_station", "").strip())

    recorridos: list[Recorrido] = []
    for viaje_id in ganadores.values():
        viaje = viajes.get(viaje_id)
        ruta = rutas.get(viaje["route_id"]) if viaje else None
        if viaje is None or ruta is None:
            continue
        paradas = [parada for parada in secuencias.get(viaje_id, []) if parada in crudas]
        if len(paradas) < 2:
            continue
        modo = _modo(ruta)
        nombre = _limpio(ruta.get("route_short_name") or ruta.get("route_long_name") or ruta["route_id"])
        hacia = _limpio(viaje.get("trip_headsign") or ruta.get("route_long_name") or nombre)
        trazado = formas.get(viaje.get("shape_id", ""), [])
        recorridos.append(Recorrido(nombre, hacia, modo, paradas, trazado))

    por_parada: dict[str, list[tuple[int, int]]] = {}
    for indice, recorrido in enumerate(recorridos):
        for orden, parada in enumerate(recorrido.paradas):
            por_parada.setdefault(parada, []).append((indice, orden))

    hijos: dict[str, list[str]] = {}
    for parada in crudas.values():
        padre = parada.padre or parada.id
        hijos.setdefault(padre, []).append(parada.id)
    familia = {
        parada.id: [hermano for hermano in hijos[parada.padre or parada.id] if hermano in por_parada]
        for parada in crudas.values()
    }
    return Red(crudas, recorridos, por_parada, familia, version)


def planificar_puntos(red: Red, origen_lat: float, origen_lng: float, destino_lat: float, destino_lng: float) -> dict:
    if not _coordenada(origen_lat, origen_lng) or not _coordenada(destino_lat, destino_lng):
        raise RedError("La coordenada del recorrido no es válida.")
    origen = _cercanas(red, origen_lat, origen_lng, RADIO_METROS) or _cercanas(red, origen_lat, origen_lng, RADIO_HOLGADO)
    destino = _cercanas(red, destino_lat, destino_lng, RADIO_METROS) or _cercanas(red, destino_lat, destino_lng, RADIO_HOLGADO)
    if not origen:
        raise RedError("No hay un paradero de RED a menos de 1,3 km del origen. La red cubre Santiago.")
    if not destino:
        raise RedError("No hay un paradero de RED a menos de 1,3 km del destino. La red cubre Santiago.")
    for recorrido in red.recorridos:
        if not recorrido.acumulado:
            recorrido.acumulado = _acumular(red, recorrido)

    llegada, previo = _raptor(red, origen, destino)
    tramos = _tramos(red, llegada, previo, destino)
    if not tramos:
        raise RedError("No encontré un recorrido RED entre esos dos puntos.")
    return _respuesta(red, tramos, origen_lat, origen_lng, destino_lat, destino_lng)


def _raptor(
    red: Red,
    origen: list[tuple[Parada, float]],
    destino: list[tuple[Parada, float]],
) -> tuple[dict[str, float], dict[str, tuple]]:
    """Hasta tres servicios (dos transbordos), recorriendo cada línea completa."""
    llegada: dict[str, float] = {}
    previo: dict[str, tuple] = {}
    tocados: set[str] = set()
    for parada, caminata in origen:
        llegada[parada.id] = caminata / CAMINA_METROS_POR_SEGUNDO
        previo[parada.id] = ("acceso", caminata)
        tocados.add(parada.id)

    for _ronda in range(3):
        if not tocados:
            break
        base = dict(llegada)
        marcar: dict[int, int] = {}
        for parada_id in tocados:
            for rec_i, orden in red.por_parada.get(parada_id, []):
                conocido = marcar.get(rec_i)
                if conocido is None or orden < conocido:
                    marcar[rec_i] = orden
        nuevos: set[str] = set()
        for rec_i, orden_min in marcar.items():
            recorrido = red.recorridos[rec_i]
            abordo: tuple[float, int, str] | None = None
            for orden in range(orden_min, len(recorrido.paradas)):
                parada_id = recorrido.paradas[orden]
                antes = base.get(parada_id)
                if abordo is not None:
                    llega = abordo[0] + (recorrido.acumulado[orden] - recorrido.acumulado[abordo[1]]) / VELOCIDAD[recorrido.modo]
                    if antes is not None and antes + ESPERA[recorrido.modo] < llega:
                        abordo = (antes + ESPERA[recorrido.modo], orden, parada_id)
                    elif llega < llegada.get(parada_id, math.inf):
                        llegada[parada_id] = llega
                        previo[parada_id] = ("viaje", rec_i, abordo[1], orden, abordo[2])
                        nuevos.add(parada_id)
                elif antes is not None:
                    abordo = (antes + ESPERA[recorrido.modo], orden, parada_id)
        for parada_id in list(nuevos):
            for hermano in red.familia.get(parada_id, []):
                if hermano == parada_id or hermano not in red.paradas:
                    continue
                salida = red.paradas[parada_id]
                anden = red.paradas[hermano]
                puente = max(40.0, metros(salida.lat, salida.lon, anden.lat, anden.lon))
                llega = llegada[parada_id] + 90 + puente / CAMINA_METROS_POR_SEGUNDO
                if llega < llegada.get(hermano, math.inf):
                    llegada[hermano] = llega
                    previo[hermano] = ("puente", parada_id, puente)
                    nuevos.add(hermano)
        tocados = nuevos
    return llegada, previo


def _tramos(
    red: Red,
    llegada: dict[str, float],
    previo: dict[str, tuple],
    destino: list[tuple[Parada, float]],
) -> list | None:
    mejor: tuple[float, str, float] | None = None
    for parada, caminata in destino:
        tiempo = llegada.get(parada.id)
        if tiempo is None or previo.get(parada.id, ("acceso",))[0] == "acceso":
            continue
        total = tiempo + caminata / CAMINA_METROS_POR_SEGUNDO
        if mejor is None or total < mejor[0]:
            mejor = (total, parada.id, caminata)
    if mejor is None:
        return None
    cursor = mejor[1]
    tramos: list = [("camina", red.paradas[cursor], None, mejor[2], "destino")]
    for _ in range(8):
        paso = previo.get(cursor)
        if paso is None or paso[0] == "acceso":
            if paso is not None:
                tramos.append(("camina", None, red.paradas[cursor], paso[1], "origen"))
            break
        if paso[0] == "viaje":
            _tipo, rec_i, orden_sube, orden_baja, sube_id = paso
            tramos.append(("viaje", red.recorridos[rec_i], orden_sube, orden_baja, red.paradas[cursor]))
            cursor = sube_id
        else:
            desde, puente = paso[1], paso[2]
            tramos.append(("puente", red.paradas[desde], red.paradas[cursor], puente, "transbordo"))
            cursor = desde
    else:
        return None
    tramos.reverse()
    if not any(tramo[0] == "viaje" for tramo in tramos):
        return None
    return tramos


def _respuesta(
    red: Red,
    tramos: list,
    origen_lat: float,
    origen_lng: float,
    destino_lat: float,
    destino_lng: float,
) -> dict:
    puntos: list[list[float]] = [[origen_lng, origen_lat]]
    pasos: list[dict] = []
    servicios: list[str] = []
    modos: list[str] = []
    distancia = 0.0
    duracion = 0.0
    for tramo in tramos:
        tipo = tramo[0]
        if tipo == "camina":
            salida, llegada, metros_tramo, rol = tramo[1], tramo[2], tramo[3], tramo[4]
            if metros_tramo < 25:
                continue
            if rol == "origen":
                fin = (llegada.lon, llegada.lat)
                texto = f"Camina {_metros(metros_tramo)} hasta {llegada.nombre}."
            else:
                fin = (destino_lng, destino_lat)
                texto = f"Camina {_metros(metros_tramo)} hasta el destino."
            puntos.append([fin[0], fin[1]])
            distancia += metros_tramo
            segundos = metros_tramo / CAMINA_METROS_POR_SEGUNDO
            duracion += segundos
            pasos.append(_paso_json(texto, metros_tramo, segundos, fin[0], fin[1]))
        elif tipo == "viaje":
            recorrido, orden_sube, orden_baja, parada = tramo[1], tramo[2], tramo[3], tramo[4]
            trazado = _tramo_viaje(red, recorrido, orden_sube, orden_baja)
            metros_tramo = _largo(trazado)
            segundos = ESPERA[recorrido.modo] + metros_tramo / VELOCIDAD[recorrido.modo]
            palabra = {"bus": "bus", "metro": "metro", "tren": "tren"}[recorrido.modo]
            texto = f"Toma el {palabra} {recorrido.nombre} hacia {recorrido.hacia} y baja en {parada.nombre}."
            puntos.extend([list(punto) for punto in trazado])
            distancia += metros_tramo
            duracion += segundos
            servicios.append(recorrido.nombre)
            modos.append(recorrido.modo)
            pasos.append(_paso_json(texto, metros_tramo, segundos, parada.lon, parada.lat))
        elif tipo == "puente":
            salida, llegada, metros_tramo = tramo[1], tramo[2], tramo[3]
            if salida.id == llegada.id:
                texto = f"Transbordo en {llegada.nombre}."
                metros_paso = 40.0
            else:
                texto = f"Camina al transbordo en {llegada.nombre}."
                metros_paso = metros_tramo
                puntos.append([llegada.lon, llegada.lat])
            segundos = 90 + metros_paso / CAMINA_METROS_POR_SEGUNDO
            distancia += metros_paso
            duracion += segundos
            pasos.append(_paso_json(texto, metros_paso, segundos, llegada.lon, llegada.lat))
    puntos.append([destino_lng, destino_lat])
    puntos = _limpiar(puntos)
    if len(puntos) < 2:
        raise RedError("El recorrido RED no tiene trazo.")
    return {
        "ok": True,
        "paso": "listo",
        "detalle": NOTA,
        "version": red.version,
        "distancia_metros": round(distancia),
        "duracion_segundos": round(duracion),
        "coordenadas": puntos,
        "pasos": pasos,
        "servicios": servicios,
        "modos": modos,
        "nota": NOTA,
    }


def envolver_opcion(plan: dict) -> dict:
    """Deja el viaje RED en el mismo formato que las opciones de a pie y auto."""
    coordenadas = plan.get("coordenadas") or []
    if len(coordenadas) < 2:
        return {"ok": False, "paso": "red", "detalle": "El recorrido RED no tiene trazo."}
    nota = plan.get("nota") or plan.get("detalle") or NOTA
    servicios = [str(item).strip() for item in (plan.get("servicios") or []) if str(item).strip()]
    modos = [str(item) for item in (plan.get("modos") or [])]
    return {
        "ok": True,
        "paso": "listo",
        "detalle": nota,
        "perfil": "red",
        "version": plan.get("version"),
        "opciones": [
            {
                "rol": "red",
                "etiqueta": _etiqueta_red(servicios),
                "subtitulo": _subtitulo_red(modos, servicios),
                "detalle": nota,
                "duracion_segundos": plan.get("duracion_segundos") or 0,
                "distancia_metros": plan.get("distancia_metros") or 0,
                "riesgo": 0,
                "indice_0_100": 0,
                "zonas_altas": 0,
                "zonas_medias": 0,
                "pasos": plan.get("pasos") or [],
                "tramos": [{"nivel": "red", "coordinates": coordenadas}],
            }
        ],
    }


def _etiqueta_red(servicios: list[str]) -> str:
    if not servicios:
        return "RED"
    visibles = servicios[:4]
    texto = " · ".join(visibles)
    if len(servicios) > len(visibles):
        texto += "…"
    return texto


def _subtitulo_red(modos: list[str], servicios: list[str]) -> str:
    if len(servicios) > 1:
        return "Con transbordo"
    if not servicios:
        return "Bus y metro"
    return {"bus": "Bus directo", "metro": "Metro directo", "tren": "Tren directo"}.get(
        modos[0] if modos else "",
        "Directo",
    )


def _paso_json(
    texto: str,
    metros_tramo: float,
    segundos: float,
    lon: float | None = None,
    lat: float | None = None,
) -> dict:
    paso = {
        "instruccion": texto,
        "distancia_metros": round(metros_tramo),
        "duracion_segundos": round(segundos),
    }
    if lon is not None and lat is not None:
        paso["lng"] = round(lon, 6)
        paso["lat"] = round(lat, 6)
    return paso


def _acumular(red: Red, recorrido: Recorrido) -> list[float]:
    acumulado = [0.0]
    for anterior_id, actual_id in zip(recorrido.paradas, recorrido.paradas[1:]):
        anterior = red.paradas[anterior_id]
        actual = red.paradas[actual_id]
        acumulado.append(acumulado[-1] + metros(anterior.lat, anterior.lon, actual.lat, actual.lon))
    return acumulado


def _tramo_viaje(red: Red, recorrido: Recorrido, desde: int, hasta: int) -> list[tuple[float, float]]:
    sube = red.paradas[recorrido.paradas[desde]]
    baja = red.paradas[recorrido.paradas[hasta]]
    if len(recorrido.trazado) >= 2:
        ia = _cercano(recorrido.trazado, sube.lon, sube.lat)
        ib = _cercano(recorrido.trazado, baja.lon, baja.lat)
        if ib > ia:
            return recorrido.trazado[ia : ib + 1]
        if ia > ib:
            return list(reversed(recorrido.trazado[ib : ia + 1]))
    return [
        (red.paradas[parada].lon, red.paradas[parada].lat)
        for parada in recorrido.paradas[desde : hasta + 1]
    ]


def _cercanas(red: Red, lat: float, lon: float, radio: float) -> list[tuple[Parada, float]]:
    halladas: list[tuple[Parada, float]] = []
    for parada in red.paradas.values():
        if parada.id not in red.por_parada:
            continue
        distancia = metros(lat, lon, parada.lat, parada.lon)
        if distancia <= radio:
            halladas.append((parada, distancia))
    halladas.sort(key=lambda item: item[1])
    return halladas[:20]


def _tabla(paquete: zipfile.ZipFile, nombre: str) -> dict[str, dict[str, str]]:
    with paquete.open(nombre) as archivo:
        lector = csv.DictReader(io.TextIOWrapper(archivo, encoding="utf-8-sig", newline=""))
        clave = {
            "routes.txt": "route_id",
            "trips.txt": "trip_id",
            "stops.txt": "stop_id",
        }[nombre]
        return {fila[clave]: fila for fila in lector if fila.get(clave)}


def _contar_paradas(paquete: zipfile.ZipFile) -> dict[str, int]:
    conteo: dict[str, int] = {}
    with paquete.open("stop_times.txt") as archivo:
        lector = csv.DictReader(io.TextIOWrapper(archivo, encoding="utf-8-sig", newline=""))
        for fila in lector:
            viaje = fila.get("trip_id")
            if viaje:
                conteo[viaje] = conteo.get(viaje, 0) + 1
    return conteo


def _elegir_viajes(viajes: dict[str, dict[str, str]], conteo: dict[str, int]) -> dict[tuple[str, str], str]:
    ganadores: dict[tuple[str, str], str] = {}
    marcas: dict[tuple[str, str], int] = {}
    for viaje_id, viaje in viajes.items():
        clave = (viaje.get("route_id", ""), viaje.get("direction_id", ""))
        cantidad = conteo.get(viaje_id, 0)
        if cantidad > marcas.get(clave, 0):
            marcas[clave] = cantidad
            ganadores[clave] = viaje_id
    return ganadores


def _secuencias(paquete: zipfile.ZipFile, ganadores: dict[tuple[str, str], str]) -> dict[str, list[str]]:
    elegidos = set(ganadores.values())
    crudo: dict[str, list[tuple[int, str]]] = {viaje: [] for viaje in elegidos}
    with paquete.open("stop_times.txt") as archivo:
        lector = csv.DictReader(io.TextIOWrapper(archivo, encoding="utf-8-sig", newline=""))
        for fila in lector:
            viaje = fila.get("trip_id")
            if viaje not in crudo:
                continue
            try:
                orden = int(fila.get("stop_sequence") or 0)
            except ValueError:
                orden = 0
            parada = fila.get("stop_id") or ""
            if parada:
                crudo[viaje].append((orden, parada))
    return {viaje: [parada for _, parada in sorted(pares)] for viaje, pares in crudo.items()}


def _formas(paquete: zipfile.ZipFile, necesarias: set[str]) -> dict[str, list[tuple[float, float]]]:
    if not necesarias or "shapes.txt" not in paquete.namelist():
        return {}
    crudo: dict[str, list[tuple[int, float, float]]] = {forma: [] for forma in necesarias}
    with paquete.open("shapes.txt") as archivo:
        lector = csv.DictReader(io.TextIOWrapper(archivo, encoding="utf-8-sig", newline=""))
        for fila in lector:
            forma = fila.get("shape_id")
            if forma not in crudo:
                continue
            try:
                orden = int(float(fila.get("shape_pt_sequence") or 0))
                lat = float(fila["shape_pt_lat"])
                lon = float(fila["shape_pt_lon"])
            except (TypeError, ValueError):
                continue
            crudo[forma].append((orden, lon, lat))
    return {
        forma: [(lon, lat) for _, lon, lat in sorted(puntos)]
        for forma, puntos in crudo.items()
        if len(puntos) >= 2
    }


def _version(paquete: zipfile.ZipFile) -> str:
    if "feed_info.txt" not in paquete.namelist():
        return ""
    with paquete.open("feed_info.txt") as archivo:
        lector = csv.DictReader(io.TextIOWrapper(archivo, encoding="utf-8-sig", newline=""))
        fila = next(lector, None)
    if not fila:
        return ""
    return fila.get("feed_version") or fila.get("feed_start_date") or ""


def _modo(ruta: dict[str, str]) -> str:
    agencia = ruta.get("agency_id", "")
    tipo = ruta.get("route_type", "")
    if agencia == "M" or tipo == "1":
        return "metro"
    if agencia == "MT" or tipo == "0":
        return "tren"
    return "bus"


def metros(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    radio = 6_371_000
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = math.sin(dlat / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dlon / 2) ** 2
    return 2 * radio * math.asin(math.sqrt(a))


def _cercano(puntos: list[tuple[float, float]], lon: float, lat: float) -> int:
    mejor = 0
    marca = float("inf")
    for indice, (plon, plat) in enumerate(puntos):
        distancia = (plon - lon) ** 2 + (plat - lat) ** 2
        if distancia < marca:
            marca = distancia
            mejor = indice
    return mejor


def _largo(puntos: list[tuple[float, float]]) -> float:
    total = 0.0
    for (lon1, lat1), (lon2, lat2) in zip(puntos, puntos[1:]):
        total += metros(lat1, lon1, lat2, lon2)
    return total


def _limpiar(puntos: list[list[float]]) -> list[list[float]]:
    limpios: list[list[float]] = []
    for punto in puntos:
        if not limpios or abs(limpios[-1][0] - punto[0]) > 1e-6 or abs(limpios[-1][1] - punto[1]) > 1e-6:
            limpios.append(punto)
    return limpios


def _limpio(texto: str) -> str:
    return " ".join(texto.replace("©", " ").split())


def _metros(valor: float) -> str:
    if valor < 1000:
        return f"{max(1, round(valor))} m"
    return f"{valor / 1000:.1f} km".replace(".", ",")


def _coordenada(lat: float, lng: float) -> bool:
    return -90 <= lat <= 90 and -180 <= lng <= 180
