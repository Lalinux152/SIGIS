"""Arma las cuadras de la RM a partir de la red vial.

Cada polígono cerrado por calles queda guardado. Las zonas que no cierran
una cuadra (cerros, bordes, predios grandes) se rellenan al final con lo
que queda entre esas cuadras, así el terreno sigue pintado hasta la calle
más próxima.
"""

import os
from pathlib import Path

import psycopg
from dotenv import load_dotenv

load_dotenv(Path(__file__).resolve().parent.parent / ".env")

PASO = 0.05
MARGEN = 0.01
AREA_MIN = 120


def conninfo() -> str:
    url = os.getenv("DATABASE_URL")
    if url:
        return url
    return (
        f"host={os.getenv('PGHOST', 'localhost')} "
        f"port={os.getenv('PGPORT', '5432')} "
        f"dbname={os.getenv('PGDATABASE', 'mapa')} "
        f"user={os.getenv('PGUSER', 'sigis')} "
        f"password={os.getenv('PGPASSWORD', '')}"
    )


SQL_BALDOSA = """
WITH env AS (
  SELECT ST_MakeEnvelope(%s, %s, %s, %s, 4326) AS geom
),
core AS (
  SELECT ST_MakeEnvelope(%s, %s, %s, %s, 4326) AS geom
),
trozos AS (
  SELECT ST_CollectionExtract(ST_Intersection(v.geom, e.geom), 2) AS geom
  FROM red_vial_osm_rm_clasificada v
  JOIN env e ON v.geom && e.geom
  WHERE v.highway <> 'service'
    AND ST_Intersects(v.geom, e.geom)
),
red AS (
  SELECT ST_Node(ST_UnaryUnion(ST_Collect(geom))) AS geom
  FROM (
    SELECT geom FROM trozos WHERE NOT ST_IsEmpty(geom)
    UNION ALL
    SELECT ST_Boundary(geom) FROM env
  ) lineas
),
caras AS (
  SELECT (ST_Dump(ST_Polygonize(geom))).geom AS geom
  FROM red
)
INSERT INTO cuadras_rm (geom, area_m2)
SELECT c.geom, ST_Area(c.geom::geography)
FROM caras c
JOIN core ON TRUE
JOIN env ON TRUE
WHERE ST_Area(c.geom::geography) > %s
  AND ST_Contains(core.geom, ST_PointOnSurface(c.geom))
  AND NOT ST_Intersects(c.geom, ST_Boundary(env.geom))
"""


def main() -> None:
    with psycopg.connect(conninfo(), autocommit=True) as conn:
        conn.execute("SET statement_timeout = '50s'")
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT ST_XMin(ext), ST_YMin(ext), ST_XMax(ext), ST_YMax(ext)
                FROM (
                  SELECT ST_Extent(geom) AS ext
                  FROM red_vial_osm_rm_clasificada
                  WHERE highway <> 'service'
                ) caja
                """
            )
            oeste, sur, este, norte = cur.fetchone()
            cur.execute("DROP TABLE IF EXISTS cuadras_rm")
            cur.execute(
                """
                CREATE TABLE cuadras_rm (
                  id serial PRIMARY KEY,
                  geom geometry(Polygon, 4326),
                  area_m2 double precision
                )
                """
            )
        print(f"extensión {oeste:.3f},{sur:.3f} → {este:.3f},{norte:.3f}", flush=True)
        baldosas = 0
        with conn.cursor() as cur:
            y = sur
            while y < norte:
                x = oeste
                while x < este:
                    baldosas += 1
                    try:
                        cur.execute(
                            SQL_BALDOSA,
                            (
                                x - MARGEN,
                                y - MARGEN,
                                x + PASO + MARGEN,
                                y + PASO + MARGEN,
                                x,
                                y,
                                x + PASO,
                                y + PASO,
                                AREA_MIN,
                            ),
                        )
                        if baldosas % 20 == 0:
                            cur.execute("SELECT COUNT(*) FROM cuadras_rm")
                            print(f"baldosa {baldosas} · cuadras {cur.fetchone()[0]}", flush=True)
                    except psycopg.Error as exc:
                        print(f"baldosa {baldosas} omitida: {exc}".splitlines()[0], flush=True)
                    x += PASO
                y += PASO
            cur.execute("SELECT COUNT(*) FROM cuadras_rm")
            print(f"cuadras cerradas {cur.fetchone()[0]}", flush=True)
            print("rellenando zonas sin calles...", flush=True)
            conn.execute("SET statement_timeout = 0")
            cur.execute(
                """
                INSERT INTO cuadras_rm (geom, area_m2)
                SELECT pieza.geom, ST_Area(pieza.geom::geography)
                FROM (
                  SELECT (ST_Dump(ST_CollectionExtract(ST_MakeValid(ST_Difference(
                    ST_SetSRID(ST_Expand(ST_Extent(geom), 0.004), 4326),
                    ST_UnaryUnion(ST_Collect(geom))
                  )), 3))).geom AS geom
                  FROM cuadras_rm
                ) pieza
                WHERE ST_Area(pieza.geom::geography) > %s
                """,
                (AREA_MIN,),
            )
            cur.execute("CREATE INDEX cuadras_rm_geom_gix ON cuadras_rm USING GIST (geom)")
            cur.execute("ANALYZE cuadras_rm")
            cur.execute("SELECT COUNT(*), ROUND(SUM(area_m2) / 1e6) FROM cuadras_rm")
            cantidad, km2 = cur.fetchone()
            print(f"listo {cantidad} polígonos, {km2} km2", flush=True)


if __name__ == "__main__":
    main()
