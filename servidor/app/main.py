"""API de SIGIS: salud de PostGIS, siniestros y recorridos RED."""

import json
import os
import threading
from datetime import datetime
from pathlib import Path

import psycopg
from dotenv import load_dotenv
from fastapi import FastAPI, Query
from fastapi.middleware.cors import CORSMiddleware
from psycopg.rows import dict_row

from .red import RedError, obtener_red, planificar_puntos, precargar
from .rutas_riesgo import calcular_opciones

load_dotenv(Path(__file__).resolve().parent.parent / ".env")

app = FastAPI(title="SIGIS", version="0.1.0")


@app.on_event("startup")
def _precargar_red() -> None:
    threading.Thread(target=precargar, daemon=True).start()


app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["GET"],
    allow_headers=["*"],
)


def conninfo() -> str:
    url = os.getenv("DATABASE_URL")
    if url:
        return url
    user = os.getenv("PGUSER", "sigis")
    password = os.getenv("PGPASSWORD", "")
    host = os.getenv("PGHOST", "localhost")
    port = os.getenv("PGPORT", "5432")
    database = os.getenv("PGDATABASE", "mapa")
    return (
        f"host={host} port={port} dbname={database} "
        f"user={user} password={password} connect_timeout=3"
    )


def _paso(paso: str, detalle: str, **extra: object) -> dict:
    return {"ok": False, "paso": paso, "detalle": detalle, **extra}


def _detalle_postgres(exc: Exception) -> str:
    lineas = [linea.strip() for linea in str(exc).splitlines() if linea.strip()]
    fatal = next((linea for linea in lineas if "FATAL" in linea), lineas[-1] if lineas else str(exc))
    return (
        "No se pudo conectar a la base mapa. "
        "Ejecutá servidor/sql/001_postgis.sql con el usuario postgres y revisá servidor/.env. "
        f"Detalle: {fatal}"
    )


@app.get("/salud")
def salud() -> dict:
    try:
        conn = psycopg.connect(conninfo())
    except Exception as exc:
        return _paso("postgres", _detalle_postgres(exc))

    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute(
                """
                SELECT current_database() AS base,
                       current_user AS usuario,
                       split_part(version(), ' on ', 1) AS postgres
                """
            )
            info = dict(cur.fetchone())

            cur.execute(
                "SELECT extversion FROM pg_extension WHERE extname = 'postgis'"
            )
            extension = cur.fetchone()
            if extension is None:
                return _paso(
                    "postgis",
                    "La base responde, pero la extensión PostGIS no está creada.",
                    **info,
                )
            info["postgis"] = extension["extversion"]

            try:
                cur.execute(
                    """
                    SELECT id,
                           nombre,
                           ST_X(geom)::float8 AS lng,
                           ST_Y(geom)::float8 AS lat
                    FROM puntos
                    ORDER BY id
                    LIMIT 1
                    """
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "PostGIS está activo, pero falta la tabla puntos. "
                    "Ejecutá servidor/sql/001_postgis.sql.",
                    **info,
                )

            punto = cur.fetchone()
            if punto is None:
                return _paso(
                    "datos",
                    "La tabla puntos existe y no tiene filas.",
                    **info,
                )

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "API, PostgreSQL y PostGIS responden.",
                **info,
                "punto": {
                    "id": punto["id"],
                    "nombre": punto["nombre"],
                    "lng": punto["lng"],
                    "lat": punto["lat"],
                },
            }
    finally:
        conn.close()


def _acotar(valor: float, minimo: float, maximo: float) -> float:
    if valor != valor or valor in (float("inf"), float("-inf")):
        return minimo
    return min(max(valor, minimo), maximo)


def _etiqueta(cantidad: int) -> str:
    if cantidad >= 1_000_000:
        return f"{cantidad / 1_000_000:.1f} M"
    if cantidad >= 1000:
        return f"{round(cantidad / 1000)} mil"
    return str(cantidad)


def _celda(zoom: float, en_vista: int) -> float | None:
    """Tamaño de grilla en grados. None pide un punto por siniestro."""
    if zoom >= 13 and en_vista <= 5000:
        return None
    ancho = 360.0 / (2 ** min(max(zoom, 0.0), 22.0))
    return max(ancho / 8.0, 0.01)


