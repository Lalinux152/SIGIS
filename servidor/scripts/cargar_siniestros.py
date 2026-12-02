#!/usr/bin/env python3
"""Descarga Base SINIESTROS 2020-2025 y la carga en la tabla siniestros."""

import csv
import json
import os
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[1]
SQL = RAIZ / "sql" / "002_siniestros.sql"
ENV = RAIZ / ".env"
COPIA_CSV = RAIZ / "datos" / "siniestros_2020_2025.csv"
SERVICIO = (
    "https://services3.arcgis.com/vaJl1B5HEzZj7154/arcgis/rest/services/"
    "Base_SINIESTROS_2020_2025/FeatureServer/0/query"
)
PAGINA = 2000
TOTAL = 436521
WORKERS = 8

COLUMNAS = [
    "fid",
    "id_siniestro",
    "anio",
    "fecha",
    "dia_semana",
    "mes",
    "hora",
    "hora_aprox",
    "region",
    "provincia",
    "comuna",
    "tipo_siniestro",
    "tipo_conaset",
    "zona",
    "causa",
    "causa_nueva",
    "ubicacion",
    "calle_uno",
    "calle_dos",
    "numero",
    "ruta",
    "km",
    "direccion",
    "fallecidos",
    "total_lesionados",
    "graves",
    "menos_graves",
    "leves",
    "siniestro",
    "latitud",
    "longitud",
    "zona_urbana",
    "atropello",
    "bicicleta",
    "motocicleta",
    "am",
]


def leer_env(ruta: Path) -> dict[str, str]:
    valores: dict[str, str] = {}
    for linea in ruta.read_text().splitlines():
        linea = linea.strip()
        if not linea or linea.startswith("#") or "=" not in linea:
            continue
        clave, valor = linea.split("=", 1)
        valores[clave.strip()] = valor.strip().strip('"').strip("'")
    return valores


def texto(valor: object) -> str | None:
    if valor is None:
        return None
    limpio = str(valor).strip()
    return limpio or None


def entero(valor: object) -> int | None:
    if valor is None or valor == "":
        return None
    return int(valor)


def numero(valor: object) -> float | None:
    if valor is None or valor == "":
        return None
    return float(valor)


def fecha_de_ms(valor: object) -> str:
    instante = datetime.fromtimestamp(int(valor) / 1000, tz=timezone.utc)
    return instante.date().isoformat()


def fila(atributos: dict) -> list[object]:
    return [
        entero(atributos["FID"]),
        entero(atributos.get("ID")),
        entero(atributos["AÑO"]),
        fecha_de_ms(atributos["FECHA"]),
        texto(atributos.get("Dia_semana")),
        texto(atributos.get("Mes")),
        texto(atributos.get("Hora")),
        entero(atributos.get("Hora_aprox")),
        texto(atributos.get("REGION")),
        texto(atributos.get("PROVINCIA")),
        texto(atributos.get("COMUNA")),
        texto(atributos.get("TIPO_SINIE")),
        texto(atributos.get("TIPO__CONA")),
        texto(atributos.get("ZONA")),
        texto(atributos.get("CAUSA_SINI")),
        texto(atributos.get("CAUSA_NUEV")),
        texto(atributos.get("UBICACION")),
        texto(atributos.get("Calle_Uno")),
        texto(atributos.get("Calle_Dos")),
        numero(atributos.get("Número")),
        texto(atributos.get("Ruta")),
        numero(atributos.get("Ubicación")),
        texto(atributos.get("Dirección")),
        entero(atributos.get("FALLECIDOS")),
        entero(atributos.get("TOTAL_LESI")),
        entero(atributos.get("GRAVES")),
        entero(atributos.get("MENOS_GRAV")),
        entero(atributos.get("LEVES")),
        texto(atributos.get("Siniestro")),
        numero(atributos["Latitud"]),
        numero(atributos["longitud"]),
        texto(atributos.get("Zonas_urb_")),
        entero(atributos.get("Atropello")),
        entero(atributos.get("Bicicleta")),
        entero(atributos.get("Motociclet")),
        texto(atributos.get("AM")),
    ]


def descargar(inicio: int) -> list[dict]:
    consulta = f"FID>={inicio} AND FID<{inicio + PAGINA}"
    parametros = urllib.parse.urlencode(
        {
            "where": consulta,
            "outFields": "*",
            "returnGeometry": "false",
            "orderByFields": "FID",
            "f": "json",
        }
    )
    url = f"{SERVICIO}?{parametros}"
    ultimo_error: Exception | None = None
    for intento in range(4):
        try:
            with urllib.request.urlopen(url, timeout=120) as respuesta:
                datos = json.load(respuesta)
            if "error" in datos:
                raise RuntimeError(datos["error"])
            return datos["features"]
        except Exception as exc:
            ultimo_error = exc
            time.sleep(1.5 * (intento + 1))
    raise RuntimeError(f"No se pudo leer FID {inicio}: {ultimo_error}")


def psql(env: dict[str, str], sql: str, stdin: str | None = None) -> str:
    proceso = subprocess.run(
        [
            "psql",
            "-h",
            env.get("PGHOST", "localhost"),
            "-p",
            env.get("PGPORT", "5432"),
            "-U",
            env.get("PGUSER", "postgres"),
            "-d",
            env.get("PGDATABASE", "mapa"),
            "-v",
            "ON_ERROR_STOP=1",
            "-c",
            sql,
        ],
        input=stdin,
        text=True,
        capture_output=True,
        env={**os.environ, "PGPASSWORD": env.get("PGPASSWORD", "")},
        check=False,
    )
    if proceso.returncode != 0:
        detalle = (proceso.stderr or proceso.stdout).strip()
        raise RuntimeError(detalle)
    return proceso.stdout


