#!/usr/bin/env python3
"""Entrena el indice dinamico de Fase 3 y publica scoring en PostgreSQL."""

from __future__ import annotations

import argparse
import gc
import json
import os
import tempfile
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

# Versiones del dataset de Fase 3. v3 usa solo los meses con siniestros (018);
# v4 usa el calendario completo con ceros (021). La v3 sigue siendo el valor por defecto.
VERSIONES = {
    "v3": {
        "dataset": "fase3_tramo_mes_dataset_rm",
        "tabla_score": "indice_dinamico_tramo_mes_rm",
        "sql": "sql/018_fase3_dataset_ml_rm.sql",
        "dataset_version": "rm_2020_plus_ml_v3",
    },
    "v4": {
        "dataset": "fase3_tramo_mes_calendario_rm",
        "tabla_score": "indice_dinamico_tramo_mes_calendario_rm",
        "sql": "sql/021_fase3_dataset_ml_calendario_rm.sql",
        "dataset_version": "rm_2020_plus_ml_calendario_v4",
    },
    # v5: mismas filas que v4 + historia larga y tramos vecinos (022), categoricas
    # nativas del modelo, peso de los meses con siniestros como parte de la busqueda
    # y seleccion validada en los dos anios previos al de evaluacion.
    "v5": {
        "dataset": "fase3_tramo_mes_calendario_v5_rm",
        "tabla_score": "indice_dinamico_tramo_mes_calendario_v5_rm",
        "sql": "sql/022_fase3_dataset_ml_historia_vecinos_rm.sql",
        "dataset_version": "rm_2020_plus_ml_historia_vecinos_v5",
        "extra_num": [
            "roll6_siniestros",
            "roll12_siniestros",
            "roll12_severidad",
            "hist_siniestros",
            "hist_severidad",
            "hist_tasa_mes",
            "meses_desde_ultimo",
            "tramo_roll12",
            "tramo_hist",
            "vec_n",
            "vec_roll12",
            "vec_hist",
            "vec_tramo_roll12",
            "vec_tramo_hist",
        ],
        "categoricas_nativas": True,
        "anios_validacion": 2,
        "pesos_positivos": [1.0, 2.0],
        "grid": [
            {"loss": "poisson", "max_depth": 8, "learning_rate": 0.05, "max_iter": 300, "min_samples_leaf": 40},
            {"loss": "poisson", "max_depth": 8, "learning_rate": 0.03, "max_iter": 500, "min_samples_leaf": 15},
            {"loss": "poisson", "max_depth": 10, "learning_rate": 0.05, "max_iter": 400,
             "min_samples_leaf": 100, "l2_regularization": 1.0},
        ],
    },
}

# v6: v5 + entorno del tramo (023): componentes de 012, elementos de OpenStreetMap
# a <= 30 m y uso de suelo. Misma busqueda y seleccion que v5.
ENTORNO_NUM = [
    "ent_vel_max", "ent_sinuosidad", "ent_nodos", "ent_bidireccional", "ent_puente",
    "ent_tunel", "ent_enlace_autopista", "ent_jerarquia", "ent_semaforos",
    "ent_cruces_peatonales", "ent_pare_ceda", "ent_paraderos", "ent_educacion",
    "ent_comercio", "ent_cruce_ferroviario", "ent_salida_autopista", "ent_semaforos_km",
    "ent_cruces_peatonales_km", "ent_paraderos_km", "ent_comercio_km",
]
VERSIONES["v6"] = {
    **VERSIONES["v5"],
    "dataset": "fase3_tramo_mes_calendario_v6_rm",
    "tabla_score": "indice_dinamico_tramo_mes_calendario_v6_rm",
    "sql": "sql/023_fase3_entorno_tramo_rm.sql",
    "dataset_version": "rm_2020_plus_ml_entorno_v6",
    "extra_num": VERSIONES["v5"]["extra_num"] + ENTORNO_NUM,
    "extra_cat": ["uso_suelo"],
}
# v6_sev: mismas variables que v6, pero la meta es la severidad del mes siguiente
# (10 fallecidos + 5 graves + 3 menos graves + 1 leves) y la seleccion usa la
# captura de severidad. Ordena los tramos por severidad esperada.
VERSIONES["v6_sev"] = {
    **VERSIONES["v6"],
    "tabla_score": "indice_dinamico_tramo_mes_calendario_v6_sev_rm",
    "dataset_version": "rm_2020_plus_ml_entorno_v6_sev",
    "objetivo": "y_severidad_next",
    "baseline_lag": "lag1_severidad",
}

