#!/usr/bin/env python3
"""Carga el polígono de la RM y el límite de velocidad de cada calle.

OpenStreetMap trae maxspeed solo en una parte de la red. Donde falta, el
SQL aplica el límite legal de CONASET. El resultado queda en
limite_velocidad_calle_rm, recortado a la Región Metropolitana.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import psycopg

RAIZ = Path(__file__).resolve().parents[1]
ENV = RAIZ / ".env"
GEOJSON = RAIZ / "recursos" / "rm_comunas.geojson"
SQL = RAIZ / "sql" / "020_limites_velocidad_rm.sql"


def leer_env(ruta: Path) -> dict[str, str]:
    valores: dict[str, str] = {}
    if not ruta.exists():
        return valores
    for linea in ruta.read_text(encoding="utf-8").splitlines():
        linea = linea.strip()
        if not linea or linea.startswith("#") or "=" not in linea:
            continue
        clave, valor = linea.split("=", 1)
        valores[clave.strip()] = valor.strip().strip('"').strip("'")
    return valores


def main() -> int:
    if not GEOJSON.exists():
        print(f"Falta el polígono de la RM: {GEOJSON}", file=sys.stderr)
        return 1
    env = leer_env(ENV)
    host = env.get("PGHOST", "localhost")
    port = env.get("PGPORT", "5432")
    dbname = env.get("PGDATABASE", "mapa")
    user = env.get("PGUSER", "sigis")
    password = env.get("PGPASSWORD", "")
    conninfo = (
        f"host={host} port={port} dbname={dbname} user={user} "
        f"password={password} connect_timeout=8"
    )
    data = json.loads(GEOJSON.read_text(encoding="utf-8"))
    features = data.get("features") or []
    if len(features) < 50:
        print("El GeoJSON de comunas de la RM está incompleto.", file=sys.stderr)
        return 1

    print(f"Cargando {len(features)} comunas de la Región Metropolitana...", flush=True)
    with psycopg.connect(conninfo) as conn:
        with conn.cursor() as cur:
            cur.execute("SET statement_timeout = 0")
            cur.execute("DROP TABLE IF EXISTS limite_region_metropolitana")
            cur.execute(
                """
                CREATE TABLE limite_region_metropolitana (
                  id smallint PRIMARY KEY,
                  nombre text NOT NULL,
                  fuente text NOT NULL,
                  geom geometry(MultiPolygon, 4326) NOT NULL
                )
                """
            )
            cur.execute("CREATE TEMP TABLE rm_comuna (geom geometry(Geometry, 4326))")
            cargadas = 0
            for feature in features:
                geometria = feature.get("geometry")
                if not geometria:
                    continue
                cur.execute(
                    """
                    INSERT INTO rm_comuna (geom)
                    SELECT ST_MakeValid(ST_SetSRID(ST_GeomFromGeoJSON(%s), 4326))
                    """,
                    (json.dumps(geometria),),
                )
                cargadas += 1
            cur.execute(
                """
                INSERT INTO limite_region_metropolitana (id, nombre, fuente, geom)
                SELECT
                  1,
                  'Región Metropolitana de Santiago',
                  'comunas BCN, región 13',
                  ST_Multi(
                    ST_CollectionExtract(
                      ST_MakeValid(ST_UnaryUnion(ST_Collect(geom))),
                      3
                    )
                  )
                FROM rm_comuna
                """
            )
            cur.execute(
                """
                SELECT ROUND((ST_Area(geom::geography) / 1000000.0)::numeric, 0)::int
                FROM limite_region_metropolitana
                """
            )
            km2 = cur.fetchone()[0]
            if km2 is None or not 12000 <= int(km2) <= 18000:
                raise RuntimeError(f"El polígono no cierra la RM (área {km2} km²).")
            cur.execute(
                "CREATE INDEX limite_region_metropolitana_geom_gix "
                "ON limite_region_metropolitana USING GIST (geom)"
            )
            cur.execute("ANALYZE limite_region_metropolitana")
    print(f"Polígono listo: {cargadas} comunas, {km2} km².", flush=True)
    print("Asignando el límite de cada calle. Puede tardar unos minutos...", flush=True)

    entorno = os.environ.copy()
    entorno["PGPASSWORD"] = password
    subprocess.run(
        [
            "psql",
            "-h",
            host,
            "-p",
            port,
            "-U",
            user,
            "-d",
            dbname,
            "-v",
            "ON_ERROR_STOP=1",
            "-f",
            str(SQL),
        ],
        check=True,
        env=entorno,
    )
    print("Límites de velocidad de la RM cargados.", flush=True)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as exc:
        print(f"psql terminó con código {exc.returncode}.", file=sys.stderr)
        raise SystemExit(exc.returncode) from exc
