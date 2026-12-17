#!/usr/bin/env python3
"""Análisis de Fase 3 para el informe: intervalos de confianza, ablación e importancia.

Todo se mide sobre el año de evaluación (el último año objetivo) del dataset de
calendario completo, las mismas filas que usa comparar_modelos_fase3.py. Ninguno
de estos resultados se usa para elegir el modelo: la selección ya se hizo con los
años de validación al entrenar.

1. Bootstrap por tramo (pareado): se remuestrean tramos con pesos Poisson(1), los
   mismos para todos los métodos en cada réplica, y se recalcula la captura top-10
   por periodo objetivo, tipo de día y franja. Da intervalos al 95 % para cada
   método y para las diferencias entre ellos.
2. Ablación: se reentrena la versión indicada (por defecto v5) con su configuración
   elegida, quitando un grupo de variables cada vez.
3. Importancia por permutación de grupos: en el modelo completo se baraja un grupo
   de variables entre filas del año evaluado y se mide cuánto cae la captura.

Además de la captura de siniestros (la métrica de selección) reporta la captura de
severidad: la fracción de la severidad del mes siguiente que cae en el top-10.

Uso:
  python scripts/analizar_fase3.py [--version v5] [--replicas 1000] [--sin-ablacion]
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
import comparar_modelos_fase3 as comp  # noqa: E402
import entrenar_indice_dinamico_ml as ml  # noqa: E402

GRUPO = ["periodo_objetivo", "tipo_dia", "franja_horaria"]
TOP = 0.10


def captura_ponderada(
    grupo: np.ndarray, score: np.ndarray, y: np.ndarray, w: np.ndarray
) -> float:
    """Captura top-10 media entre grupos, con un peso por fila (bootstrap).

    Con todos los pesos en 1 equivale a la captura del entrenamiento salvo empates.
    """
    orden = np.lexsort((-score, grupo))
    g, ws, ys = grupo[orden], w[orden], y[orden] * w[orden]
    inicio = np.flatnonzero(np.r_[True, g[1:] != g[:-1]])
    cw = np.cumsum(ws)
    base = np.repeat(np.r_[0.0, cw[inicio[1:] - 1]], np.diff(np.r_[inicio, len(g)]))
    cw_g = cw - base
    total_w = np.add.reduceat(ws, inicio)
    total_y = np.add.reduceat(ys, inicio)
    limite = np.repeat(np.ceil(TOP * total_w), np.diff(np.r_[inicio, len(g)]))
    top_y = np.add.reduceat(np.where(cw_g <= limite, ys, 0.0), inicio)
    ok = total_y > 0
    return float(np.mean(top_y[ok] / total_y[ok]))


def bootstrap(df: pd.DataFrame, scores: dict[str, np.ndarray], replicas: int) -> dict:
    grupo = df.groupby(GRUPO, observed=True, sort=False).ngroup().to_numpy()
    tramo = pd.factorize(df["tramo_id"])[0]
    n_tramos = tramo.max() + 1
    y_n = df["y_siniestros_next"].to_numpy(float)
    y_s = df["y_severidad_next"].to_numpy(float)
    rng = np.random.default_rng(42)
    jitter = rng.uniform(0, 1e-9, len(df))  # desempate fijo, igual en todas las réplicas
    s = {k: v + jitter for k, v in scores.items()}

    puntual = {
        k: {"siniestros": captura_ponderada(grupo, v, y_n, np.ones(len(df))),
            "severidad": captura_ponderada(grupo, v, y_s, np.ones(len(df)))}
        for k, v in s.items()
    }
    reps = {k: {"siniestros": [], "severidad": []} for k in s}
    for i in range(replicas):
        w = rng.poisson(1.0, n_tramos)[tramo].astype(float)
        for k, v in s.items():
            reps[k]["siniestros"].append(captura_ponderada(grupo, v, y_n, w))
            reps[k]["severidad"].append(captura_ponderada(grupo, v, y_s, w))
        if (i + 1) % 100 == 0:
            print(f"[Analisis] bootstrap {i + 1}/{replicas}", flush=True)

    def ic(x: list[float]) -> list[float]:
        return [float(np.percentile(x, 2.5)), float(np.percentile(x, 97.5))]

    out: dict = {"metodos": {}, "diferencias": {}}
    for k in s:
        out["metodos"][k] = {
            m: {"captura": puntual[k][m], "ic95": ic(reps[k][m])} for m in ("siniestros", "severidad")
        }
    nombres = list(s)
    for i, a in enumerate(nombres):
        for b in nombres[i + 1:]:
            for m in ("siniestros", "severidad"):
                d = np.array(reps[a][m]) - np.array(reps[b][m])
                out["diferencias"][f"{a} - {b} ({m})"] = {
                    "diferencia": puntual[a][m] - puntual[b][m],
                    "ic95": ic(list(d)),
                    "p_bootstrap": float(min(1.0, 2 * min((d <= 0).mean(), (d >= 0).mean()))),
                }
    return out


def grupos_variables(extra: list[str], extra_cat: list[str]) -> dict[str, list[str]]:
    vecinos = [c for c in extra if c.startswith("vec_")]
    tramo = [c for c in extra if c.startswith("tramo_")]
    entorno = [c for c in extra if c.startswith("ent_")] + extra_cat
    historia_larga = [c for c in extra if c not in vecinos + tramo + entorno]
    grupos = {"entorno_osm": entorno} if entorno else {}
    return grupos | {
        "historia_larga_serie": historia_larga,
        "tramo_todas_ventanas": tramo,
        "vecinos": vecinos,
        "historia_corta_v4": [
            "siniestros_n", "severidad_total", "vulnerables_total", "lesionados_total",
            "proporcion_vulnerables", "h_severidad_km", "f_frecuencia_km", "lag1_siniestros",
            "lag3_siniestros", "lag1_severidad", "roll3_siniestros", "roll3_severidad",
            "trend_siniestros", "trend_severidad", "gap_meses",
        ],
        "via_y_entorno": ["length_m", "e_norm", "highway", "clase_via_preliminar"],
        "calendario": ["mes", "mes_sin", "mes_cos", "periodo_pandemia", "tipo_dia", "franja_horaria"],
    }


def score_captura(df: pd.DataFrame, pred: np.ndarray, y: str = "y_siniestros_next") -> float:
    grupo = df.groupby(GRUPO, observed=True, sort=False).ngroup().to_numpy()
    jit = np.random.default_rng(7).uniform(0, 1e-9, len(df))
    return captura_ponderada(grupo, pred + jit, df[y].to_numpy(float), np.ones(len(df)))


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--version", default="v5")
    ap.add_argument("--comparar", nargs="+", default=["v4"])
    ap.add_argument("--replicas", type=int, default=1000)
    ap.add_argument("--sin-ablacion", action="store_true")
    args = ap.parse_args()

    cfg = ml.VERSIONES[args.version]
    ml.CATEGORICAS_NATIVAS = cfg.get("categoricas_nativas", False)
    ml.OBJETIVO = cfg.get("objetivo", "y_siniestros_next")
    extra = cfg.get("extra_num", [])
    extra_cat = cfg.get("extra_cat", [])
    bundle = joblib.load(ml.MODEL_DIR / f"indice_dinamico_{args.version}.joblib")
    feat_num, feat_cat = bundle["feature_cols_num"], bundle["feature_cols_cat"]

    with psycopg.connect(ml.conninfo()) as conn:
        df = ml.cargar_dataset(conn, cfg["dataset"], extra, extra_cat)
    df = ml.preprocesar_features(df)
    df["anio_objetivo"] = pd.to_datetime(df["periodo_objetivo"]).dt.year
    anio_eval = int(df["anio_objetivo"].max())
    test = df[df["anio_objetivo"] == anio_eval].sort_values(
        ["periodo_objetivo", "tramo_id", "tipo_dia", "franja_horaria"]
    ).copy()  # orden fijo: el desempate no depende del orden de la tabla
    print(f"[Analisis] {args.version}: evaluación {anio_eval}, {len(test):,} filas", flush=True)

    # Baseline de historial: acumulado de la serie hasta el periodo (incluido).
    hist = df.sort_values("periodo").groupby(
        ["tramo_id", "tipo_dia", "franja_horaria"], observed=True
    )["siniestros_n"].cumsum()
    test["base_hist_total"] = hist.loc[test.index].to_numpy(float)

    resultados: dict = {"version": args.version, "anio_eval": anio_eval, "n_filas_eval": len(test)}

    # 1. Bootstrap
    scores = {f"modelo_{args.version}": comp.predecir(bundle, test)}
    for v in args.comparar:
        scores[f"modelo_{v}"] = comp.predecir(joblib.load(ml.MODEL_DIR / f"indice_dinamico_{v}.joblib"), test)
    scores["baseline_hist_total"] = test["base_hist_total"].to_numpy(float)
    resultados["bootstrap"] = bootstrap(test, scores, args.replicas)
    resultados["bootstrap"]["replicas"] = args.replicas
    resultados["bootstrap"]["unidad"] = "tramo (pesos Poisson(1), pareado entre métodos)"

    # 3. Permutación por grupos sobre el modelo ya entrenado (model_eval)
    grupos = grupos_variables(extra, extra_cat)
    base_pred = scores[f"modelo_{args.version}"]
    base_cap = score_captura(test, base_pred)
    base_sev = score_captura(test, base_pred, "y_severidad_next")
    rng = np.random.default_rng(123)
    perm = {}
    for nombre, cols in grupos.items():
        cols = [c for c in cols if c in feat_num + feat_cat]
        caidas, caidas_sev = [], []
        for _ in range(3):
            t = test.copy()
            idx = rng.permutation(len(t))
            for c in cols:  # mismas filas para todo el grupo: conserva su relación interna
                t[c] = t[c].to_numpy()[idx] if not isinstance(t[c].dtype, pd.CategoricalDtype) \
                    else pd.Categorical(t[c].to_numpy()[idx], dtype=t[c].dtype)
            p = comp.predecir(bundle, t)
            caidas.append(base_cap - score_captura(t, p))
            caidas_sev.append(base_sev - score_captura(t, p, "y_severidad_next"))
        perm[nombre] = {
            "variables": cols,
            "caida_captura_siniestros": float(np.mean(caidas)),
            "caida_captura_severidad": float(np.mean(caidas_sev)),
        }
        print(f"[Analisis] permutación {nombre}: -{np.mean(caidas):.4f}", flush=True)
    resultados["permutacion"] = {"captura_base": base_cap, "captura_sev_base": base_sev, "grupos": perm}

    # 2. Ablación: reentrenar con la configuración elegida, sin cada grupo
    if not args.sin_ablacion:
        config = {
            "mode": bundle["selected_mode"],
            "scenario": bundle["selected_scenario"],
            "params": bundle["selected_params"],
            "pos_weight": bundle.get("selected_pos_weight", ml.PESO_POSITIVO_BASE),
        }
        train = df[df["anio_objetivo"] < anio_eval]
        variantes = {
            "completo": [],
            "sin_vecinos": grupos["vecinos"],
            "sin_historia_larga": grupos["historia_larga_serie"] + grupos["tramo_todas_ventanas"],
            "sin_historia_larga_ni_vecinos": grupos["historia_larga_serie"] + grupos["tramo_todas_ventanas"]
            + grupos["vecinos"],
        }
        if "entorno_osm" in grupos:
            variantes["sin_entorno"] = grupos["entorno_osm"]
        abl = {}
        for nombre, quitar in variantes.items():
            num = [c for c in feat_num if c not in quitar]
            cat = [c for c in feat_cat if c not in quitar]
            _, pred = ml.fit_with_config(train, test, num, cat, config)
            abl[nombre] = {
                "quitadas": quitar,
                "captura_siniestros": score_captura(test, pred),
                "captura_severidad": score_captura(test, pred, "y_severidad_next"),
            }
            print(f"[Analisis] ablación {nombre}: {abl[nombre]['captura_siniestros']:.4f}", flush=True)
        resultados["ablacion"] = {"config": config, "variantes": abl}

    resultados["generado_en"] = datetime.now().isoformat(timespec="seconds")
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    path = ml.REPORT_DIR / f"fase3_analisis_{args.version}_{stamp}.json"
    path.write_text(json.dumps(resultados, indent=2, default=str), encoding="utf-8")
    print(f"[Analisis] Resultados: {path}")


if __name__ == "__main__":
    main()
