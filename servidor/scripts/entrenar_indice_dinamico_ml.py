#!/usr/bin/env python3
"""Entrena el indice dinamico de Fase 3 y publica scoring en PostgreSQL."""

from __future__ import annotations

import json
import os
from datetime import datetime
from pathlib import Path

import joblib
import numpy as np
import pandas as pd
import psycopg
from psycopg.rows import dict_row
from sklearn.compose import ColumnTransformer
from sklearn.ensemble import HistGradientBoostingRegressor
from sklearn.metrics import mean_absolute_error, root_mean_squared_error
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder

ROOT = Path(__file__).resolve().parents[1]
ENV_PATH = ROOT / ".env"
MODEL_DIR = ROOT / "modelos"
REPORT_DIR = ROOT / "reports"
MODEL_PATH = MODEL_DIR / "indice_dinamico_v2.joblib"


def leer_env(path: Path) -> dict[str, str]:
    env: dict[str, str] = {}
    if not path.exists():
        return env
    for line in path.read_text(encoding="utf-8").splitlines():
        row = line.strip()
        if not row or row.startswith("#") or "=" not in row:
            continue
        key, value = row.split("=", 1)
        env[key.strip()] = value.strip().strip('"').strip("'")
    return env


def conninfo() -> str:
    env = {**leer_env(ENV_PATH), **os.environ}
    url = env.get("DATABASE_URL")
    if url:
        return url
    return (
        f"host={env.get('PGHOST', 'localhost')} "
        f"port={env.get('PGPORT', '5432')} "
        f"dbname={env.get('PGDATABASE', 'mapa')} "
        f"user={env.get('PGUSER', 'sigis')} "
        f"password={env.get('PGPASSWORD', 'sigis')} "
        "connect_timeout=6"
    )


def cargar_dataset(conn: psycopg.Connection) -> pd.DataFrame:
    query = """
        SELECT
          periodo,
          periodo_objetivo,
          anio,
          mes,
          tramo_id,
          osm_way_id,
          highway,
          clase_via_preliminar,
          tipo_dia,
          franja_horaria,
          length_m,
          siniestros_n,
          severidad_total,
          vulnerables_total,
          lesionados_total,
          proporcion_vulnerables,
          h_severidad_km,
          f_frecuencia_km,
          lag1_siniestros,
          lag3_siniestros,
          lag1_severidad,
          roll3_siniestros,
          roll3_severidad,
          COALESCE(periodo_pandemia, 0) AS periodo_pandemia,
          COALESCE(gap_meses, 1) AS gap_meses,
          e_norm,
          y_siniestros_next,
          y_severidad_next
        FROM fase3_tramo_mes_dataset_rm
    """
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute("SET statement_timeout = '120s'")
        cur.execute(query)
        rows = cur.fetchall()
    if not rows:
        raise RuntimeError(
            "fase3_tramo_mes_dataset_rm no tiene filas. Ejecuta primero sql/018_fase3_dataset_ml_rm.sql"
        )
    return pd.DataFrame(rows)


def calcular_nivel(score: float) -> str:
    if score >= 0.9:
        return "muy_alto"
    if score >= 0.75:
        return "alto"
    if score >= 0.5:
        return "moderado"
    return "bajo"


def preprocesar_features(df: pd.DataFrame) -> pd.DataFrame:
    out = df.copy()
    out["mes_sin"] = np.sin(2.0 * np.pi * out["mes"] / 12.0)
    out["mes_cos"] = np.cos(2.0 * np.pi * out["mes"] / 12.0)
    out["trend_siniestros"] = out["roll3_siniestros"] - out["lag3_siniestros"]
    out["trend_severidad"] = out["roll3_severidad"] - out["lag1_severidad"]
    return out


def build_preprocessor(feature_cols_num: list[str], feature_cols_cat: list[str]) -> ColumnTransformer:
    return ColumnTransformer(
        transformers=[
            ("num", "passthrough", feature_cols_num),
            (
                "cat",
                OneHotEncoder(handle_unknown="ignore", sparse_output=False),
                feature_cols_cat,
            ),
        ]
    )


