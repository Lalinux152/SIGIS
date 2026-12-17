#!/usr/bin/env python3
"""Pronóstico del próximo mes con un modelo de Fase 3 e índice híbrido para la app.

1. Toma las filas del último mes con datos (021 las deja con meta NULL) y predice el
   mes siguiente con el model_full de la versión indicada (entrenado con todo el
   historial, incluido el año de evaluación).
2. Publica el pronóstico en indice_dinamico_pronostico_rm.
3. Ejecuta sql/024_indice_hibrido_rm.sql, que arma indice_hibrido_tramo_ventana_rm:
   el índice de Fase 1 para toda la red, reordenado por el pronóstico en los tramos
   que lo tienen. Es la tabla que sirve /indice.

Uso:
  python scripts/publicar_pronostico_fase3.py [--version v6_sev]
"""

from __future__ import annotations

import argparse
import sys
from datetime import datetime
from pathlib import Path

import joblib
import numpy as np
import pandas as pd
import psycopg

sys.path.insert(0, str(Path(__file__).resolve().parent))
import entrenar_indice_dinamico_ml as ml  # noqa: E402

TABLA = "indice_dinamico_pronostico_rm"
SQL_HIBRIDO = ml.ROOT / "sql" / "024_indice_hibrido_rm.sql"


def predecir_full(bundle: dict, df: pd.DataFrame) -> np.ndarray:
    cols = bundle["feature_cols_num"] + bundle["feature_cols_cat"]
    modelo = bundle["model_full"]
    if bundle["selected_mode"] != "por_clase":
        return np.maximum(modelo.predict(df[cols]), 0.0)
    pred = np.full(len(df), np.nan)
    for clase, m in modelo.items():
        mask = (df["clase_via_preliminar"] == clase).to_numpy()
        if mask.any():
            pred[mask] = np.maximum(m.predict(df.loc[mask, cols]), 0.0)
    if np.isnan(pred).any():
        faltan = sorted(df.loc[np.isnan(pred), "clase_via_preliminar"].astype(str).unique())
        raise RuntimeError(f"Sin modelo guardado para las clases {faltan}")
    return pred


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--version", default="v6_sev")
    args = ap.parse_args()

    cfg = ml.VERSIONES[args.version]
    if "extra_num" not in cfg:
        raise SystemExit("El pronóstico usa el calendario completo: elige v5, v6 o v6_sev.")
    ml.CATEGORICAS_NATIVAS = cfg.get("categoricas_nativas", False)
    bundle = joblib.load(ml.MODEL_DIR / f"indice_dinamico_{args.version}.joblib")

    with psycopg.connect(ml.conninfo()) as conn:
        df = ml.cargar_dataset(conn, cfg["dataset"], cfg.get("extra_num"), cfg.get("extra_cat"), pronostico=True)
        if df.empty:
            raise RuntimeError("No hay filas de pronóstico: ejecuta 021, 022 y 023.")
        df = ml.preprocesar_features(df)
        periodo_obj = pd.to_datetime(df["periodo_objetivo"]).dt.date
        print(f"[Pronostico] {args.version}: {len(df):,} series, mes pronosticado {periodo_obj.max()}", flush=True)

        out = df[["periodo", "periodo_objetivo", "tramo_id", "osm_way_id", "highway",
                  "clase_via_preliminar", "tipo_dia", "franja_horaria"]].copy()
        out["pred"] = predecir_full(bundle, df)
        # Mismo criterio que el score de entrenamiento: percentil dentro de la clase y ventana.
        def percentil(s: pd.Series) -> pd.Series:
            n = len(s)
            return (s.rank(method="average") - 1) / (n - 1) if n > 1 else s * 0.0

        out["indice_dinamico_0_1"] = out.groupby(
            ["periodo_objetivo", "clase_via_preliminar", "tipo_dia", "franja_horaria"], observed=True
        )["pred"].transform(percentil)
        objetivo = cfg.get("objetivo", "y_siniestros_next")
        generado = datetime.now()

        with conn.cursor() as cur:
            cur.execute("SET statement_timeout = 0")
            cur.execute(f"DROP TABLE IF EXISTS {TABLA} CASCADE")
            cur.execute(
                f"""
                CREATE TABLE {TABLA} (
                  periodo date NOT NULL,
                  periodo_objetivo date NOT NULL,
                  tramo_id bigint NOT NULL,
                  osm_way_id bigint,
                  highway text,
                  clase_via_preliminar text,
                  tipo_dia text NOT NULL,
                  franja_horaria text NOT NULL,
                  pred double precision NOT NULL,
                  indice_dinamico_0_1 double precision NOT NULL,
                  objetivo text NOT NULL,
                  version_modelo text NOT NULL,
                  generado_en timestamp NOT NULL,
                  PRIMARY KEY (tramo_id, tipo_dia, franja_horaria)
                )
                """
            )
            with cur.copy(
                f"""COPY {TABLA} (periodo, periodo_objetivo, tramo_id, osm_way_id, highway,
                    clase_via_preliminar, tipo_dia, franja_horaria, pred, indice_dinamico_0_1,
                    objetivo, version_modelo, generado_en) FROM STDIN"""
            ) as cp:
                for r in out.itertuples(index=False):
                    cp.write_row((
                        r.periodo, r.periodo_objetivo, int(r.tramo_id),
                        None if pd.isna(r.osm_way_id) else int(r.osm_way_id),
                        r.highway, r.clase_via_preliminar, r.tipo_dia, r.franja_horaria,
                        float(r.pred), float(r.indice_dinamico_0_1),
                        objetivo, args.version, generado,
                    ))
            cur.execute(f"ANALYZE {TABLA}")
            print(f"[Pronostico] {TABLA}: {len(out):,} filas", flush=True)

            cur.execute(SQL_HIBRIDO.read_text(encoding="utf-8"))
            cur.execute(
                """
                SELECT fuente, nivel_4, COUNT(*) FROM indice_hibrido_tramo_ventana_rm
                GROUP BY 1, 2 ORDER BY 1, 2
                """
            )
            for fila in cur.fetchall():
                print("  ", fila)
        conn.commit()
    print("[Pronostico] indice_hibrido_tramo_ventana_rm actualizado")


if __name__ == "__main__":
    main()
