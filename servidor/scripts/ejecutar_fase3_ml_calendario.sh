#!/usr/bin/env bash
# Fase 3 v4: dataset con calendario completo (021) + entrenamiento.
# No toca la v3 (fase3_tramo_mes_dataset_rm, indice_dinamico_tramo_mes_rm), que es la que usa la API.
# Requiere haber ejecutado antes ejecutar_fase3_ml.sh (crea siniestro_tramo_rm_asignacion_ml).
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

psql_sigis() {
  PGPASSWORD="$PGPASSWORD" psql \
    -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
    -v ON_ERROR_STOP=1 -P pager=off "$@"
}

mkdir -p "$REPORTS_DIR"

echo "[Fase3 v4] Ejecutando 021_fase3_dataset_ml_calendario_rm.sql"
psql_sigis -f "$SQL_DIR/021_fase3_dataset_ml_calendario_rm.sql"

echo "[Fase3 v4] Entrenando modelo (calendario completo; necesita ~3 GB de RAM libres)"
python3 "$ROOT_DIR/scripts/entrenar_indice_dinamico_ml.py" --version v4

STAMP="$(date +%Y%m%d_%H%M%S)"
REPORTE="$REPORTS_DIR/fase3_ml_resumen_v4_${STAMP}.txt"

psql_sigis \
  -c "SELECT COUNT(*) AS n_dataset, AVG((y_siniestros_next = 0)::int)::numeric(5,3) AS frac_meta_cero FROM fase3_tramo_mes_calendario_rm;" \
  -c "SELECT COUNT(*) AS n_score FROM indice_dinamico_tramo_mes_calendario_rm;" \
  | tee "$REPORTE"

echo "[Fase3 v4] Proceso completado. Resumen: $REPORTE"