# Valores de v3 y v4, que no definen estas claves.
GRID_BASE = [
    {"loss": "poisson", "max_depth": 6, "learning_rate": 0.05, "max_iter": 220, "min_samples_leaf": 40},
    {"loss": "poisson", "max_depth": 8, "learning_rate": 0.05, "max_iter": 280, "min_samples_leaf": 40},
    {"loss": "poisson", "max_depth": 10, "learning_rate": 0.03, "max_iter": 420, "min_samples_leaf": 25},
    {"loss": "poisson", "max_depth": 8, "learning_rate": 0.03, "max_iter": 500, "min_samples_leaf": 15},
]
PESO_POSITIVO_BASE = 2.0
# main() la activa segun la version (v5); v3 y v4 usan one-hot.
CATEGORICAS_NATIVAS = False
# Meta del modelo y de la captura. main() la cambia solo en v6_sev.
OBJETIVO = "y_siniestros_next"

COLUMNAS_TEXTO = ["highway", "clase_via_preliminar", "tipo_dia", "franja_horaria"]
COLUMNAS_FLOAT = [
    "length_m",
    "proporcion_vulnerables",
    "h_severidad_km",
    "f_frecuencia_km",
    "roll3_siniestros",
    "roll3_severidad",
    "e_norm",
]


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


def cargar_dataset(
    conn: psycopg.Connection,
    tabla: str,
    extra_cols: list[str] | None = None,
    extra_cat: list[str] | None = None,
    pronostico: bool = False,
) -> pd.DataFrame:
    """Lee el dataset con COPY a un CSV temporal: el calendario completo (v4) tiene
    millones de filas y no cabe en memoria como lista de diccionarios.

    Por defecto solo trae filas con meta. Con pronostico=True trae solo las del
    ultimo mes con datos (021 las deja con meta NULL), para predecir el mes siguiente.
    """
    extra_cols = extra_cols or []
    extra_cat = extra_cat or []
    extra_sql = "".join(f"\n          {c}," for c in extra_cols + extra_cat)
    query = f"""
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
          e_norm,{extra_sql}
          y_siniestros_next,
          y_severidad_next
        FROM {tabla}
        WHERE y_siniestros_next IS {"NULL" if pronostico else "NOT NULL"}
    """
    # Carpeta temporal y no NamedTemporaryFile: en Windows ese archivo no se puede
    # volver a abrir por nombre mientras sigue abierto.
    with tempfile.TemporaryDirectory() as tmp_dir:
        tmp_csv = os.path.join(tmp_dir, "dataset.csv")
        with conn.cursor() as cur:
            cur.execute("SET statement_timeout = 0")
            with open(tmp_csv, "wb") as destino:
                with cur.copy(f"COPY ({query}) TO STDOUT WITH (FORMAT csv, HEADER true)") as copy:
                    for bloque in copy:
                        destino.write(bloque)
        dtypes = {c: "category" for c in COLUMNAS_TEXTO + extra_cat}
        dtypes.update({c: "float64" for c in COLUMNAS_FLOAT + extra_cols})
        # Por bloques, para no tener a la vez el CSV completo como texto y el DataFrame.
        bloques = []
        for bloque in pd.read_csv(
            tmp_csv, dtype=dtypes, parse_dates=["periodo", "periodo_objetivo"], chunksize=500_000
        ):
            enteros = [
                c for c in bloque.columns
                if pd.api.types.is_integer_dtype(bloque[c]) and c not in ("osm_way_id", "tramo_id")
            ]
            bloque[enteros] = bloque[enteros].astype("int32")
            bloques.append(bloque)
        df = pd.concat(bloques, ignore_index=True)
        del bloques
        for c in COLUMNAS_TEXTO + extra_cat:  # las categorias de cada bloque pueden diferir
            df[c] = df[c].astype("category")
    if df.empty:
        raise RuntimeError(f"{tabla} no tiene filas. Ejecuta primero el SQL que la crea.")
    df["osm_way_id"] = df["osm_way_id"].astype("Int64")
    return df