def _envelopes(oeste: float, sur: float, este: float, norte: float) -> list[tuple[float, float, float, float]]:
    if oeste <= este:
        return [(oeste, sur, este, norte)]
    return [(oeste, sur, 180.0, norte), (-180.0, sur, este, norte)]


def _texto(valor: object) -> str:
    if valor is None:
        return ""
    return str(valor).strip()


def _numero_calle(valor: object) -> str | None:
    try:
        numero = float(valor)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return None
    if numero <= 0:
        return None
    if numero.is_integer():
        return str(int(numero))
    return str(numero)


def _direccion(fila: dict) -> str:
    """Calle del siniestro, con la comuna si hace falta para ubicarla."""
    explicita = _texto(fila.get("direccion"))
    calle_uno = _texto(fila.get("calle_uno"))
    calle_dos = _texto(fila.get("calle_dos"))
    if explicita:
        base = explicita
    elif calle_uno and calle_dos:
        base = f"{calle_uno} y {calle_dos}"
    elif calle_uno:
        numero = _numero_calle(fila.get("numero"))
        base = f"{calle_uno} {numero}" if numero else calle_uno
    else:
        base = _texto(fila.get("ubicacion"))
    comuna = _texto(fila.get("comuna"))
    if base and comuna and comuna.lower() not in base.lower():
        return f"{base}, {comuna}"
    if base:
        return base
    return comuna or _texto(fila.get("region")) or "sin dirección"


def _feature(lng: float, lat: float, propiedades: dict) -> dict:
    return {
        "type": "Feature",
        "geometry": {"type": "Point", "coordinates": [lng, lat]},
        "properties": propiedades,
    }


def _filtro_comuna(comuna: str | None) -> str | None:
    if comuna is None:
        return None
    limpia = comuna.strip()
    return limpia or None


def _periodo_mes_inicio(periodo: str | None) -> str | None:
    if periodo is None:
        return None
    txt = periodo.strip()
    if not txt:
        return None
    try:
        dt = datetime.strptime(txt, "%Y-%m")
    except ValueError:
        return ""
    return dt.strftime("%Y-%m-01")


