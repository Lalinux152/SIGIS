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
from .velocidad import RADIO_CALLE_M, elegir_calle, normalizar_rumbo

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


def _nivel_cuadra(fallecidos: int, cantidad: int) -> tuple[str, str]:
    if fallecidos > 0:
        return "alto", "Alto"
    if cantidad > 0:
        return "medio", "Medio"
    return "bajo", ""


# Por encima de esto la vista trae demasiadas cuadras: la consulta pasa de 20 s
# y el GeoJSON no entra en el canal de Android. Hay que acercar el mapa.
_MAX_CUADRAS_VISTA = 1800
# Un polígono de relleno quedó con decenas de miles de km². Unirlo por su
# caja completa recorre casi todos los siniestros y la consulta no termina.
_AREA_MAX_CUADRA_M2 = 2_000_000


def _features_cuadras(cur, oeste: float, sur: float, este: float, norte: float) -> list[dict]:
    """Pinta cada cuadra. Donde no hay calles, la cara se estira hasta la calle siguiente."""
    cur.execute("SELECT to_regclass('public.cuadras_rm') AS tabla")
    if cur.fetchone()["tabla"] is None:
        raise LookupError(
            "Todavía no están listas las cuadras. Se están armando a partir de las calles."
        )
    cur.execute(
        """
        WITH vista AS (
          SELECT ST_MakeEnvelope(%s, %s, %s, %s, 4326) AS geom
        ),
        caras AS (
          SELECT
            c.id,
            c.area_m2,
            CASE
              WHEN c.area_m2 > ST_Area(v.geom::geography) * 1.15
                THEN ST_CollectionExtract(ST_Intersection(c.geom, v.geom), 3)
              ELSE c.geom
            END AS geom
          FROM cuadras_rm c
          JOIN vista v ON c.geom && v.geom
          WHERE c.area_m2 <= %s
        ),
        limpias AS (
          SELECT id, area_m2, (ST_Dump(geom)).geom AS geom
          FROM caras
          WHERE geom IS NOT NULL AND NOT ST_IsEmpty(geom)
        )
        SELECT
          l.id,
          l.area_m2,
          COALESCE(COUNT(s.fid), 0)::int AS cantidad,
          COALESCE(COUNT(s.fid) FILTER (WHERE COALESCE(s.fallecidos, 0) > 0), 0)::int AS con_muertos,
          COALESCE(SUM(COALESCE(s.fallecidos, 0)), 0)::int AS fallecidos,
          ST_X(ST_PointOnSurface(l.geom))::float8 AS lng,
          ST_Y(ST_PointOnSurface(l.geom))::float8 AS lat,
          ST_AsGeoJSON(ST_SimplifyPreserveTopology(l.geom, 0.00002), 5)::text AS geom_json
        FROM limpias l
        LEFT JOIN siniestros s
          ON s.geom && ST_Expand(l.geom, 0.00028)
         AND ST_DWithin(l.geom::geography, s.geom::geography, 22)
        WHERE GeometryType(l.geom) IN ('POLYGON', 'MULTIPOLYGON')
          AND ST_Area(l.geom::geography) > 80
        GROUP BY l.id, l.area_m2, l.geom
        """,
        (oeste, sur, este, norte, _AREA_MAX_CUADRA_M2),
    )
    features: list[dict] = []
    for fila in cur.fetchall():
        if not fila["geom_json"] or fila["lng"] is None or fila["lat"] is None:
            continue
        cantidad = int(fila["cantidad"])
        fallecidos = int(fila["fallecidos"])
        con_muertos = int(fila["con_muertos"])
        nivel, rotulo = _nivel_cuadra(fallecidos, cantidad)
        achurado = cantidad > 0 and con_muertos / cantidad > 0.70
        area = float(fila["area_m2"] or 0)
        radio = max(120, min(1500, int(area ** 0.5)))
        parte = (
            f"{con_muertos} de {cantidad} siniestros con fallecidos"
            if cantidad
            else "Sin siniestros"
        )
        features.append(
            {
                "type": "Feature",
                "geometry": json.loads(fila["geom_json"]),
                "properties": {
                    "agrupado": True,
                    "cantidad": cantidad,
                    "fallecidos": fallecidos,
                    "con_muertos": con_muertos,
                    "nivel_zona": nivel,
                    "etiqueta_zona": rotulo,
                    "achurado": achurado,
                    "rotular": False,
                    "lng": fila["lng"],
                    "lat": fila["lat"],
                    "radio": radio,
                    "titulo": (
                        f"Cuadra · {cantidad} siniestros"
                        if cantidad
                        else "Cuadra sin siniestros"
                    ),
                    "detalle": (
                        f"{parte}. "
                        "La cuadra llega hasta las calles que la rodean."
                    ),
                },
            }
        )
    return features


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
    """Pinta las cuadras de la vista. Las calles y el agua quedan sin cubrir."""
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
            cur.execute("SET statement_timeout = '40s'")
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

            try:
                cuadras_vista = 0
                for caja in cajas:
                    cur.execute(
                        """
                        SELECT COUNT(*)::int AS n
                        FROM cuadras_rm
                        WHERE geom && ST_MakeEnvelope(%s, %s, %s, %s, 4326)
                          AND area_m2 <= %s
                        """,
                        (*caja, _AREA_MAX_CUADRA_M2),
                    )
                    cuadras_vista += cur.fetchone()["n"]
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "cuadras",
                    "Todavía no están listas las cuadras. Se están armando a partir de las calles.",
                )
            if cuadras_vista > _MAX_CUADRAS_VISTA:
                return {
                    "ok": True,
                    "paso": "zoom",
                    "detalle": "Hay demasiadas cuadras en esta vista.",
                    "aviso": "Acercá el mapa para pintar las cuadras.",
                    "total": total,
                    "en_vista": en_vista,
                    "devueltos": 0,
                    "agrupados": True,
                    "recorte": False,
                    "geojson": {"type": "FeatureCollection", "features": []},
                }

            features: list[dict] = []
            try:
                for caja in cajas:
                    features.extend(_features_cuadras(cur, *caja))
            except LookupError as exc:
                return _paso("cuadras", str(exc))

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "Cuadras pintadas entre las calles. El agua queda libre.",
                "total": total,
                "en_vista": en_vista,
                "devueltos": len(features),
                "agrupados": True,
                "recorte": False,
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


