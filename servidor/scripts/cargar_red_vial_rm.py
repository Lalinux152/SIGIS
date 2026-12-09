#!/usr/bin/env python3
"""Descarga red vial OSM de la Region Metropolitana y la carga a PostGIS.

No requiere osm2pgsql ni ogr2ogr. Usa Overpass API + psycopg.
"""

from __future__ import annotations

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import psycopg

RAIZ = Path(__file__).resolve().parents[1]
ENV = RAIZ / ".env"

# Dos endpoints para reintento/fallback.
OVERPASS_ENDPOINTS = [
    "https://overpass.osm.ch/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://overpass-api.de/api/interpreter",
]

# Filtro de vias para indice vial (ajustable).
HIGHWAY_REGEX = (
        "motorway|motorway_link|trunk|trunk_link|primary|primary_link|"
        "secondary|secondary_link|tertiary|tertiary_link|unclassified|"
        "residential|living_street|service"
)

OVERPASS_QUERIES = [
        # Preferente: buscar el area por codigo ISO regional.
        f"""
        [out:json][timeout:900];
        area["ISO3166-2"="CL-RM"]["boundary"="administrative"]->.rm;
        (
            way(area.rm)["highway"~"^{HIGHWAY_REGEX}$"];
        );
        out tags geom;
        """.strip(),
        # Alternativa: buscar por nombre de la region (con y sin tilde).
        f"""
        [out:json][timeout:900];
        relation["boundary"="administrative"]["admin_level"="4"]["name"~"Metropolitana de Santiago",i]->.r;
        map_to_area.r->.rm;
        (
            way(area.rm)["highway"~"^{HIGHWAY_REGEX}$"];
        );
        out tags geom;
        """.strip(),
        # Ultimo recurso: misma area por nombre pero sin filtrar highway, para diagnostico.
        """
        [out:json][timeout:900];
        relation["boundary"="administrative"]["admin_level"="4"]["name"~"Metropolitana de Santiago",i]->.r;
        map_to_area.r->.rm;
        (
            way(area.rm)["highway"];
        );
        out tags geom;
        """.strip(),
        # Fallback robusto: bbox aproximado de la RM (south,west,north,east).
        f"""
        [out:json][timeout:900];
        (
            way["highway"~"^{HIGHWAY_REGEX}$"](-34.95,-71.95,-32.85,-69.45);
        );
        out tags geom;
        """.strip(),
]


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


def descargar_overpass() -> dict:
    ultimo_error: Exception | None = None

    for i, query in enumerate(OVERPASS_QUERIES, start=1):
        payload = urllib.parse.urlencode({"data": query}).encode("utf-8")
        for endpoint in OVERPASS_ENDPOINTS:
            for intento in range(3):
                try:
                    req = urllib.request.Request(
                        endpoint,
                        data=payload,
                        headers={"Content-Type": "application/x-www-form-urlencoded"},
                        method="POST",
                    )
                    with urllib.request.urlopen(req, timeout=1000) as resp:
                        if resp.status != 200:
                            raise RuntimeError(f"HTTP {resp.status} en {endpoint}")
                        cuerpo = resp.read().decode("utf-8", errors="replace")
                    if cuerpo.lstrip().startswith("<"):
                        raise RuntimeError(f"Respuesta HTML/XML en {endpoint}: posible bloqueo temporal")
                    datos = json.loads(cuerpo)
                    if "error" in datos:
                        raise RuntimeError(f"Error Overpass en {endpoint}: {datos['error']}")
                    elementos = datos.get("elements", [])
                    print(
                        f"Overpass consulta {i} en {endpoint}: {len(elementos)} elementos",
                        flush=True,
                    )
                    if elementos:
                        return datos
                except (urllib.error.URLError, TimeoutError, RuntimeError, json.JSONDecodeError) as exc:
                    ultimo_error = exc
                    espera = 2.0 * (intento + 1)
                    print(f"Fallo Overpass en {endpoint} (intento {intento + 1}/3): {exc}")
                    time.sleep(espera)

    raise RuntimeError(f"No se pudo descargar desde Overpass: {ultimo_error}")


def wkt_linestring(coords: list[tuple[float, float]]) -> str:
    puntos = ", ".join(f"{lng} {lat}" for lng, lat in coords)
    return f"LINESTRING({puntos})"


def extraer_rows(datos: dict) -> list[tuple]:
    rows: list[tuple] = []
    elementos = datos.get("elements", [])

    for el in elementos:
        if el.get("type") != "way":
            continue
        geom = el.get("geometry")
        if not geom or len(geom) < 2:
            continue

        try:
            coords = [(float(p["lon"]), float(p["lat"])) for p in geom]
        except (KeyError, TypeError, ValueError):
            continue

        tags = el.get("tags", {})
        osm_way_id = int(el["id"])
        highway = tags.get("highway")
        if not highway:
            continue

        rows.append(
            (
                osm_way_id,
                highway,
                tags.get("name"),
                tags.get("maxspeed"),
                tags.get("lanes"),
                tags.get("lit"),
                tags.get("surface"),
                tags.get("oneway"),
                tags.get("bridge"),
                tags.get("tunnel"),
                wkt_linestring(coords),
            )
        )

    return rows


def crear_tabla(cur: psycopg.Cursor) -> None:
    cur.execute(
        """
        CREATE TABLE IF NOT EXISTS red_vial_osm_rm (
          osm_way_id bigint PRIMARY KEY,
          highway text NOT NULL,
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


def cargar_rows(cur: psycopg.Cursor, rows: list[tuple], batch_size: int = 1500) -> None:
    cur.execute("TRUNCATE red_vial_osm_rm")

    sql = """
        INSERT INTO red_vial_osm_rm (
            osm_way_id, highway, nombre, maxspeed, lanes, lit,
            surface, oneway, bridge, tunnel, geom
        ) VALUES (
            %s, %s, %s, %s, %s, %s,
            %s, %s, %s, %s, ST_SetSRID(ST_GeomFromText(%s), 4326)
        )
    """

    total = len(rows)
    for i in range(0, total, batch_size):
        bloque = rows[i : i + batch_size]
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

    print("Descargando red vial OSM (RM) desde Overpass...", flush=True)
    datos = descargar_overpass()

    rows = extraer_rows(datos)
    if not rows:
        raise RuntimeError("Overpass respondio sin vias utilizables. Revisar consulta/limites.")

    print(f"Vias descargadas: {len(rows)}", flush=True)

    with psycopg.connect(conninfo(env)) as conn:
        with conn.cursor() as cur:
            crear_tabla(cur)
            cargar_rows(cur, rows)
            postprocesar(cur)

        conn.commit()

    print("Carga completada en tabla red_vial_osm_rm", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"Error: {exc}", file=sys.stderr)
        sys.exit(1)