def capture_top10(df: pd.DataFrame, preds: np.ndarray) -> float:
    tmp = df[["periodo_objetivo", "tipo_dia", "franja_horaria", "y_siniestros_next"]].copy()
    tmp["pred"] = preds

    caps: list[float] = []
    for _, g in tmp.groupby(["periodo_objetivo", "tipo_dia", "franja_horaria"], dropna=False):
        if g.empty:
            continue
        y_total = float(g["y_siniestros_next"].sum())
        if y_total <= 0:
            continue
        k = max(1, int(np.ceil(len(g) * 0.10)))
        top = g.nlargest(k, "pred")
        caps.append(float(top["y_siniestros_next"].sum()) / y_total)

    if not caps:
        return 0.0
    return float(np.mean(caps))


def entrenar_poisson(
    train_df: pd.DataFrame,
    pred_df: pd.DataFrame,
    feature_cols_num: list[str],
    feature_cols_cat: list[str],
    params: dict,
) -> tuple[Pipeline, np.ndarray]:
    x_cols = feature_cols_num + feature_cols_cat
    x_train = train_df[x_cols]
    y_train = train_df["y_siniestros_next"].astype(float)
    x_pred = pred_df[x_cols]

    pre = build_preprocessor(feature_cols_num, feature_cols_cat)
    model = HistGradientBoostingRegressor(random_state=42, **params)
    pipe = Pipeline([("pre", pre), ("model", model)])

    # Compensa el fuerte desbalance de ceros y baja el peso de anios pandemia.
    w = np.where(y_train > 0, 2.0, 1.0)
    if "periodo_pandemia" in train_df.columns:
        w = w * np.where(train_df["periodo_pandemia"].astype(int).to_numpy() == 1, 0.75, 1.0)
    pipe.fit(x_train, y_train, model__sample_weight=w)
    pred = np.maximum(pipe.predict(x_pred), 0.0)
    return pipe, pred


def seleccionar_parametros(
    train_tune: pd.DataFrame,
    val_tune: pd.DataFrame,
    feature_cols_num: list[str],
    feature_cols_cat: list[str],
    val_year: int,
) -> tuple[dict, dict[str, float]]:
    grid = [
        {"loss": "poisson", "max_depth": 6, "learning_rate": 0.05, "max_iter": 220, "min_samples_leaf": 40},
        {"loss": "poisson", "max_depth": 8, "learning_rate": 0.05, "max_iter": 280, "min_samples_leaf": 40},
        {"loss": "poisson", "max_depth": 10, "learning_rate": 0.03, "max_iter": 420, "min_samples_leaf": 25},
        {"loss": "poisson", "max_depth": 8, "learning_rate": 0.03, "max_iter": 500, "min_samples_leaf": 15},
    ]

    best: tuple[dict, float, float] | None = None

    for params in grid:
        _, pred = entrenar_poisson(
            train_tune,
            val_tune,
            feature_cols_num,
            feature_cols_cat,
            params,
        )
        y_val = val_tune["y_siniestros_next"].astype(float).to_numpy()
        mae = float(mean_absolute_error(y_val, pred))
        cap10 = capture_top10(val_tune, pred)

        if best is None:
            best = (params, cap10, mae)
            continue

        _, best_cap10, best_mae = best
        if cap10 > best_cap10 + 1e-9 or (abs(cap10 - best_cap10) <= 1e-9 and mae < best_mae):
            best = (params, cap10, mae)

    if best is None:
        raise RuntimeError("No se pudo seleccionar parametros para Fase 3 v2.")

    params, cap10, mae = best
    info = {
        "val_year": float(val_year),
        "val_capture_top10": float(cap10),
        "val_mae": float(mae),
    }
    return params, info


