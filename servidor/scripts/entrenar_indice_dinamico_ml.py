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
MODEL_PATH = MODEL_DIR / "indice_dinamico_v1.joblib"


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


def entrenar_y_predecir(df: pd.DataFrame) -> tuple[Pipeline, dict[str, float], pd.DataFrame]:
    df = df.copy()
    df["anio_objetivo"] = pd.to_datetime(df["periodo_objetivo"]).dt.year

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
        "gap_meses",
        "e_norm",
        "mes",
    ]
    feature_cols_cat = ["clase_via_preliminar", "tipo_dia", "franja_horaria", "highway"]
    target_col = "y_siniestros_next"

    train = df[df["anio_objetivo"] <= 2023].copy()
    test = df[df["anio_objetivo"] == 2024].copy()

    if train.empty:
        raise RuntimeError("No hay filas de entrenamiento (<=2023) para Fase 3.")
    if test.empty:
        raise RuntimeError("No hay filas de validacion (anio objetivo 2024) para Fase 3.")

    pre = ColumnTransformer(
        transformers=[
            ("num", "passthrough", feature_cols_num),
            (
                "cat",
                OneHotEncoder(handle_unknown="ignore", sparse_output=False),
                feature_cols_cat,
            ),
        ]
    )

    model = HistGradientBoostingRegressor(
        loss="poisson",
        learning_rate=0.05,
        max_depth=8,
        max_iter=280,
        min_samples_leaf=40,
        random_state=42,
    )

    pipe = Pipeline([("pre", pre), ("model", model)])

    X_train = train[feature_cols_num + feature_cols_cat]
    y_train = train[target_col].astype(float)
    X_test = test[feature_cols_num + feature_cols_cat]
    y_test = test[target_col].astype(float)

    pipe.fit(X_train, y_train)

    pred_test = np.maximum(pipe.predict(X_test), 0.0)
    mae = float(mean_absolute_error(y_test, pred_test))
    rmse = float(root_mean_squared_error(y_test, pred_test))

    # Entrena final sobre todo 2017-2024 disponible para publicar score historico.
    X_full = df[feature_cols_num + feature_cols_cat]
    y_full = df[target_col].astype(float)
    pipe.fit(X_full, y_full)
    pred_full = np.maximum(pipe.predict(X_full), 0.0)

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
        "mae_2024": mae,
        "rmse_2024": rmse,
        "n_train": float(len(train)),
        "n_test_2024": float(len(test)),
        "n_total": float(len(df)),
    }
    return pipe, metrics, out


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
                        "fase3_ml_rm_v1",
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
        model, metrics, out = entrenar_y_predecir(df)
        publicar_score(conn, out)

    joblib.dump(model, MODEL_PATH)

    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    metrics_path = REPORT_DIR / f"fase3_ml_metricas_{stamp}.json"
    metrics.update(
        {
            "modelo": "HistGradientBoostingRegressor(poisson)",
            "dataset_version": "rm_2017_2024_ml_v1",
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