@app.get("/siniestros")
def siniestros(
    oeste: float = -180,
    sur: float = -85,
    este: float = 180,
    norte: float = 85,
    zoom: float = 1,
) -> dict:
    """Devuelve las ubicaciones de siniestros dentro de la vista del mapa.

    Con el mapa alejado agrupa los puntos en una grilla para no mandar
    cientos de miles de coordenadas. Al acercar, devuelve cada siniestro.
    """
    oeste = _acotar(oeste, -180, 180)
    este = _acotar(este, -180, 180)
    sur = _acotar(sur, -85, 85)
    norte = _acotar(norte, -85, 85)
    if sur > norte:
        sur, norte = norte, sur
    zoom = _acotar(zoom, 0, 22)
    cajas = _envelopes(oeste, sur, este, norte)

    try:
        conn = psycopg.connect(conninfo())
    except Exception as exc:
        return _paso("postgres", _detalle_postgres(exc))

    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET statement_timeout = '20s'")
            try:
                cur.execute("SELECT COUNT(*)::int AS total FROM siniestros")
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Falta la tabla siniestros. Ejecutá servidor/sql/002_siniestros.sql "
                    "y servidor/scripts/cargar_siniestros.py.",
                )
            total = cur.fetchone()["total"]

            en_vista = 0
            for caja in cajas:
                cur.execute(
                    """
                    SELECT COUNT(*)::int AS n
                    FROM siniestros
                    WHERE geom && ST_MakeEnvelope(%s, %s, %s, %s, 4326)
                    """,
                    caja,
                )
                en_vista += cur.fetchone()["n"]

            celda = _celda(zoom, en_vista)
            features: list[dict] = []
            if celda is None:
                for caja in cajas:
                    cur.execute(
                        """
                        SELECT fid,
                               fecha::text AS fecha,
                               COALESCE(comuna, '') AS comuna,
                               COALESCE(region, '') AS region,
                               COALESCE(tipo_siniestro, 'Siniestro') AS tipo,
                               COALESCE(fallecidos, 0)::int AS fallecidos,
                               COALESCE(total_lesionados, 0)::int AS lesionados,
                               COALESCE(direccion, '') AS direccion,
                               COALESCE(calle_uno, '') AS calle_uno,
                               COALESCE(calle_dos, '') AS calle_dos,
                               numero,
                               COALESCE(ubicacion, '') AS ubicacion,
                               longitud::float8 AS lng,
                               latitud::float8 AS lat
                        FROM siniestros
                        WHERE geom && ST_MakeEnvelope(%s, %s, %s, %s, 4326)
                        LIMIT 5000
                        """,
                        caja,
                    )
                    for fila in cur.fetchall():
                        direccion = _direccion(fila)
                        features.append(
                            _feature(
                                fila["lng"],
                                fila["lat"],
                                {
                                    "agrupado": False,
                                    "cantidad": 1,
                                    "fallecidos": fila["fallecidos"],
                                    "etiqueta": "",
                                    "lng": fila["lng"],
                                    "lat": fila["lat"],
                                    "direccion": direccion,
                                    "titulo": fila["tipo"],
                                    "detalle": (
                                        f"{fila['fecha']} · {direccion} · "
                                        f"fallecidos {fila['fallecidos']} · "
                                        f"lesionados {fila['lesionados']}"
                                    ),
                                },
                            )
                        )
            else:
                vistos: dict[tuple[float, float], dict] = {}
                for caja in cajas:
                    cur.execute(
                        """
                        SELECT COUNT(*)::int AS cantidad,
                               COALESCE(SUM(fallecidos), 0)::int AS fallecidos,
                               AVG(longitud)::float8 AS lng,
                               AVG(latitud)::float8 AS lat
                        FROM siniestros
                        WHERE geom && ST_MakeEnvelope(%s, %s, %s, %s, 4326)
                        GROUP BY ST_SnapToGrid(geom, %s, %s)
                        """,
                        (*caja, celda, celda),
                    )
                    for fila in cur.fetchall():
                        if fila["lng"] is None or fila["lat"] is None:
                            continue
                        clave = (round(fila["lng"], 5), round(fila["lat"], 5))
                        previo = vistos.get(clave)
                        if previo is None:
                            vistos[clave] = fila
                        else:
                            previo["cantidad"] += fila["cantidad"]
                            previo["fallecidos"] += fila["fallecidos"]
                for fila in vistos.values():
                    cantidad = fila["cantidad"]
                    features.append(
                        _feature(
                            fila["lng"],
                            fila["lat"],
                            {
                                "agrupado": True,
                                "cantidad": cantidad,
                                "fallecidos": fila["fallecidos"],
                                "etiqueta": _etiqueta(cantidad),
                                "lng": fila["lng"],
                                "lat": fila["lat"],
                                "direccion": "",
                                "titulo": f"{cantidad} siniestros",
                                "detalle": (
                                    "Zona agrupada. Acercá el mapa para ver cada siniestro."
                                ),
                            },
                        )
                    )

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "Ubicaciones de la tabla siniestros.",
                "total": total,
                "en_vista": en_vista,
                "devueltos": len(features),
                "agrupados": celda is not None,
                "recorte": celda is None and len(features) < en_vista,
                "geojson": {"type": "FeatureCollection", "features": features},
            }
    finally:
        conn.close()


@app.get("/red/ruta")
def red_ruta(
    origen_lng: float,
    origen_lat: float,
    destino_lng: float,
    destino_lat: float,
) -> dict:
    """Arma un viaje con buses, metro y tren de la Red de Santiago."""
    try:
        red = obtener_red()
        return planificar_puntos(red, origen_lat, origen_lng, destino_lat, destino_lng)
    except RedError as exc:
        return _paso("red", str(exc))
    except Exception as exc:
        return _paso("red", f"No pude armar el recorrido RED. {exc}")


@app.get("/rutas/opciones")
def rutas_opciones(
    origen_lng: float,
    origen_lat: float,
    destino_lng: float,
    destino_lat: float,
    perfil: str = Query(default="auto"),
) -> dict:
    """Hasta tres caminos (segura, mixta y rápida) puntuados con el índice 2022-2025."""
    return calcular_opciones(
        origen_lng=origen_lng,
        origen_lat=origen_lat,
        destino_lng=destino_lng,
        destino_lat=destino_lat,
        perfil=perfil,
        conninfo=conninfo(),
        token=os.getenv("ACCESSTOKEN") or os.getenv("MAPBOX_TOKEN") or "",
    )


