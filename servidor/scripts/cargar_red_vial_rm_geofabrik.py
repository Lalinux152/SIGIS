#!/usr/bin/env python3
"""Carga red vial OSM de RM desde Geofabrik (shapefile) a PostGIS.

Este flujo evita Overpass y funciona aunque haya bloqueo/rate-limit.
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
import urllib.request
import zipfile
from pathlib import Path

import psycopg
import shapefile  # pyshp

RAIZ = Path(__file__).resolve().parents[1]
ENV = RAIZ / ".env"
DATOS = RAIZ / "datos"
ZIP = DATOS / "chile-latest-free.shp.zip"
UNZIP = DATOS / "chile-shp"
URLS = [
    # Fallbacks por compatibilidad historica.
    "https://download.geofabrik.de/south-america/chile/chile-latest.shp.zip",
    "https://download.geofabrik.de/south-america/chile-latest.shp.zip",
]
CHILE_PAGE = "https://download.geofabrik.de/south-america/chile.html"
BASE_GEOFABRIK = "https://download.geofabrik.de"

# BBox aproximado RM: (west, south, east, north)
RM_BBOX = (-71.95, -34.95, -69.45, -32.85)


def leer_env(ruta: Path) -> dict[str, str]:
    valores: dict[str, str] = {}
    for linea in ruta.read_text(encoding="utf-8").splitlines():
        linea = linea.strip()
        if not linea or linea.startswith("#") or "=" not in linea:
            continue
        clave, valor = linea.split("=", 1)
        valores[clave.strip()] = valor.strip().strip('"').strip("'")
    return valores


def conninfo(env: dict[str, str]) -> str:
    return (
        f"host={env.get('PGHOST', 'localhost')} "
        f"port={env.get('PGPORT', '5432')} "
        f"dbname={env.get('PGDATABASE', 'mapa')} "
        f"user={env.get('PGUSER', 'sigis')} "
        f"password={env.get('PGPASSWORD', '')} "
        "connect_timeout=8"
    )


def descargar_zip() -> None:
    DATOS.mkdir(parents=True, exist_ok=True)
    if ZIP.exists() and ZIP.stat().st_size > 0 and zip_valido(ZIP):
        print(f"Usando zip existente: {ZIP}", flush=True)
        return
    if ZIP.exists() and ZIP.stat().st_size > 0:
        print("Zip existente incompleto/corrupto, se descargara nuevamente limpio...", flush=True)
        ZIP.unlink(missing_ok=True)
    print("Descargando shapefile de Geofabrik...", flush=True)
    ultimo_error: Exception | None = None
    urls = resolver_urls_descarga() + URLS
    # Remueve duplicadas preservando orden.
    urls = list(dict.fromkeys(urls))
    for url in urls:
        try:
            print(f"Intentando: {url}", flush=True)
            ZIP.unlink(missing_ok=True)
            subprocess.run(["wget", "-O", str(ZIP), url], check=True)
            if ZIP.exists() and ZIP.stat().st_size > 0:
                if zip_valido(ZIP):
                    return
                print("Zip descargado invalido, probando otra URL...", flush=True)
                ZIP.unlink(missing_ok=True)
        except Exception as exc:
            ultimo_error = exc

    raise RuntimeError(f"No se pudo descargar shapefile de Geofabrik: {ultimo_error}")


def resolver_urls_descarga() -> list[str]:
    """Obtiene la URL mas reciente de shapefile disponible en la pagina de Chile.

    Geofabrik retiro chile-latest-free.shp.zip; en su lugar publica snapshots
    fechados chile-YYMMDD-free.shp.zip.
    """
    try:
        with urllib.request.urlopen(CHILE_PAGE, timeout=60) as resp:
            html = resp.read().decode("utf-8", errors="replace")
    except Exception:
        return []

    rutas = re.findall(r'href="(https://download\.geofabrik\.de/south-america/chile/chile-\d{6}-free\.shp\.zip)"', html)
    if not rutas:
        return []

    # El patron YYMMDD ordena lexicograficamente para quedarse con el mas nuevo.
    ultimo = sorted(set(rutas))[-1]
    return [ultimo]


def zip_valido(path: Path) -> bool:
    if not zipfile.is_zipfile(path):
        return False
    try:
        with zipfile.ZipFile(path, "r") as zf:
            return zf.testzip() is None
    except Exception:
        return False


def extraer_zip() -> None:
    UNZIP.mkdir(parents=True, exist_ok=True)
    print("Extrayendo shapefile...", flush=True)
    with zipfile.ZipFile(ZIP, "r") as zf:
        zf.extractall(UNZIP)


def buscar_shp_vias() -> Path:
    candidatos = sorted(UNZIP.rglob("*roads_free_1.shp"))
    if not candidatos:
        raise RuntimeError("No se encontro *roads_free_1.shp dentro del zip de Geofabrik")
    return candidatos[0]


def cruza_bbox(shape_bbox: list[float], bbox: tuple[float, float, float, float]) -> bool:
    minx, miny, maxx, maxy = shape_bbox
    west, south, east, north = bbox
    return not (maxx < west or minx > east or maxy < south or miny > north)


def wkt_linestring(coords: list[tuple[float, float]]) -> str:
    pts = ", ".join(f"{x} {y}" for x, y in coords)
    return f"LINESTRING({pts})"


def partes_a_rows(sr: shapefile.ShapeRecord) -> list[tuple]:
    shp = sr.shape
    rec = sr.record.as_dict()

    osm_id = rec.get("osm_id")
    fclass = rec.get("fclass")
    name = rec.get("name")
    oneway = rec.get("oneway")
    maxspeed = rec.get("maxspeed")
    bridge = rec.get("bridge")
    tunnel = rec.get("tunnel")

    puntos = shp.points
    partes = list(shp.parts) + [len(puntos)]

    filas: list[tuple] = []
    for i in range(len(partes) - 1):
        a, b = partes[i], partes[i + 1]
        tramo = puntos[a:b]
        if len(tramo) < 2:
            continue
        wkt = wkt_linestring([(float(x), float(y)) for x, y in tramo])
        filas.append((osm_id, fclass, name, maxspeed, oneway, bridge, tunnel, wkt))
    return filas


def crear_tabla(cur: psycopg.Cursor) -> None:
    cur.execute(
        """
        CREATE TABLE IF NOT EXISTS red_vial_osm_rm (
          id bigserial PRIMARY KEY,
          osm_way_id bigint,
          highway text,
          nombre text,
          maxspeed text,
          lanes text,
          lit text,
          surface text,
          oneway text,
          bridge text,
          tunnel text,
          length_m double precision,
          geom geometry(LineString, 4326) NOT NULL
        )
        """
    )


def cargar_filas(cur: psycopg.Cursor, filas: list[tuple], batch_size: int = 2000) -> None:
    cur.execute("TRUNCATE red_vial_osm_rm")
    sql = """
        INSERT INTO red_vial_osm_rm (
            osm_way_id, highway, nombre, maxspeed, oneway, bridge, tunnel, geom
        ) VALUES (
            %s, %s, %s, %s, %s, %s, %s, ST_SetSRID(ST_GeomFromText(%s), 4326)
        )
    """
    total = len(filas)
    for i in range(0, total, batch_size):
        bloque = filas[i : i + batch_size]
        cur.executemany(sql, bloque)
        print(f"Insertados {min(i + batch_size, total)}/{total}", flush=True)


def postprocesar(cur: psycopg.Cursor) -> None:
    cur.execute("UPDATE red_vial_osm_rm SET length_m = ST_Length(geom::geography)")
    cur.execute(
        "CREATE INDEX IF NOT EXISTS red_vial_osm_rm_geom_gix ON red_vial_osm_rm USING GIST (geom)"
    )
    cur.execute(
        "CREATE INDEX IF NOT EXISTS red_vial_osm_rm_highway_idx ON red_vial_osm_rm (highway)"
    )
    cur.execute("ANALYZE red_vial_osm_rm")


def main() -> None:
    env = leer_env(ENV)

    descargar_zip()
    extraer_zip()
    shp_path = buscar_shp_vias()
    print(f"Leyendo vias desde: {shp_path}", flush=True)

    reader = shapefile.Reader(str(shp_path), encoding="utf-8")

    filas: list[tuple] = []
    vistos = 0
    for sr in reader.iterShapeRecords():
        vistos += 1
        if vistos % 100000 == 0:
            print(f"Leidos {vistos} registros...", flush=True)

        if not cruza_bbox(sr.shape.bbox, RM_BBOX):
            continue

        filas.extend(partes_a_rows(sr))

    if not filas:
        raise RuntimeError("No se encontraron vias en el bbox RM con el shapefile descargado")

    print(f"Vias/partes a insertar: {len(filas)}", flush=True)

    with psycopg.connect(conninfo(env)) as conn:
        with conn.cursor() as cur:
            crear_tabla(cur)
            cargar_filas(cur, filas)
            postprocesar(cur)
        conn.commit()

    print("Carga completada en tabla red_vial_osm_rm", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"Error: {exc}", file=sys.stderr)
        sys.exit(1)
