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

run_sql() {
  local file="$1"
  echo "[Fase3] Ejecutando ${file##*/}"
  PGPASSWORD="$PGPASSWORD" psql \
    -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
    -v ON_ERROR_STOP=1 -P pager=off -f "$file"
}

mkdir -p "$REPORTS_DIR"

run_sql "$SQL_DIR/018_fase3_dataset_ml_rm.sql"

echo "[Fase3] Entrenando modelo y publicando score dinamico"
python3 "$ROOT_DIR/scripts/entrenar_indice_dinamico_ml.py"

STAMP="$(date +%Y%m%d_%H%M%S)"
REPORTE="$REPORTS_DIR/fase3_ml_resumen_${STAMP}.txt"

PGPASSWORD="$PGPASSWORD" psql \
  -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
  -v ON_ERROR_STOP=1 -P pager=off \
  -c "SELECT COUNT(*) AS n_dataset FROM fase3_tramo_mes_dataset_rm;" \
  -c "SELECT COUNT(*) AS n_score FROM indice_dinamico_tramo_mes_rm;" \
  -c "SELECT periodo_objetivo, tipo_dia, franja_horaria, ROUND(AVG(indice_dinamico_0_1)::numeric,4) AS promedio, ROUND(MAX(indice_dinamico_0_1)::numeric,4) AS maximo FROM indice_dinamico_tramo_mes_rm GROUP BY 1,2,3 ORDER BY 1 DESC,2,3 LIMIT 24;" \
  | tee "$REPORTE"

echo "[Fase3] Proceso completado. Resumen: $REPORTE"