@app.get("/siniestros/resumen")
def siniestros_resumen(anio: int | None = Query(default=None, ge=2020, le=2025)) -> dict:
    """Métricas rápidas para dashboard inicial."""
    try:
        conn = psycopg.connect(conninfo())
    except Exception as exc:
        return _paso("postgres", _detalle_postgres(exc))

    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET statement_timeout = '20s'")
            try:
                cur.execute(
                    """
                    SELECT COUNT(*)::int AS total,
                           MIN(anio)::int AS desde,
                           MAX(anio)::int AS hasta
                    FROM siniestros
                    WHERE (%s::int IS NULL OR anio = %s)
                    """,
                    (anio, anio),
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Falta la tabla siniestros. Ejecutá servidor/sql/002_siniestros.sql "
                    "y servidor/scripts/cargar_siniestros.py.",
                )

            base = cur.fetchone()

            cur.execute(
                """
                SELECT comuna,
                       COUNT(*)::int AS siniestros
                FROM siniestros
                WHERE (%s::int IS NULL OR anio = %s)
                  AND comuna IS NOT NULL AND comuna <> ''
                GROUP BY comuna
                ORDER BY siniestros DESC
                LIMIT 10
                """,
                (anio, anio),
            )
            top_comunas = cur.fetchall()

            cur.execute(
                """
                SELECT to_char(date_trunc('month', fecha), 'YYYY-MM') AS mes,
                       COUNT(*)::int AS siniestros
                FROM siniestros
                WHERE (%s::int IS NULL OR anio = %s)
                GROUP BY 1
                ORDER BY 1
                """,
                (anio, anio),
            )
            serie_mensual = cur.fetchall()

            cur.execute(
                """
                SELECT COALESCE(causa_nueva, causa, 'Sin causa') AS causa,
                       COUNT(*)::int AS siniestros
                FROM siniestros
                WHERE (%s::int IS NULL OR anio = %s)
                GROUP BY 1
                ORDER BY siniestros DESC
                LIMIT 10
                """,
                (anio, anio),
            )
            top_causas = cur.fetchall()

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "Resumen para dashboard de siniestros.",
                "filtros": {"anio": anio},
                "total": base["total"],
                "desde": base["desde"],
                "hasta": base["hasta"],
                "top_comunas": top_comunas,
                "serie_mensual": serie_mensual,
                "top_causas": top_causas,
            }
    finally:
        conn.close()


