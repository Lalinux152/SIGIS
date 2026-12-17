#!/usr/bin/env python3
"""Carga capas de entorno de OpenStreetMap (Geofabrik) para la Región Metropolitana.

Usa el mismo zip que cargar_red_vial_rm_geofabrik.py (datos/chile-latest-free.shp.zip,
extraído en datos/chile-shp) y deja dos tablas:

  osm_puntos_rm   puntos de las capas traffic, transport y pois
                  (semáforos, cruces peatonales, PARE, paraderos, colegios, comercio...)
  osm_landuse_rm  polígonos de uso de suelo urbano (residencial, comercial, retail, industrial)

Las variables por tramo las calcula sql/023_fase3_entorno_tramo_rm.sql.
Ejecutar después de cargar_red_vial_rm_geofabrik.py.
"""

from __future__ import annotations

import io
import json
import sys
from pathlib import Path

import psycopg
import shapefile  # pyshp

sys.path.insert(0, str(Path(__file__).resolve().parent))
import cargar_red_vial_rm_geofabrik as red  # noqa: E402

CAPAS_PUNTOS = ["traffic", "transport", "pois"]
LANDUSE_URBANO = {"residential", "commercial", "retail", "industrial"}


def buscar_shp(capa: str) -> Path:
    candidatos = sorted(red.UNZIP.rglob(f"gis_osm_{capa}_free_1.shp"))
    if not candidatos:
        raise RuntimeError(f"No se encontró gis_osm_{capa}_free_1.shp en {red.UNZIP}")
    return candidatos[0]


def dentro_rm(x: float, y: float) -> bool:
    oeste, sur, este, norte = red.RM_BBOX
    return oeste <= x <= este and sur <= y <= norte


def cargar_puntos(cur: psycopg.Cursor) -> None:
    cur.execute("DROP TABLE IF EXISTS osm_puntos_rm")
    cur.execute(
        """
        CREATE TABLE osm_puntos_rm (
          osm_id bigint,
          capa text NOT NULL,
          fclass text NOT NULL,
          geom geometry(Point, 4326) NOT NULL
        )
        """
    )
    for capa in CAPAS_PUNTOS:
        reader = shapefile.Reader(str(buscar_shp(capa)), encoding="utf-8")
        campos = [f[0] for f in reader.fields[1:]]
        i_id, i_fc = campos.index("osm_id"), campos.index("fclass")
        buf = io.StringIO()
        n = 0
        for sr in reader.iterShapeRecords():
            if not sr.shape.points:
                continue
            x, y = sr.shape.points[0]
            if not dentro_rm(x, y):
                continue
            buf.write(f"{sr.record[i_id]}\t{capa}\t{sr.record[i_fc]}\tSRID=4326;POINT({x} {y})\n")
            n += 1
        buf.seek(0)
        with cur.copy("COPY osm_puntos_rm (osm_id, capa, fclass, geom) FROM STDIN") as cp:
            cp.write(buf.read())
        print(f"{capa}: {n} puntos en la RM", flush=True)
    cur.execute("CREATE INDEX osm_puntos_rm_geom_gix ON osm_puntos_rm USING GIST (geom)")
    cur.execute("CREATE INDEX osm_puntos_rm_fclass_idx ON osm_puntos_rm (fclass)")
    cur.execute("ANALYZE osm_puntos_rm")


def cargar_landuse(cur: psycopg.Cursor) -> None:
    cur.execute("DROP TABLE IF EXISTS osm_landuse_rm")
    cur.execute(
        """
        CREATE TABLE osm_landuse_rm (
          osm_id bigint,
          fclass text NOT NULL,
          geom geometry(MultiPolygon, 4326) NOT NULL
        )
        """
    )
    reader = shapefile.Reader(str(buscar_shp("landuse_a")), encoding="utf-8")
    campos = [f[0] for f in reader.fields[1:]]
    i_id, i_fc = campos.index("osm_id"), campos.index("fclass")
    filas = []
    vacios = 0
    for i, rec in enumerate(reader.iterRecords()):
        fclass = rec[i_fc]
        if fclass not in LANDUSE_URBANO:
            continue
        try:
            shape = reader.shape(i)
        except shapefile.ShapefileException:
            vacios += 1  # el shapefile trae algunos polígonos sin puntos; pyshp 3 los rechaza
            continue
        if not red.cruza_bbox(shape.bbox, red.RM_BBOX):
            continue
        filas.append((rec[i_id], fclass, json.dumps(shape.__geo_interface__)))
    if vacios:
        print(f"landuse: {vacios} polígonos sin geometría omitidos", flush=True)
    cur.executemany(
        """
        INSERT INTO osm_landuse_rm (osm_id, fclass, geom)
        VALUES (%s, %s, ST_Multi(ST_CollectionExtract(
          ST_MakeValid(ST_SetSRID(ST_GeomFromGeoJSON(%s), 4326)), 3)))
        """,
        filas,
    )
    # ST_MakeValid puede devolver colecciones: CollectionExtract deja solo los polígonos.
    cur.execute("DELETE FROM osm_landuse_rm WHERE ST_IsEmpty(geom)")
    cur.execute("CREATE INDEX osm_landuse_rm_geom_gix ON osm_landuse_rm USING GIST (geom)")
    cur.execute("ANALYZE osm_landuse_rm")
    print(f"landuse urbano: {len(filas)} polígonos en la RM", flush=True)


def main() -> None:
    if not red.UNZIP.exists():
        red.descargar_zip()
        red.extraer_zip()
    env = red.leer_env(red.ENV)
    with psycopg.connect(red.conninfo(env)) as conn:
        with conn.cursor() as cur:
            cur.execute("SET statement_timeout = 0")
            cargar_puntos(cur)
            cargar_landuse(cur)
            cur.execute("SELECT capa, fclass, COUNT(*) FROM osm_puntos_rm GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 12")
            for fila in cur.fetchall():
                print("  ", fila)
        conn.commit()


if __name__ == "__main__":
    main()