@app.get("/velocidad/limite")
def velocidad_limite(
    lng: float = Query(..., ge=-180, le=180),
    lat: float = Query(..., ge=-90, le=90),
    rumbo: float | None = Query(default=None),
) -> dict:
    """Límite de la calle más cercana. Solo responde dentro de la Región Metropolitana."""
    try:
        conn = psycopg.connect(conninfo())
    except Exception as exc:
        return _paso("postgres", _detalle_postgres(exc))

    punto = (lng, lat)
    try:
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SET statement_timeout = '8s'")
            try:
                cur.execute(
                    """
                    SELECT ST_Covers(
                             geom,
                             ST_SetSRID(ST_MakePoint(%s, %s), 4326)
                           ) AS dentro
                    FROM limite_region_metropolitana
                    """,
                    punto,
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Faltan los límites de velocidad de la RM. "
                    "Ejecutá servidor/scripts/cargar_limites_velocidad_rm.py.",
                )
            region = cur.fetchone()
            if region is None or not region["dentro"]:
                return {
                    "ok": True,
                    "en_rm": False,
                    "limite_kmh": None,
                    "fuente": None,
                    "calle": None,
                    "distancia_m": None,
                    "detalle": "Fuera de la Región Metropolitana. La alerta no aplica.",
                }

            try:
                cur.execute(
                    """
                    WITH punto AS (
                      SELECT ST_SetSRID(ST_MakePoint(%s, %s), 4326) AS geom
                    )
                    SELECT
                      c.tramo_id,
                      c.nombre,
                      c.highway,
                      c.oneway,
                      c.limite_kmh,
                      c.fuente,
                      ST_Distance(c.geom::geography, p.geom::geography)::float8 AS distancia_m,
                      degrees(ST_Azimuth(
                        ST_LineInterpolatePoint(
                          c.geom,
                          GREATEST(
                            ST_LineLocatePoint(c.geom, p.geom)
                              - LEAST(15.0 / NULLIF(ST_Length(c.geom::geography), 0), 0.49),
                            0
                          )
                        ),
                        ST_LineInterpolatePoint(
                          c.geom,
                          LEAST(
                            ST_LineLocatePoint(c.geom, p.geom)
                              + LEAST(15.0 / NULLIF(ST_Length(c.geom::geography), 0), 0.49),
                            1
                          )
                        )
                      ))::float8 AS azimut
                    FROM limite_velocidad_calle_rm c
                    CROSS JOIN punto p
                    WHERE c.geom && ST_Expand(p.geom, 0.001)
                      AND ST_DWithin(c.geom::geography, p.geom::geography, %s)
                    ORDER BY c.geom <-> p.geom
                    LIMIT 8
                    """,
                    (lng, lat, RADIO_CALLE_M),
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Faltan los límites de velocidad de la RM. "
                    "Ejecutá servidor/scripts/cargar_limites_velocidad_rm.py.",
                )
            candidatos = [dict(fila) for fila in cur.fetchall()]
    finally:
        conn.close()

    elegida = elegir_calle(candidatos, normalizar_rumbo(rumbo))
    if elegida is None:
        return {
            "ok": True,
            "en_rm": True,
            "limite_kmh": None,
            "fuente": None,
            "calle": None,
            "distancia_m": None,
            "detalle": "No hay una calle de la red a menos de 40 m.",
        }
    return {
        "ok": True,
        "en_rm": True,
        "limite_kmh": int(elegida["limite_kmh"]),
        "fuente": elegida["fuente"],
        "calle": elegida["nombre"] or "",
        "highway": elegida["highway"],
        "distancia_m": round(float(elegida["distancia_m"]), 1),
        "tramo_id": elegida["tramo_id"],
        "detalle": "Límite de la calle más próxima en la Región Metropolitana.",
    }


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


