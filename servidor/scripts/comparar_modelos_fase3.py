#!/usr/bin/env python3
"""Compara modelos de Fase 3 sobre el mismo conjunto de evaluación.

Usa el dataset de calendario completo (021, con las columnas de 022 y 023) y evalúa, sobre las mismas filas del
año de evaluación (el último año objetivo con datos):
  - el model_eval de cada versión indicada (entrenado sin ver el año de evaluación);
  - baselines sin aprendizaje: mes anterior, promedio 3 meses, promedio 12 meses
    e historial acumulado de la serie.

Las métricas de ranking son las mismas del entrenamiento (captura top-k por
periodo objetivo, tipo de día y franja). Los empates se rompen con un ruido
mínimo con semilla fija, para que los baselines con muchos ceros no dependan
del orden de las filas.

Uso:
  python scripts/comparar_modelos_fase3.py --versiones v3 v4
"""

from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime
from pathlib import Path

import joblib
import numpy as np
import pandas as pd
import psycopg

sys.path.insert(0, str(Path(__file__).resolve().parent))
import entrenar_indice_dinamico_ml as ml  # noqa: E402

# Vista de v6 (023): mismas filas que la tabla de v4 (021) y además las columnas que
# usan v5 y v6. Cada modelo toma solo sus variables.
TABLA = ml.VERSIONES["v6"]["dataset"]
EXTRA = ml.VERSIONES["v6"]["extra_num"]
EXTRA_CAT = ml.VERSIONES["v6"]["extra_cat"]


def predecir(bundle: dict, df: pd.DataFrame) -> np.ndarray:
    cols = bundle["feature_cols_num"] + bundle["feature_cols_cat"]
    modelo = bundle["model_eval"]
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


def resumen(df: pd.DataFrame, score: np.ndarray, rng: np.random.Generator) -> dict:
    s = score + rng.uniform(0, 1e-9, len(score))
    sev = df.rename(columns={"y_siniestros_next": "_n", "y_severidad_next": "y_siniestros_next"})
    sev_t10 = ml.capture_summary(ml.capture_table(sev, s, 0.10), threshold=0.11)
    t10 = ml.capture_table(df, s, 0.10)
    r10 = ml.capture_summary(t10, threshold=0.11)
    return {
        "capture_top05": ml.capture_mean(df, s, 0.05),
        "capture_top10": r10["mean"],
        "capture_top20": ml.capture_mean(df, s, 0.20),
        "capture_top10_min": r10["min"],
        "capture_top10_p25": r10["p25"],
        "capture_top10_pct_ge_0_11": r10["pct_ge_threshold"],
        "lift_top10": r10["mean"] / 0.10,
        "captura_severidad_top10": sev_t10["mean"],
    }


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--versiones", nargs="+", default=["v3", "v4"])
    args = ap.parse_args()

    with psycopg.connect(ml.conninfo()) as conn:
        anio_eval = conn.execute(
            f"SELECT EXTRACT(YEAR FROM MAX(periodo_objetivo))::int FROM {TABLA} "
            "WHERE y_siniestros_next IS NOT NULL"
        ).fetchone()[0]
        # Baselines de historial: ventanas sobre toda la serie, luego se filtra el año evaluado.
        sub = f"""(
            SELECT * FROM (
              SELECT t.*,
                AVG(siniestros_n::float8) OVER w12 AS base_roll12,
                SUM(siniestros_n) OVER wacc AS base_hist_total
              FROM {TABLA} t
              WINDOW
                w12 AS (PARTITION BY tramo_id, tipo_dia, franja_horaria ORDER BY periodo
                        ROWS BETWEEN 11 PRECEDING AND CURRENT ROW),
                wacc AS (PARTITION BY tramo_id, tipo_dia, franja_horaria ORDER BY periodo)
            ) x WHERE EXTRACT(YEAR FROM periodo_objetivo) = {anio_eval}
        ) q"""
        df = ml.cargar_dataset(conn, sub, EXTRA, EXTRA_CAT)
        extra = pd.DataFrame(
            conn.execute(
                f"""SELECT tramo_id, tipo_dia, franja_horaria, periodo, base_roll12, base_hist_total
                    FROM {sub}"""
            ).fetchall(),
            columns=["tramo_id", "tipo_dia", "franja_horaria", "periodo", "base_roll12", "base_hist_total"],
        )
        # Cobertura: siniestros del año evaluado asignados (<=30 m) vs los que caen en el dataset.
        total_anio = conn.execute(
            """SELECT COUNT(*) FROM siniestro_tramo_rm_asignacion_ml
               WHERE distancia_m <= 30 AND EXTRACT(YEAR FROM fecha) = %s""",
            (anio_eval,),
        ).fetchone()[0]

    df = ml.preprocesar_features(df)
    extra["periodo"] = pd.to_datetime(extra["periodo"])
    for c in ("tipo_dia", "franja_horaria"):
        extra[c] = extra[c].astype(df[c].dtype)
    df = df.merge(extra, on=["tramo_id", "tipo_dia", "franja_horaria", "periodo"], how="left", validate="1:1")
    # Orden fijo: el desempate con ruido depende de la posición de cada fila, y el orden
    # en que PostgreSQL devuelve la tabla cambia al regenerarla.
    df = df.sort_values(["periodo_objetivo", "tramo_id", "tipo_dia", "franja_horaria"]).reset_index(drop=True)

    # Enero del año evaluado se predice desde diciembre anterior: la meta cae en el año evaluado.
    en_dataset = int(df["y_siniestros_next"].sum())
    print(f"[Comparar] año evaluado {anio_eval}: {len(df):,} filas, {en_dataset:,} siniestros en el dataset "
          f"de {total_anio:,} asignados ({en_dataset / total_anio:.1%})", flush=True)

    resultados: dict[str, dict] = {}
    for v in args.versiones:
        bundle = joblib.load(ml.MODEL_DIR / f"indice_dinamico_{v}.joblib")
        resultados[f"modelo_{v}"] = resumen(df, predecir(bundle, df), np.random.default_rng(42))
    baselines = {
        "baseline_lag1": df["lag1_siniestros"].to_numpy(float),
        "baseline_mes_actual": df["siniestros_n"].to_numpy(float),
        "baseline_roll3": df["roll3_siniestros"].to_numpy(float),
        "baseline_roll12": df["base_roll12"].to_numpy(float),
        "baseline_hist_total": df["base_hist_total"].to_numpy(float),
    }
    for nombre, score in baselines.items():
        resultados[nombre] = resumen(df, score, np.random.default_rng(42))

    tabla = pd.DataFrame(resultados).T
    with pd.option_context("display.float_format", "{:.4f}".format, "display.width", 160):
        print(tabla)

    salida = {
        "anio_eval": anio_eval,
        "dataset": TABLA,
        "n_filas_eval": len(df),
        "siniestros_eval_en_dataset": en_dataset,
        "siniestros_eval_asignados_total": total_anio,
        "cobertura_dataset": en_dataset / total_anio if total_anio else None,
        "resultados": resultados,
        "generado_en": datetime.now().isoformat(timespec="seconds"),
    }
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    path = ml.REPORT_DIR / f"fase3_comparacion_{'_'.join(args.versiones)}_{stamp}.json"
    path.write_text(json.dumps(salida, indent=2, default=str), encoding="utf-8")
    print(f"[Comparar] Resultados: {path}")


if __name__ == "__main__":
    main()