def main() -> None:
    env = leer_env(ENV)
    print("Creando tabla siniestros...", flush=True)
    subprocess.run(
        [
            "psql",
            "-h",
            env.get("PGHOST", "localhost"),
            "-p",
            env.get("PGPORT", "5432"),
            "-U",
            env.get("PGUSER", "postgres"),
            "-d",
            env.get("PGDATABASE", "mapa"),
            "-v",
            "ON_ERROR_STOP=1",
            "-f",
            str(SQL),
        ],
        check=True,
        env={**os.environ, "PGPASSWORD": env.get("PGPASSWORD", "")},
    )

    psql(
        env,
        """
        DROP INDEX IF EXISTS siniestros_geom_gix;
        DROP INDEX IF EXISTS siniestros_anio_idx;
        DROP INDEX IF EXISTS siniestros_comuna_idx;
        DROP INDEX IF EXISTS siniestros_region_idx;
        ALTER TABLE siniestros ALTER COLUMN geom DROP NOT NULL;
        TRUNCATE siniestros;
        """,
    )

    inicios = list(range(1, TOTAL + 1, PAGINA))
    csv_path = Path("/tmp/siniestros_2020_2025.csv")
    print(f"Descargando {TOTAL} registros en {len(inicios)} páginas...", flush=True)
    with csv_path.open("w", newline="", encoding="utf-8") as archivo:
        escritor = csv.writer(archivo)
        listos = 0
        with ThreadPoolExecutor(max_workers=WORKERS) as pool:
            futuros = {pool.submit(descargar, inicio): inicio for inicio in inicios}
            for futuro in as_completed(futuros):
                features = futuro.result()
                for feature in features:
                    escritor.writerow(
                        [r"\N" if valor is None else valor for valor in fila(feature["attributes"])]
                    )
                listos += len(features)
                print(f"  {listos}/{TOTAL}", flush=True)

    print("Copiando a PostgreSQL...", flush=True)
    columnas = ", ".join(COLUMNAS)
    with csv_path.open(encoding="utf-8") as archivo:
        psql(
            env,
            f"COPY siniestros ({columnas}) FROM STDIN WITH (FORMAT csv, NULL '\\N')",
            stdin=archivo.read(),
        )
    psql(
        env,
        """
        UPDATE siniestros
        SET geom = ST_SetSRID(ST_MakePoint(longitud, latitud), 4326);
        ALTER TABLE siniestros ALTER COLUMN geom SET NOT NULL;
        CREATE INDEX siniestros_geom_gix ON siniestros USING GIST (geom);
        CREATE INDEX siniestros_anio_idx ON siniestros (anio);
        CREATE INDEX siniestros_comuna_idx ON siniestros (comuna);
        CREATE INDEX siniestros_region_idx ON siniestros (region);
        ANALYZE siniestros;
        """,
    )
    resumen = psql(
        env,
        """
        SELECT count(*) AS filas,
               min(anio) AS desde,
               max(anio) AS hasta,
               count(*) FILTER (WHERE geom IS NULL) AS sin_geom
        FROM siniestros;
        """,
    )
    print(resumen.strip())
    csv_path.unlink(missing_ok=True)
    exportar_copia(env)


def exportar_copia(env: dict[str, str]) -> None:
    COPIA_CSV.parent.mkdir(parents=True, exist_ok=True)
    print(f"Guardando copia en {COPIA_CSV}...", flush=True)
    consulta = """
        COPY (
          SELECT fid, id_siniestro, anio, fecha, dia_semana, mes, hora, hora_aprox,
                 region, provincia, comuna, tipo_siniestro, tipo_conaset, zona,
                 causa, causa_nueva, ubicacion, calle_uno, calle_dos, numero, ruta,
                 km, direccion, fallecidos, total_lesionados, graves, menos_graves,
                 leves, siniestro, latitud, longitud, zona_urbana, atropello,
                 bicicleta, motocicleta, am, ST_AsText(geom) AS geom
          FROM siniestros
          ORDER BY fid
        ) TO STDOUT WITH (FORMAT csv, HEADER true, NULL '')
    """
    with COPIA_CSV.open("w", encoding="utf-8") as salida:
        proceso = subprocess.run(
            [
                "psql",
                "-h",
                env.get("PGHOST", "localhost"),
                "-p",
                env.get("PGPORT", "5432"),
                "-U",
                env.get("PGUSER", "postgres"),
                "-d",
                env.get("PGDATABASE", "mapa"),
                "-v",
                "ON_ERROR_STOP=1",
                "-c",
                consulta,
            ],
            stdout=salida,
            stderr=subprocess.PIPE,
            text=True,
            env={**os.environ, "PGPASSWORD": env.get("PGPASSWORD", "")},
            check=False,
        )
    if proceso.returncode != 0:
        COPIA_CSV.unlink(missing_ok=True)
        raise RuntimeError((proceso.stderr or "").strip())


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"Error: {exc}", file=sys.stderr)
        sys.exit(1)