def entrenar_y_predecir(df: pd.DataFrame) -> tuple[dict, dict[str, float], pd.DataFrame]:
    df = preprocesar_features(df)
    df["anio_objetivo"] = pd.to_datetime(df["periodo_objetivo"]).dt.year
    eval_year = int(df["anio_objetivo"].max())

    feature_cols_num = [
        "length_m",
        "siniestros_n",
        "severidad_total",
        "vulnerables_total",
        "lesionados_total",
        "proporcion_vulnerables",
        "h_severidad_km",
        "f_frecuencia_km",
        "lag1_siniestros",
        "lag3_siniestros",
        "lag1_severidad",
        "roll3_siniestros",
        "roll3_severidad",
        "periodo_pandemia",
        "gap_meses",
        "e_norm",
        "mes",
        "mes_sin",
        "mes_cos",
        "trend_siniestros",
        "trend_severidad",
    ]
    feature_cols_cat = ["clase_via_preliminar", "tipo_dia", "franja_horaria", "highway"]

    train = df[df["anio_objetivo"] < eval_year].copy()
    test = df[df["anio_objetivo"] == eval_year].copy()

    if train.empty:
        raise RuntimeError("No hay filas de entrenamiento para Fase 3.")
    if test.empty:
        raise RuntimeError(f"No hay filas de validacion para anio objetivo {eval_year}.")

    val_year = eval_year - 1
    train_tune = train[train["anio_objetivo"] < val_year].copy()
    val_tune = train[train["anio_objetivo"] == val_year].copy()

    if train_tune.empty or val_tune.empty:
        train_tune = train.sample(frac=0.8, random_state=42)
        val_tune = train.drop(train_tune.index)

    params, tune_info = seleccionar_parametros(
        train_tune,
        val_tune,
        feature_cols_num,
        feature_cols_cat,
        val_year,
    )

    model_eval, pred_test = entrenar_poisson(
        train,
        test,
        feature_cols_num,
        feature_cols_cat,
        params,
    )

    y_test = test["y_siniestros_next"].astype(float).to_numpy()
    mae_model = float(mean_absolute_error(y_test, pred_test))
    rmse_model = float(root_mean_squared_error(y_test, pred_test))
    cap10_model = capture_top10(test, pred_test)

    baseline = test["lag1_siniestros"].astype(float).to_numpy()
    mae_baseline = float(mean_absolute_error(y_test, baseline))
    rmse_baseline = float(root_mean_squared_error(y_test, baseline))

    model_full, pred_full = entrenar_poisson(
        df,
        df,
        feature_cols_num,
        feature_cols_cat,
        params,
    )

    out = df[
        [
            "periodo",
            "periodo_objetivo",
            "tramo_id",
            "osm_way_id",
            "highway",
            "clase_via_preliminar",
            "tipo_dia",
            "franja_horaria",
            "y_siniestros_next",
            "y_severidad_next",
        ]
    ].copy()
    out["pred_siniestros_next"] = pred_full

    def to_percent_rank(series: pd.Series) -> pd.Series:
        n = len(series)
        if n <= 1:
            return pd.Series(np.zeros(n), index=series.index)
        rank = series.rank(method="average")
        return (rank - 1) / (n - 1)

    out["indice_dinamico_0_1"] = out.groupby(
        ["periodo_objetivo", "clase_via_preliminar", "tipo_dia", "franja_horaria"]
    )["pred_siniestros_next"].transform(to_percent_rank)

    out["indice_dinamico_0_100"] = (100.0 * out["indice_dinamico_0_1"]).round(2)
    out["nivel_4"] = out["indice_dinamico_0_1"].map(calcular_nivel)
    out["nivel_3"] = out["indice_dinamico_0_1"].map(
        lambda x: "alto" if x >= 0.75 else ("medio" if x >= 0.5 else "bajo")
    )

    metrics = {
        "eval_year": float(eval_year),
        "mae_eval": mae_model,
        "rmse_eval": rmse_model,
        "capture_top10_eval": cap10_model,
        "mae_baseline_lag1_eval": mae_baseline,
        "rmse_baseline_lag1_eval": rmse_baseline,
        "lift_capture_top10_vs_random": cap10_model / 0.10 if cap10_model > 0 else 0.0,
        "mejora_mae_vs_baseline_pct": ((mae_baseline - mae_model) / mae_baseline * 100.0)
        if mae_baseline > 0
        else 0.0,
        "mejora_rmse_vs_baseline_pct": ((rmse_baseline - rmse_model) / rmse_baseline * 100.0)
        if rmse_baseline > 0
        else 0.0,
        "n_train": float(len(train)),
        "n_test_eval": float(len(test)),
        "n_total": float(len(df)),
        **tune_info,
    }

    model_bundle = {
        "version": "fase3_ml_rm_v2",
        "feature_cols_num": feature_cols_num,
        "feature_cols_cat": feature_cols_cat,
        "params": params,
        "model_full": model_full,
        "model_eval": model_eval,
    }

    return model_bundle, metrics, out


