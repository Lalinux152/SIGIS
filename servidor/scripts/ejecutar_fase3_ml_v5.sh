#!/usr/bin/env bash
# Fase 3 v5: calendario completo (021) + historia larga y vecinos (022) + entrenamiento
# + comparación con v3 y v4 sobre el mismo año de evaluación.
# No toca la v3 (la que usa la API) ni la v4.
# Requiere haber ejecutado antes ejecutar_fase3_ml.sh (v3) y ejecutar_fase3_ml_calendario.sh (v4):
# la comparación carga sus modelos.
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

echo "[Fase3 v5] Ejecutando 022_fase3_dataset_ml_historia_vecinos_rm.sql"
psql_sigis -f "$SQL_DIR/022_fase3_dataset_ml_historia_vecinos_rm.sql"

echo "[Fase3 v5] Entrenando modelo (necesita ~6 GB de RAM libres)"
python3 "$ROOT_DIR/scripts/entrenar_indice_dinamico_ml.py" --version v5

echo "[Fase3 v5] Comparando v3, v4 y v5 sobre el mismo año de evaluación"
python3 "$ROOT_DIR/scripts/comparar_modelos_fase3.py" --versiones v3 v4 v5

echo "[Fase3 v5] Proceso completado."