@app.get("/indice")
def indice_tramos(
    tipo_dia: str = Query(default="laboral"),
    franja_horaria: str = Query(default="06_11"),
    nivel: str | None = Query(default=None),
    oeste: float = -180,
    sur: float = -85,
    este: float = 180,
    norte: float = 85,
    limit: int = Query(default=5000, ge=1, le=20000),
) -> dict:
    """GeoJSON de tramos con indice de riesgo para una ventana temporal."""
    tipo_dia = (tipo_dia or "").strip().lower()
    franja_horaria = (franja_horaria or "").strip().lower()
    nivel = _filtro_comuna(nivel)

    alias_franja = {
        "manana": "06_11",
        "tarde": "12_17",
        "noche": "18_21",
        "madrugada": "22_05",
        "06_11": "06_11",
        "12_17": "12_17",
        "18_21": "18_21",
        "22_05": "22_05",
    }
    franja_codigo = alias_franja.get(franja_horaria)

    niveles_validos = {"bajo", "medio", "moderado", "alto", "muy_alto"}
    if nivel is not None and nivel.lower() not in niveles_validos:
        return _paso(
            "filtro",
            "Nivel invalido. Usá: bajo, medio, moderado, alto o muy_alto.",
        )
    if tipo_dia not in {"laboral", "fin_semana"}:
        return _paso("filtro", "tipo_dia invalido. Usá: laboral o fin_semana.")
    if franja_codigo is None:
        return _paso(
            "filtro",
            "franja_horaria invalida. Usá: 06_11, 12_17, 18_21, 22_05 o alias manana/tarde/noche/madrugada.",
        )

    oeste = _acotar(oeste, -180, 180)
    este = _acotar(este, -180, 180)
    sur = _acotar(sur, -85, 85)
    norte = _acotar(norte, -85, 85)
    if sur > norte:
        sur, norte = norte, sur
    cajas = _envelopes(oeste, sur, este, norte)

    try:
        conn = psycopg.connect(conninfo())
    except Exception as exc:
        return _paso("postgres", _detalle_postgres(exc))

    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET statement_timeout = '30s'")
            try:
                cur.execute(
                    """
                    SELECT COUNT(*)::int AS total
                    FROM indice_tramo_ventana_rm
                    WHERE tipo_dia = %s
                      AND franja_horaria = %s
                      AND (%s::text IS NULL OR nivel_4 = %s OR nivel_3 = %s)
                    """,
                                        (tipo_dia, franja_codigo, nivel, nivel, nivel),
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Falta la tabla indice_tramo_ventana_rm. Ejecutá servidor/sql/013_indice_final_con_e_y_niveles_rm.sql.",
                )

            total = cur.fetchone()["total"]

            features: list[dict] = []
            for caja in cajas:
                cur.execute(
                    """
                    SELECT
                        i.tramo_id,
                        i.osm_way_id,
                        i.highway,
                        i.clase_via_preliminar,
                        i.tipo_dia,
                        i.franja_horaria,
                        i.siniestros_n,
                        i.indice_0_1,
                        i.indice_0_100,
                        i.nivel_4,
                        i.nivel_3,
                        ST_AsGeoJSON(v.geom)::text AS geom_json
                    FROM indice_tramo_ventana_rm i
                    JOIN red_vial_osm_rm_clasificada v
                      ON v.id = i.tramo_id
                    WHERE i.tipo_dia = %s
                      AND i.franja_horaria = %s
                      AND (%s::text IS NULL OR i.nivel_4 = %s OR i.nivel_3 = %s)
                      AND v.geom && ST_MakeEnvelope(%s, %s, %s, %s, 4326)
                    ORDER BY i.indice_0_1 DESC
                    LIMIT %s
                    """,
                    (
                        tipo_dia,
                        franja_codigo,
                        nivel,
                        nivel,
                        nivel,
                        caja[0],
                        caja[1],
                        caja[2],
                        caja[3],
                        limit,
                    ),
                )
                for fila in cur.fetchall():
                    geom_json = fila.pop("geom_json")
                    if not geom_json:
                        continue
                    features.append(
                        {
                            "type": "Feature",
                            "geometry": json.loads(geom_json),
                            "properties": fila,
                        }
                    )

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "Tramos con indice de riesgo por ventana temporal.",
                "filtros": {
                    "tipo_dia": tipo_dia,
                    "franja_horaria": franja_codigo,
                    "nivel": nivel,
                    "limit": limit,
                },
                "total": total,
                "devueltos": len(features),
                "geojson": {"type": "FeatureCollection", "features": features},
            }
    finally:
        conn.close()