def calcular_nivel(score: float) -> str:
    if score >= 0.9:
        return "muy_alto"
    if score >= 0.75:
        return "alto"
    if score >= 0.5:
        return "moderado"
    return "bajo"


def preprocesar_features(df: pd.DataFrame) -> pd.DataFrame:
    # En el mismo DataFrame (sin copia): con el calendario completo una copia no cabe en memoria.
    out = df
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


def fit_predict_global(
    train_df: pd.DataFrame,
    pred_df: pd.DataFrame,
    feature_cols_num: list[str],
    feature_cols_cat: list[str],
    params: dict,
    pandemic_weight: float,
    pos_weight: float = PESO_POSITIVO_BASE,
) -> tuple[Pipeline | HistGradientBoostingRegressor, np.ndarray]:
    x_cols = feature_cols_num + feature_cols_cat
    x_train = train_df[x_cols]
    y_train = train_df[OBJETIVO].astype(float)
    x_pred = pred_df[x_cols]

    w = np.where(y_train > 0, pos_weight, 1.0).astype(float)
    w = w * np.where(train_df["periodo_pandemia"].astype(int).to_numpy() == 1, pandemic_weight, 1.0)

    if CATEGORICAS_NATIVAS:
        # Las columnas de texto ya son category de pandas: el modelo las usa sin one-hot.
        model = HistGradientBoostingRegressor(random_state=42, categorical_features="from_dtype", **params)
        model.fit(x_train, y_train, sample_weight=w)
        return model, np.maximum(model.predict(x_pred), 0.0)

    pre = build_preprocessor(feature_cols_num, feature_cols_cat)
    model = HistGradientBoostingRegressor(random_state=42, **params)
    pipe = Pipeline([("pre", pre), ("model", model)])

    pipe.fit(x_train, y_train, model__sample_weight=w)
    pred = np.maximum(pipe.predict(x_pred), 0.0)
    return pipe, pred


def fit_predict_by_class(
    train_df: pd.DataFrame,
    pred_df: pd.DataFrame,
    feature_cols_num: list[str],
    feature_cols_cat: list[str],
    params: dict,
    pandemic_weight: float,
    pos_weight: float = PESO_POSITIVO_BASE,
) -> tuple[dict[str, Pipeline], np.ndarray]:
    classes = sorted(pred_df["clase_via_preliminar"].dropna().unique().tolist())
    models: dict[str, Pipeline] = {}
    pred = np.zeros(len(pred_df), dtype=float)

    # Fallback global cuando una clase queda con muy pocos datos. Se entrena solo si
    # hace falta: es determinista (random_state fijo), asi que no cambia resultados.
    fallback_model = None

    for clase in classes:
        tr = train_df[train_df["clase_via_preliminar"] == clase]
        te_idx = pred_df.index[pred_df["clase_via_preliminar"] == clase]
        te = pred_df.loc[te_idx]

        if len(tr) < 500 or len(te) == 0:
            if fallback_model is None:
                fallback_model, _ = fit_predict_global(
                    train_df,
                    pred_df.iloc[:1],
                    feature_cols_num,
                    feature_cols_cat,
                    params,
                    pandemic_weight,
                    pos_weight,
                )
            pred_vals = np.maximum(fallback_model.predict(te[feature_cols_num + feature_cols_cat]), 0.0)
            pred[pred_df.index.get_indexer(te_idx)] = pred_vals
            continue

        model, pred_vals = fit_predict_global(
            tr,
            te,
            feature_cols_num,
            feature_cols_cat,
            params,
            pandemic_weight,
            pos_weight,
        )
        models[clase] = model
        pred[pred_df.index.get_indexer(te_idx)] = pred_vals

    return models, pred


def capture_table(df: pd.DataFrame, preds: np.ndarray, top_frac: float) -> pd.DataFrame:
    tmp = df[["periodo_objetivo", "tipo_dia", "franja_horaria", OBJETIVO]].copy()
    tmp["pred"] = preds

    out_rows: list[dict] = []
    for (periodo, tipo, franja), g in tmp.groupby(["periodo_objetivo", "tipo_dia", "franja_horaria"], dropna=False):
        y_total = float(g[OBJETIVO].sum())
        if y_total <= 0:
            continue
        k = max(1, int(np.ceil(len(g) * top_frac)))
        top = g.nlargest(k, "pred")
        y_top = float(top[OBJETIVO].sum())
        out_rows.append(
            {
                "periodo_objetivo": periodo,
                "tipo_dia": tipo,
                "franja_horaria": franja,
                "capture": y_top / y_total,
            }
        )

    if not out_rows:
        return pd.DataFrame(columns=["periodo_objetivo", "tipo_dia", "franja_horaria", "capture"])
    return pd.DataFrame(out_rows)


