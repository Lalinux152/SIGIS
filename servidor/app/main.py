"""API de SIGIS: salud de PostGIS y ubicaciones de la tabla siniestros."""

import os
from pathlib import Path

import psycopg
from dotenv import load_dotenv
from fastapi import FastAPI, Query
from fastapi.middleware.cors import CORSMiddleware
from psycopg.rows import dict_row

load_dotenv(Path(__file__).resolve().parent.parent / ".env")

app = FastAPI(title="SIGIS", version="0.1.0")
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
                               longitud::float8 AS lng,
                               latitud::float8 AS lat
                        FROM siniestros
                        WHERE geom && ST_MakeEnvelope(%s, %s, %s, %s, 4326)
                        LIMIT 5000
                        """,
                        caja,
                    )
                    for fila in cur.fetchall():
                        lugar = fila["comuna"] or fila["region"] or "sin comuna"
                        features.append(
                            _feature(
                                fila["lng"],
                                fila["lat"],
                                {
                                    "agrupado": False,
                                    "cantidad": 1,
                                    "fallecidos": fila["fallecidos"],
                                    "etiqueta": "",
                                    "titulo": fila["tipo"],
                                    "detalle": (
                                        f"{fila['fecha']} · {lugar} · "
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


@app.get("/siniestros/listado")
def siniestros_listado(
    anio: int | None = Query(default=None, ge=2020, le=2025),
    comuna: str | None = None,
    limit: int = Query(default=500, ge=1, le=5000),
    offset: int = Query(default=0, ge=0),
) -> dict:
    """Listado simple para tablas y depuración de frontend."""
    comuna = _filtro_comuna(comuna)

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
                    SELECT COUNT(*)::int AS total
                    FROM siniestros
                    WHERE (%s::int IS NULL OR anio = %s)
                      AND (%s::text IS NULL OR comuna = %s)
                    """,
                    (anio, anio, comuna, comuna),
                )
            except psycopg.errors.UndefinedTable:
                conn.rollback()
                return _paso(
                    "tabla",
                    "Falta la tabla siniestros. Ejecutá servidor/sql/002_siniestros.sql "
                    "y servidor/scripts/cargar_siniestros.py.",
                )

            total = cur.fetchone()["total"]
            cur.execute(
                """
                SELECT fid,
                       fecha::text AS fecha,
                       anio,
                       COALESCE(comuna, '') AS comuna,
                       COALESCE(region, '') AS region,
                       COALESCE(tipo_siniestro, 'Siniestro') AS tipo_siniestro,
                       COALESCE(fallecidos, 0)::int AS fallecidos,
                       COALESCE(total_lesionados, 0)::int AS lesionados,
                       latitud::float8 AS lat,
                       longitud::float8 AS lng
                FROM siniestros
                WHERE (%s::int IS NULL OR anio = %s)
                  AND (%s::text IS NULL OR comuna = %s)
                ORDER BY fecha DESC, fid DESC
                LIMIT %s OFFSET %s
                """,
                (anio, anio, comuna, comuna, limit, offset),
            )
            filas = cur.fetchall()

            return {
                "ok": True,
                "paso": "listo",
                "detalle": "Listado filtrado de siniestros.",
                "filtros": {
                    "anio": anio,
                    "comuna": comuna,
                    "limit": limit,
                    "offset": offset,
                },
                "total": total,
                "devueltos": len(filas),
                "filas": filas,
            }
    finally:
        conn.close()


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