def publicar_score(conn: psycopg.Connection, out: pd.DataFrame) -> None:
    with conn.cursor() as cur:
        cur.execute("SET statement_timeout = '120s'")
        cur.execute("DROP TABLE IF EXISTS indice_dinamico_tramo_mes_rm")
        cur.execute(
            """
            CREATE TABLE indice_dinamico_tramo_mes_rm (
              periodo date NOT NULL,
              periodo_objetivo date NOT NULL,
              tramo_id bigint NOT NULL,
              osm_way_id bigint,
              highway text,
              clase_via_preliminar text,
              tipo_dia text,
              franja_horaria text,
              y_siniestros_next int,
              y_severidad_next int,
              pred_siniestros_next double precision NOT NULL,
              indice_dinamico_0_1 double precision NOT NULL,
              indice_dinamico_0_100 numeric(7,2) NOT NULL,
              nivel_4 text NOT NULL,
              nivel_3 text NOT NULL,
              version_modelo text NOT NULL,
              generado_en timestamptz NOT NULL DEFAULT now(),
              PRIMARY KEY (periodo_objetivo, tramo_id, tipo_dia, franja_horaria)
            )
            """
        )

        with cur.copy(
            """
            COPY indice_dinamico_tramo_mes_rm (
              periodo,
              periodo_objetivo,
              tramo_id,
              osm_way_id,
              highway,
              clase_via_preliminar,
              tipo_dia,
              franja_horaria,
              y_siniestros_next,
              y_severidad_next,
              pred_siniestros_next,
              indice_dinamico_0_1,
              indice_dinamico_0_100,
              nivel_4,
              nivel_3,
              version_modelo
            ) FROM STDIN
            """
        ) as copy:
            for row in out.itertuples(index=False):
                copy.write_row(
                    (
                        row.periodo,
                        row.periodo_objetivo,
                        int(row.tramo_id),
                        int(row.osm_way_id) if pd.notna(row.osm_way_id) else None,
                        row.highway,
                        row.clase_via_preliminar,
                        row.tipo_dia,
                        row.franja_horaria,
                        int(row.y_siniestros_next),
                        int(row.y_severidad_next),
                        float(row.pred_siniestros_next),
                        float(row.indice_dinamico_0_1),
                        float(row.indice_dinamico_0_100),
                        row.nivel_4,
                        row.nivel_3,
                        "fase3_ml_rm_v2",
                    )
                )

        cur.execute(
            "CREATE INDEX idx_indice_din_periodo ON indice_dinamico_tramo_mes_rm (periodo_objetivo)"
        )
        cur.execute(
            "CREATE INDEX idx_indice_din_nivel ON indice_dinamico_tramo_mes_rm (nivel_4)"
        )
        cur.execute(
            "CREATE INDEX idx_indice_din_tramo ON indice_dinamico_tramo_mes_rm (tramo_id)"
        )
        cur.execute("ANALYZE indice_dinamico_tramo_mes_rm")
    conn.commit()


def main() -> None:
    MODEL_DIR.mkdir(parents=True, exist_ok=True)
    REPORT_DIR.mkdir(parents=True, exist_ok=True)

    with psycopg.connect(conninfo()) as conn:
        df = cargar_dataset(conn)
        model_bundle, metrics, out = entrenar_y_predecir(df)
        publicar_score(conn, out)

    joblib.dump(model_bundle, MODEL_PATH)

    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    metrics_path = REPORT_DIR / f"fase3_ml_metricas_{stamp}.json"
    metrics.update(
        {
            "modelo": "HistGradientBoostingRegressor(poisson)+temporal_tuning",
            "dataset_version": "rm_2020_plus_ml_v2",
            "modelo_path": str(MODEL_PATH.relative_to(ROOT)),
            "tabla_score": "indice_dinamico_tramo_mes_rm",
            "generado_en": datetime.now().isoformat(timespec="seconds"),
        }
    )
    metrics_path.write_text(json.dumps(metrics, indent=2), encoding="utf-8")

    print("[Fase3] Entrenamiento y scoring completados")
    print(f"[Fase3] Modelo: {MODEL_PATH}")
    print(f"[Fase3] Metricas: {metrics_path}")


if __name__ == "__main__":
    main()