def capture_summary(table: pd.DataFrame, threshold: float = 0.11) -> dict[str, float]:
    if table.empty:
        return {
            "mean": 0.0,
            "min": 0.0,
            "p25": 0.0,
            "std": 0.0,
            "pct_ge_threshold": 0.0,
        }

    vals = table["capture"].astype(float)
    return {
        "mean": float(vals.mean()),
        "min": float(vals.min()),
        "p25": float(vals.quantile(0.25)),
        "std": float(vals.std(ddof=0)),
        "pct_ge_threshold": float((vals >= threshold).mean()),
    }


def capture_mean(df: pd.DataFrame, preds: np.ndarray, top_frac: float) -> float:
    table = capture_table(df, preds, top_frac)
    if table.empty:
        return 0.0
    return float(table["capture"].mean())


def evaluate_candidate(
    train_df: pd.DataFrame,
    val_df: pd.DataFrame,
    feature_cols_num: list[str],
    feature_cols_cat: list[str],
    params: dict,
    mode: str,
    scenario: str,
    pos_weight: float = PESO_POSITIVO_BASE,
) -> dict:
    if scenario == "exclude_pandemia":
        tr = train_df[train_df["periodo_pandemia"] == 0].copy()
        pandemic_weight = 1.0
    elif scenario == "downweight_pandemia":
        tr = train_df.copy()
        pandemic_weight = 0.75
    else:
        tr = train_df.copy()
        pandemic_weight = 1.0

    if tr.empty:
        return {
            "params": params,
            "mode": mode,
            "scenario": scenario,
            "cap10_mean": 0.0,
            "cap10_min": 0.0,
            "mae": 1e9,
            "rmse": 1e9,
            "model": None,
            "pred": np.zeros(len(val_df), dtype=float),
        }

    if mode == "por_clase":
        model, pred = fit_predict_by_class(
            tr,
            val_df,
            feature_cols_num,
            feature_cols_cat,
            params,
            pandemic_weight,
            pos_weight,
        )
    else:
        model, pred = fit_predict_global(
            tr,
            val_df,
            feature_cols_num,
            feature_cols_cat,
            params,
            pandemic_weight,
            pos_weight,
        )

    y_val = val_df[OBJETIVO].astype(float).to_numpy()
    table = capture_table(val_df, pred, 0.10)
    summary = capture_summary(table, threshold=0.11)

    return {
        "params": params,
        "mode": mode,
        "scenario": scenario,
        "pos_weight": pos_weight,
        "cap10_mean": summary["mean"],
        "cap10_min": summary["min"],
        "mae": float(mean_absolute_error(y_val, pred)),
        "rmse": float(root_mean_squared_error(y_val, pred)),
        "model": model,
        "pred": pred,
    }


