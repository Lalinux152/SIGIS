#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SQL_DIR="$ROOT_DIR/sql"
REPORTS_DIR="$ROOT_DIR/reports"

if [[ -f "$ROOT_DIR/.env" ]]; then
  # shellcheck disable=SC1090
  set -a
  source "$ROOT_DIR/.env"
  set +a
fi

PGHOST="${PGHOST:-localhost}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-sigis}"
PGDATABASE="${PGDATABASE:-mapa}"
PGPASSWORD="${PGPASSWORD:-sigis}"

mkdir -p "$REPORTS_DIR"

echo "[Sensibilidad-2] Ejecutando 016_sensibilidad_2_normalizacion_suavizado_rm.sql"
PGPASSWORD="$PGPASSWORD" psql \
  -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
  -v ON_ERROR_STOP=1 -P pager=off -f "$SQL_DIR/016_sensibilidad_2_normalizacion_suavizado_rm.sql"

STAMP="$(date +%Y%m%d_%H%M%S)"
REPORTE="$REPORTS_DIR/fase1_sensibilidad2_${STAMP}.txt"

echo "[Sensibilidad-2] Exportando resumen comparativo"
PGPASSWORD="$PGPASSWORD" psql \
  -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
  -v ON_ERROR_STOP=1 -P pager=off \
  -c "SELECT escenario, n, min_indice, max_indice, promedio, p95, n_alto_muy_alto, spearman_aprox, overlap_top10_promedio FROM fase1_sensibilidad_norm_suav_resumen ORDER BY escenario;" \
  | tee "$REPORTE"

echo "[Sensibilidad-2] Listo. Reporte: $REPORTE"