@app.get("/siniestros/zona/resumen")
def siniestros_zona_resumen(
        lng: float,
        lat: float,
        radio_m: int = Query(default=500, ge=100, le=5000),
) -> dict:
        """Resumen local alrededor de un punto para panel informativo de zona."""
        if lng < -180 or lng > 180:
                return _paso("filtro", "Longitud fuera de rango.")
        if lat < -90 or lat > 90:
                return _paso("filtro", "Latitud fuera de rango.")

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
                                        WITH zona AS (
                                            SELECT *
                                            FROM siniestros s
                                            WHERE ST_DWithin(
                                                s.geom::geography,
                                                ST_SetSRID(ST_MakePoint(%s, %s), 4326)::geography,
                                                %s
                                            )
                                        )
                                        SELECT COUNT(*)::int AS total
                                        FROM zona
                                        """,
                                        (lng, lat, radio_m),
                                )
                        except psycopg.errors.UndefinedTable:
                                conn.rollback()
                                return _paso(
                                        "tabla",
                                        "Falta la tabla siniestros. Ejecutá servidor/sql/002_siniestros.sql y servidor/scripts/cargar_siniestros.py.",
                                )

                        total = (cur.fetchone() or {}).get("total") or 0
                        if total == 0:
                                return {
                                        "ok": True,
                                        "paso": "listo",
                                        "detalle": "Sin siniestros en el radio consultado.",
                                        "filtros": {"lng": lng, "lat": lat, "radio_m": radio_m},
                                        "frecuencia": 0,
                                        "tipo_predominante": "Sin datos",
                                        "causa_principal": "Sin datos",
                                        "horarios_mayor_riesgo": [],
                                }

                        cur.execute(
                                """
                                WITH zona AS (
                                    SELECT *
                                    FROM siniestros s
                                    WHERE ST_DWithin(
                                        s.geom::geography,
                                        ST_SetSRID(ST_MakePoint(%s, %s), 4326)::geography,
                                        %s
                                    )
                                )
                                SELECT COALESCE(NULLIF(tipo_siniestro, ''), 'Sin tipo') AS tipo,
                                             COUNT(*)::int AS n
                                FROM zona
                                GROUP BY 1
                                ORDER BY n DESC
                                LIMIT 1
                                """,
                                (lng, lat, radio_m),
                        )
                        tipo_row = cur.fetchone() or {}

                        cur.execute(
                                """
                                WITH zona AS (
                                    SELECT *
                                    FROM siniestros s
                                    WHERE ST_DWithin(
                                        s.geom::geography,
                                        ST_SetSRID(ST_MakePoint(%s, %s), 4326)::geography,
                                        %s
                                    )
                                )
                                SELECT COALESCE(NULLIF(causa_nueva, ''), NULLIF(causa, ''), 'Sin causa') AS causa,
                                             COUNT(*)::int AS n
                                FROM zona
                                GROUP BY 1
                                ORDER BY n DESC
                                LIMIT 1
                                """,
                                (lng, lat, radio_m),
                        )
                        causa_row = cur.fetchone() or {}

                        cur.execute(
                                """
                                WITH zona AS (
                                    SELECT *
                                    FROM siniestros s
                                    WHERE ST_DWithin(
                                        s.geom::geography,
                                        ST_SetSRID(ST_MakePoint(%s, %s), 4326)::geography,
                                        %s
                                    )
                                ), franjas AS (
                                    SELECT CASE
                                                     WHEN hora_aprox BETWEEN 6 AND 11 THEN '06_11 (manana)'
                                                     WHEN hora_aprox BETWEEN 12 AND 17 THEN '12_17 (tarde)'
                                                     WHEN hora_aprox BETWEEN 18 AND 21 THEN '18_21 (noche)'
                                                     ELSE '22_05 (madrugada)'
                                                 END AS franja
                                    FROM zona
                                )
                                SELECT franja, COUNT(*)::int AS n
                                FROM franjas
                                GROUP BY franja
                                ORDER BY n DESC, franja
                                LIMIT 2
                                """,
                                (lng, lat, radio_m),
                        )
                        horarios = cur.fetchall()

                        return {
                                "ok": True,
                                "paso": "listo",
                                "detalle": "Resumen de siniestros en zona local.",
                                "filtros": {"lng": lng, "lat": lat, "radio_m": radio_m},
                                "frecuencia": total,
                                "tipo_predominante": tipo_row.get("tipo") or "Sin tipo",
                                "causa_principal": causa_row.get("causa") or "Sin causa",
                                "horarios_mayor_riesgo": horarios,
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