def seleccionar_mejor_config(
    splits: list[tuple[int, pd.DataFrame, pd.DataFrame]],
    feature_cols_num: list[str],
    feature_cols_cat: list[str],
    grid: list[dict] | None = None,
    pos_weights: list[float] | None = None,
) -> dict:
    """Elige la configuracion por captura top-10 en validacion.

    splits: (anio_validacion, train, val). Con varios anios, las metricas de cada
    configuracion se promedian entre ellos; con uno solo (v3 y v4) el resultado es
    el mismo que antes. El anio de evaluacion nunca participa en la seleccion.
    """
    grid = grid or GRID_BASE
    pos_weights = pos_weights or [PESO_POSITIVO_BASE]
    modes = ["global", "por_clase"]
    scenarios = ["downweight_pandemia", "exclude_pandemia"]

    best: dict | None = None
    n_total = len(grid) * len(modes) * len(scenarios) * len(pos_weights)
    n = 0
    for params in grid:
        for mode in modes:
            for scenario in scenarios:
                for pos_weight in pos_weights:
                    n += 1
                    por_anio = []
                    for anio_val, train_tune, val_tune in splits:
                        r = evaluate_candidate(
                            train_tune,
                            val_tune,
                            feature_cols_num,
                            feature_cols_cat,
                            params,
                            mode,
                            scenario,
                            pos_weight,
                        )
                        r["anio_val"] = anio_val
                        por_anio.append(r)
                    res = {
                        "params": params,
                        "mode": mode,
                        "scenario": scenario,
                        "pos_weight": pos_weight,
                        "cap10_mean": float(np.mean([r["cap10_mean"] for r in por_anio])),
                        "cap10_min": float(np.mean([r["cap10_min"] for r in por_anio])),
                        "mae": float(np.mean([r["mae"] for r in por_anio])),
                        "rmse": float(np.mean([r["rmse"] for r in por_anio])),
                        "por_anio": [
                            {k: r[k] for k in ("anio_val", "cap10_mean", "cap10_min", "mae", "rmse")}
                            for r in por_anio
                        ],
                        "model": None,
                    }
                    if len(splits) > 1:
                        print(
                            f"[Fase3]   {n}/{n_total} {mode} / {scenario} / w+={pos_weight} / {params}: "
                            f"cap10 {res['cap10_mean']:.4f}",
                            flush=True,
                        )
                    del por_anio
                    if best is None:
                        best = res
                        continue

                    # Objetivo principal: ranking operativo estable.
                    cand = (res["cap10_mean"], res["cap10_min"], -res["mae"])
                    cur = (best["cap10_mean"], best["cap10_min"], -best["mae"])
                    if cand > cur:
                        best = res

    if best is None:
        raise RuntimeError("No se pudo seleccionar configuracion para Fase 3.")
    return best


def fit_with_config(
    train_df: pd.DataFrame,
    pred_df: pd.DataFrame,
    feature_cols_num: list[str],
    feature_cols_cat: list[str],
    config: dict,
) -> tuple[object, np.ndarray]:
    mode = config["mode"]
    scenario = config["scenario"]
    params = config["params"]
    pos_weight = config.get("pos_weight", PESO_POSITIVO_BASE)

    if scenario == "exclude_pandemia":
        tr = train_df[train_df["periodo_pandemia"] == 0].copy()
        pandemic_weight = 1.0
    elif scenario == "downweight_pandemia":
        tr = train_df.copy()
        pandemic_weight = 0.75
    else:
        tr = train_df.copy()
        pandemic_weight = 1.0

    if mode == "por_clase":
        return fit_predict_by_class(
            tr,
            pred_df,
            feature_cols_num,
            feature_cols_cat,
            params,
            pandemic_weight,
            pos_weight,
        )
    return fit_predict_global(
        tr,
        pred_df,
        feature_cols_num,
        feature_cols_cat,
        params,
        pandemic_weight,
        pos_weight,
    )