@app.get("/indice/resumen")
def indice_resumen(
    tipo_dia: str = Query(default="laboral"),
    franja_horaria: str = Query(default="06_11"),
) -> dict:
    """Resumen agregado del indice para dashboard."""
    tipo_dia = (tipo_dia or "").strip().lower()
    franja_horaria = (franja_horaria or "").strip().lower()

    alias_franja = {
        "manana": "06_11",
        "tarde": "12_17",
        "noche": "18_21",
        "madrugada": "22_05",
        "06_11": "06_11",
        "12_17": "12_17",
        "18_21": "18_21",
        "22_05": "22_05",
    }
    franja_codigo = alias_franja.get(franja_horaria)

    if tipo_dia not in {"laboral", "fin_semana"}:
        return _paso("filtro", "tipo_dia invalido. Usá: laboral o fin_semana.")
    if franja_codigo is None:
        return _paso(
            "filtro",
            "franja_horaria invalida. Usá: 06_11, 12_17, 18_21, 22_05 o alias manana/tarde/noche/madrugada.",
        )

    try:
        conn = psycopg.connect(conninfo())
    except Exception as exc:
        return _paso("postgres", _detalle_postgres(exc))

    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET statement_timeout = '30s'")
            try:
                cur.execute(
                    """
                    SELECT COUNT(*)::int AS total,
                           ROUND(AVG(indice_0_1)::numeric, 4) AS promedio,
                           ROUND(percentile_disc(0.5) WITHIN GROUP (ORDER BY indice_0_1)::numeric, 4) AS mediana,
                           ROUND(MAX(indice_0_1)::numeric, 4) AS maximo
                    FROM indice_tramo_ventana_rm
                    WHERE tipo_dia = %s
                      AND franja_horaria = %s
                    """,
                    (tipo_dia, franja_codigo),
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Falta la tabla indice_tramo_ventana_rm. Ejecutá servidor/sql/013_indice_final_con_e_y_niveles_rm.sql.",
                )

            base = cur.fetchone()

            cur.execute(
                """
                SELECT nivel_4, COUNT(*)::int AS n
                FROM indice_tramo_ventana_rm
                WHERE tipo_dia = %s
                  AND franja_horaria = %s
                GROUP BY nivel_4
                ORDER BY n DESC
                """,
                (tipo_dia, franja_codigo),
            )
            por_nivel_4 = cur.fetchall()

            cur.execute(
                """
                SELECT nivel_3, COUNT(*)::int AS n
                FROM indice_tramo_ventana_rm
                WHERE tipo_dia = %s
                  AND franja_horaria = %s
                GROUP BY nivel_3
                ORDER BY n DESC
                """,
                (tipo_dia, franja_codigo),
            )
            por_nivel_3 = cur.fetchall()

            cur.execute(
                """
                SELECT clase_via_preliminar,
                       COUNT(*)::int AS tramos,
                       ROUND(AVG(indice_0_1)::numeric, 4) AS indice_promedio,
                       ROUND(MAX(indice_0_1)::numeric, 4) AS indice_maximo
                FROM indice_tramo_ventana_rm
                WHERE tipo_dia = %s
                  AND franja_horaria = %s
                GROUP BY clase_via_preliminar
                ORDER BY indice_promedio DESC
                """,
                (tipo_dia, franja_codigo),
            )
            por_clase = cur.fetchall()

            cur.execute(
                """
                SELECT tramo_id,
                       osm_way_id,
                       highway,
                       clase_via_preliminar,
                       siniestros_n,
                       indice_0_1,
                       indice_0_100,
                       nivel_4
                FROM indice_tramo_ventana_rm
                WHERE tipo_dia = %s
                  AND franja_horaria = %s
                ORDER BY indice_0_1 DESC
                LIMIT 20
                """,
                (tipo_dia, franja_codigo),
            )
            top_tramos = cur.fetchall()

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "Resumen del indice para dashboard.",
                "filtros": {
                    "tipo_dia": tipo_dia,
                    "franja_horaria": franja_codigo,
                },
                "base": base,
                "por_nivel_4": por_nivel_4,
                "por_nivel_3": por_nivel_3,
                "por_clase": por_clase,
                "top_tramos": top_tramos,
            }
    finally:
        conn.close()