def entrenar_y_predecir(df: pd.DataFrame, version: str) -> tuple[dict, dict[str, float | list], pd.DataFrame]:
    cfg = VERSIONES[version]
    df = preprocesar_features(df)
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
        "periodo_pandemia",
        "gap_meses",
        "e_norm",
        "mes",
        "mes_sin",
        "mes_cos",
        "trend_siniestros",
        "trend_severidad",
    ] + cfg.get("extra_num", [])
    feature_cols_cat = ["clase_via_preliminar", "tipo_dia", "franja_horaria", "highway"] + cfg.get("extra_cat", [])

    eval_year = int(df["anio_objetivo"].max())
    val_year = eval_year - 1
    n_anios_val = cfg.get("anios_validacion", 1)
    val_years = [eval_year - k for k in range(n_anios_val, 0, -1)]

    if not (df["anio_objetivo"] < eval_year).any():
        raise RuntimeError("No hay filas de entrenamiento para Fase 3.")

    # Mismas filas y orden que filtrar desde train; se arman antes que train/test
    # para no tener las cuatro particiones en memoria a la vez.
    splits = [
        (vy, df[df["anio_objetivo"] < vy].copy(), df[df["anio_objetivo"] == vy].copy())
        for vy in val_years
    ]
    splits = [s for s in splits if not s[1].empty and not s[2].empty]

    if not splits:
        train = df[df["anio_objetivo"] < eval_year].copy()
        train_tune = train.sample(frac=0.8, random_state=42)
        val_tune = train.drop(train_tune.index)
        val_year = int(pd.to_datetime(val_tune["periodo_objetivo"]).dt.year.mode().iloc[0])
        splits = [(val_year, train_tune, val_tune)]
        del train, train_tune, val_tune
    val_years = [s[0] for s in splits]

    best = seleccionar_mejor_config(
        splits,
        feature_cols_num,
        feature_cols_cat,
        cfg.get("grid"),
        cfg.get("pesos_positivos"),
    )
    best["model"] = None
    del splits
    gc.collect()
    print(
        f"[Fase3] Configuracion elegida: {best['mode']} / {best['scenario']} / "
        f"w+={best['pos_weight']} / {best['params']}",
        flush=True,
    )

    train = df[df["anio_objetivo"] < eval_year].copy()
    test = df[df["anio_objetivo"] == eval_year].copy()
    if test.empty:
        raise RuntimeError(f"No hay filas de validacion para anio objetivo {eval_year}.")

    model_eval, pred_test = fit_with_config(
        train,
        test,
        feature_cols_num,
        feature_cols_cat,
        best,
    )

    y_test = test[OBJETIVO].astype(float).to_numpy()
    mae_model = float(mean_absolute_error(y_test, pred_test))
    rmse_model = float(root_mean_squared_error(y_test, pred_test))

    cap5_eval = capture_mean(test, pred_test, 0.05)
    cap10_table_eval = capture_table(test, pred_test, 0.10)
    cap10_eval_summary = capture_summary(cap10_table_eval, threshold=0.11)
    cap20_eval = capture_mean(test, pred_test, 0.20)

    baseline = test[cfg.get("baseline_lag", "lag1_siniestros")].astype(float).to_numpy()
    mae_baseline = float(mean_absolute_error(y_test, baseline))
    rmse_baseline = float(root_mean_squared_error(y_test, baseline))
    n_train, n_test = len(train), len(test)
    del train, test, baseline, pred_test
    gc.collect()

    model_full, pred_full = fit_with_config(
        df,
        df,
        feature_cols_num,
        feature_cols_cat,
        best,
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

    metrics: dict[str, float | list] = {
        "eval_year": float(eval_year),
        "val_year": float(val_year),
        "selected_mode": best["mode"],
        "selected_pandemia_scenario": best["scenario"],
        "selected_params": best["params"],
        "selected_pos_weight": best["pos_weight"],
        "objetivo": OBJETIVO,
        "val_years": val_years,
        "val_por_anio": best["por_anio"],
        "categoricas_nativas": CATEGORICAS_NATIVAS,
        "feature_cols_num": feature_cols_num,
        "mae_eval": mae_model,
        "rmse_eval": rmse_model,
        "capture_top05_eval": cap5_eval,
        "capture_top10_eval": cap10_eval_summary["mean"],
        "capture_top20_eval": cap20_eval,
        "capture_top10_min_eval": cap10_eval_summary["min"],
        "capture_top10_p25_eval": cap10_eval_summary["p25"],
        "capture_top10_std_eval": cap10_eval_summary["std"],
        "capture_top10_pct_ge_0_11_eval": cap10_eval_summary["pct_ge_threshold"],
        "estabilidad_threshold": 0.11,
        "estabilidad_aprobada_eval": 1.0 if cap10_eval_summary["pct_ge_threshold"] >= 0.70 else 0.0,
        "mae_baseline_lag1_eval": mae_baseline,
        "rmse_baseline_lag1_eval": rmse_baseline,
        "lift_capture_top10_vs_random": cap10_eval_summary["mean"] / 0.10 if cap10_eval_summary["mean"] > 0 else 0.0,
        "mejora_mae_vs_baseline_pct": ((mae_baseline - mae_model) / mae_baseline * 100.0)
        if mae_baseline > 0
        else 0.0,
        "mejora_rmse_vs_baseline_pct": ((rmse_baseline - rmse_model) / rmse_baseline * 100.0)
        if rmse_baseline > 0
        else 0.0,
        "n_train": float(n_train),
        "n_test_eval": float(n_test),
        "n_total": float(len(df)),
        "val_capture_top10_mean": float(best["cap10_mean"]),
        "val_capture_top10_min": float(best["cap10_min"]),
        "val_mae": float(best["mae"]),
        "val_rmse": float(best["rmse"]),
        "capture_top10_by_periodo_franja_eval": cap10_table_eval.sort_values(
            ["periodo_objetivo", "tipo_dia", "franja_horaria"]
        )
        .assign(periodo_objetivo=lambda t: pd.to_datetime(t["periodo_objetivo"]).dt.strftime("%Y-%m-%d"))
        .to_dict(orient="records"),
    }

    model_bundle = {
        "version": f"fase3_ml_rm_{version}",
        "feature_cols_num": feature_cols_num,
        "feature_cols_cat": feature_cols_cat,
        "selected_mode": best["mode"],
        "selected_scenario": best["scenario"],
        "selected_params": best["params"],
        "selected_pos_weight": best["pos_weight"],
        "objetivo": OBJETIVO,
        "categoricas_nativas": CATEGORICAS_NATIVAS,
        "model_full": model_full,
        "model_eval": model_eval,
    }

    return model_bundle, metrics, out


def publicar_score(conn: psycopg.Connection, out: pd.DataFrame, tabla: str, version: str) -> None:
    with conn.cursor() as cur:
        cur.execute("SET statement_timeout = '120s'")
        cur.execute(f"DROP TABLE IF EXISTS {tabla}")
        cur.execute(
            f"""
            CREATE TABLE {tabla} (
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
            f"""
            COPY {tabla} (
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
                        row.periodo.date(),
                        row.periodo_objetivo.date(),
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
                        f"fase3_ml_rm_{version}",
                    )
                )

        # Sufijo por version: con el nombre de la tabla, PostgreSQL corta el nombre del
        # indice a 63 caracteres y v6 y v6_sev chocaban.
        sufijo = "" if tabla == VERSIONES["v3"]["tabla_score"] else f"_{version}"
        cur.execute(f"CREATE INDEX idx_indice_din_periodo{sufijo} ON {tabla} (periodo_objetivo)")
        cur.execute(f"CREATE INDEX idx_indice_din_nivel{sufijo} ON {tabla} (nivel_4)")
        cur.execute(f"CREATE INDEX idx_indice_din_tramo{sufijo} ON {tabla} (tramo_id)")
        cur.execute(f"ANALYZE {tabla}")
    conn.commit()


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--version",
        choices=sorted(VERSIONES),
        default="v3",
        help="v3: dataset de 018 (solo meses con siniestros). v4: calendario completo de 021.",
    )
    args = ap.parse_args()
    cfg = VERSIONES[args.version]
    global CATEGORICAS_NATIVAS, OBJETIVO
    CATEGORICAS_NATIVAS = cfg.get("categoricas_nativas", False)
    OBJETIVO = cfg.get("objetivo", "y_siniestros_next")
    model_path = MODEL_DIR / f"indice_dinamico_{args.version}.joblib"

    MODEL_DIR.mkdir(parents=True, exist_ok=True)
    REPORT_DIR.mkdir(parents=True, exist_ok=True)

    with psycopg.connect(conninfo()) as conn:
        df = cargar_dataset(conn, cfg["dataset"], cfg.get("extra_num"), cfg.get("extra_cat"))
        print(f"[Fase3] {args.version}: {len(df):,} filas leidas de {cfg['dataset']}", flush=True)
        model_bundle, metrics, out = entrenar_y_predecir(df, args.version)
        publicar_score(conn, out, cfg["tabla_score"], args.version)

    joblib.dump(model_bundle, model_path)

    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    metrics_path = REPORT_DIR / f"fase3_ml_metricas_{args.version}_{stamp}.json"
    metrics.update(
        {
            "modelo": f"HGBR(poisson)+ranking_stability_tuning_{args.version}",
            "dataset_version": cfg["dataset_version"],
            "dataset_tabla": cfg["dataset"],
            "modelo_path": str(model_path.relative_to(ROOT)),
            "tabla_score": cfg["tabla_score"],
            "generado_en": datetime.now().isoformat(timespec="seconds"),
        }
    )
    metrics_path.write_text(json.dumps(metrics, indent=2, default=str), encoding="utf-8")

    print("[Fase3] Entrenamiento y scoring completados")
    print(f"[Fase3] Modelo: {model_path}")
    print(f"[Fase3] Metricas: {metrics_path}")


if __name__ == "__main__":
    main()