@app.get("/indice/dinamico")
def indice_dinamico_tramos(
    tipo_dia: str = Query(default="laboral"),
    franja_horaria: str = Query(default="06_11"),
    periodo: str | None = Query(default=None, description="Formato YYYY-MM"),
    nivel: str | None = Query(default=None),
    oeste: float = -180,
    sur: float = -85,
    este: float = 180,
    norte: float = 85,
    limit: int = Query(default=5000, ge=1, le=20000),
) -> dict:
    """GeoJSON de tramos con indice dinamico (ML) para un mes objetivo."""
    tipo_dia = (tipo_dia or "").strip().lower()
    franja_horaria = (franja_horaria or "").strip().lower()
    nivel = _filtro_comuna(nivel)
    periodo_inicio = _periodo_mes_inicio(periodo)

    if tipo_dia not in {"laboral", "fin_semana"}:
        return _paso("filtro", "tipo_dia invalido. Usa: laboral o fin_semana.")
    if franja_horaria not in {"06_11", "12_17", "18_21", "22_05"}:
        return _paso("filtro", "franja_horaria invalida. Usa: 06_11, 12_17, 18_21, 22_05.")
    if periodo is not None and periodo_inicio == "":
        return _paso("filtro", "periodo invalido. Usa formato YYYY-MM.")

    niveles_validos = {"bajo", "medio", "moderado", "alto", "muy_alto"}
    if nivel is not None and nivel.lower() not in niveles_validos:
        return _paso("filtro", "nivel invalido. Usa: bajo, medio, moderado, alto o muy_alto.")

    oeste = _acotar(oeste, -180, 180)
    este = _acotar(este, -180, 180)
    sur = _acotar(sur, -85, 85)
    norte = _acotar(norte, -85, 85)
    if sur > norte:
        sur, norte = norte, sur
    cajas = _envelopes(oeste, sur, este, norte)

    try:
        conn = psycopg.connect(conninfo())
    except Exception as exc:
        return _paso("postgres", _detalle_postgres(exc))

    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET statement_timeout = '30s'")
            try:
                cur.execute(
                    """
                    SELECT COALESCE(%s::date, MAX(periodo_objetivo)) AS periodo_objetivo
                    FROM indice_dinamico_tramo_mes_rm
                    WHERE tipo_dia = %s
                      AND franja_horaria = %s
                    """,
                    (periodo_inicio, tipo_dia, franja_horaria),
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Falta indice_dinamico_tramo_mes_rm. Ejecuta scripts/ejecutar_fase3_ml.sh.",
                )

            periodo_row = cur.fetchone()
            periodo_objetivo = periodo_row["periodo_objetivo"] if periodo_row else None
            if periodo_objetivo is None:
                return _paso("datos", "No hay score dinamico para los filtros solicitados.")

            cur.execute(
                """
                SELECT COUNT(*)::int AS total
                FROM indice_dinamico_tramo_mes_rm i
                WHERE i.periodo_objetivo = %s
                  AND i.tipo_dia = %s
                  AND i.franja_horaria = %s
                  AND (%s::text IS NULL OR i.nivel_4 = %s OR i.nivel_3 = %s)
                """,
                (periodo_objetivo, tipo_dia, franja_horaria, nivel, nivel, nivel),
            )
            total = cur.fetchone()["total"]

            features: list[dict] = []
            for caja in cajas:
                cur.execute(
                    """
                    SELECT
                      i.tramo_id,
                      i.osm_way_id,
                      i.highway,
                      i.clase_via_preliminar,
                      i.tipo_dia,
                      i.franja_horaria,
                      i.periodo_objetivo,
                      i.pred_siniestros_next,
                      i.indice_dinamico_0_1,
                      i.indice_dinamico_0_100,
                      i.nivel_4,
                      i.nivel_3,
                      ST_AsGeoJSON(v.geom)::text AS geom_json
                    FROM indice_dinamico_tramo_mes_rm i
                    JOIN red_vial_osm_rm_clasificada v
                      ON v.id = i.tramo_id
                    WHERE i.periodo_objetivo = %s
                      AND i.tipo_dia = %s
                      AND i.franja_horaria = %s
                      AND (%s::text IS NULL OR i.nivel_4 = %s OR i.nivel_3 = %s)
                      AND v.geom && ST_MakeEnvelope(%s, %s, %s, %s, 4326)
                    ORDER BY i.indice_dinamico_0_1 DESC
                    LIMIT %s
                    """,
                    (
                        periodo_objetivo,
                        tipo_dia,
                        franja_horaria,
                        nivel,
                        nivel,
                        nivel,
                        caja[0],
                        caja[1],
                        caja[2],
                        caja[3],
                        limit,
                    ),
                )
                for fila in cur.fetchall():
                    geom_json = fila.pop("geom_json")
                    if not geom_json:
                        continue
                    features.append(
                        {
                            "type": "Feature",
                            "geometry": json.loads(geom_json),
                            "properties": fila,
                        }
                    )

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "Tramos con indice dinamico (ML).",
                "filtros": {
                    "periodo_objetivo": str(periodo_objetivo),
                    "tipo_dia": tipo_dia,
                    "franja_horaria": franja_horaria,
                    "nivel": nivel,
                    "limit": limit,
                },
                "total": total,
                "devueltos": len(features),
                "geojson": {"type": "FeatureCollection", "features": features},
            }
    finally:
        conn.close()


@app.get("/indice/dinamico/resumen")
def indice_dinamico_resumen(
    tipo_dia: str = Query(default="laboral"),
    franja_horaria: str = Query(default="06_11"),
    periodo: str | None = Query(default=None, description="Formato YYYY-MM"),
) -> dict:
    """Resumen agregado del indice dinamico para dashboard."""
    tipo_dia = (tipo_dia or "").strip().lower()
    franja_horaria = (franja_horaria or "").strip().lower()
    periodo_inicio = _periodo_mes_inicio(periodo)

    if tipo_dia not in {"laboral", "fin_semana"}:
        return _paso("filtro", "tipo_dia invalido. Usa: laboral o fin_semana.")
    if franja_horaria not in {"06_11", "12_17", "18_21", "22_05"}:
        return _paso("filtro", "franja_horaria invalida. Usa: 06_11, 12_17, 18_21, 22_05.")
    if periodo is not None and periodo_inicio == "":
        return _paso("filtro", "periodo invalido. Usa formato YYYY-MM.")

    try:
        conn = psycopg.connect(conninfo())
    except Exception as exc:
        return _paso("postgres", _detalle_postgres(exc))

    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET statement_timeout = '30s'")
            try:
                cur.execute(
                    """
                    SELECT COALESCE(%s::date, MAX(periodo_objetivo)) AS periodo_objetivo
                    FROM indice_dinamico_tramo_mes_rm
                    WHERE tipo_dia = %s
                      AND franja_horaria = %s
                    """,
                    (periodo_inicio, tipo_dia, franja_horaria),
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Falta indice_dinamico_tramo_mes_rm. Ejecuta scripts/ejecutar_fase3_ml.sh.",
                )

            periodo_row = cur.fetchone()
            periodo_objetivo = periodo_row["periodo_objetivo"] if periodo_row else None
            if periodo_objetivo is None:
                return _paso("datos", "No hay score dinamico para los filtros solicitados.")

            cur.execute(
                """
                SELECT COUNT(*)::int AS total,
                       ROUND(AVG(indice_dinamico_0_1)::numeric, 4) AS promedio,
                       ROUND(percentile_disc(0.5) WITHIN GROUP (ORDER BY indice_dinamico_0_1)::numeric, 4) AS mediana,
                       ROUND(MAX(indice_dinamico_0_1)::numeric, 4) AS maximo
                FROM indice_dinamico_tramo_mes_rm
                WHERE periodo_objetivo = %s
                  AND tipo_dia = %s
                  AND franja_horaria = %s
                """,
                (periodo_objetivo, tipo_dia, franja_horaria),
            )
            base = cur.fetchone()

            cur.execute(
                """
                SELECT nivel_4, COUNT(*)::int AS n
                FROM indice_dinamico_tramo_mes_rm
                WHERE periodo_objetivo = %s
                  AND tipo_dia = %s
                  AND franja_horaria = %s
                GROUP BY nivel_4
                ORDER BY n DESC
                """,
                (periodo_objetivo, tipo_dia, franja_horaria),
            )
            por_nivel_4 = cur.fetchall()

            cur.execute(
                """
                SELECT clase_via_preliminar,
                       COUNT(*)::int AS tramos,
                       ROUND(AVG(indice_dinamico_0_1)::numeric, 4) AS indice_promedio,
                       ROUND(MAX(indice_dinamico_0_1)::numeric, 4) AS indice_maximo
                FROM indice_dinamico_tramo_mes_rm
                WHERE periodo_objetivo = %s
                  AND tipo_dia = %s
                  AND franja_horaria = %s
                GROUP BY clase_via_preliminar
                ORDER BY indice_promedio DESC
                """,
                (periodo_objetivo, tipo_dia, franja_horaria),
            )
            por_clase = cur.fetchall()

            cur.execute(
                """
                SELECT tramo_id,
                       osm_way_id,
                       highway,
                       clase_via_preliminar,
                       pred_siniestros_next,
                       indice_dinamico_0_1,
                       indice_dinamico_0_100,
                       nivel_4
                FROM indice_dinamico_tramo_mes_rm
                WHERE periodo_objetivo = %s
                  AND tipo_dia = %s
                  AND franja_horaria = %s
                ORDER BY indice_dinamico_0_1 DESC
                LIMIT 20
                """,
                (periodo_objetivo, tipo_dia, franja_horaria),
            )
            top_tramos = cur.fetchall()

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "Resumen del indice dinamico para dashboard.",
                "filtros": {
                    "periodo_objetivo": str(periodo_objetivo),
                    "tipo_dia": tipo_dia,
                    "franja_horaria": franja_horaria,
                },
                "base": base,
                "por_nivel_4": por_nivel_4,
                "por_clase": por_clase,
                "top_tramos": top_tramos,
            }
    finally:
        conn.close()
