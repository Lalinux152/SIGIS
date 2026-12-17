#!/usr/bin/env bash
# Fase 3 v6: entorno del tramo (OpenStreetMap + 012) sobre v5, y variante por severidad.
#   v6      meta: siniestros del mes siguiente (como v3-v5)
#   v6_sev  meta: severidad del mes siguiente, con las mismas variables
# Termina comparando v4, v5, v6 y v6_sev sobre el mismo año de evaluación.
# Requiere haber ejecutado antes ejecutar_fase3_ml_v5.sh. No toca la v3 que usa la API.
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

echo "[Fase3 v6] Cargando capas de entorno de OpenStreetMap"
python3 "$ROOT_DIR/scripts/cargar_entorno_osm_rm.py"

echo "[Fase3 v6] Ejecutando 023_fase3_entorno_tramo_rm.sql"
psql_sigis -f "$SQL_DIR/023_fase3_entorno_tramo_rm.sql"

echo "[Fase3 v6] Entrenando v6 (meta: siniestros)"
python3 "$ROOT_DIR/scripts/entrenar_indice_dinamico_ml.py" --version v6

echo "[Fase3 v6] Entrenando v6_sev (meta: severidad)"
python3 "$ROOT_DIR/scripts/entrenar_indice_dinamico_ml.py" --version v6_sev

echo "[Fase3 v6] Comparando v4, v5, v6 y v6_sev sobre el mismo año de evaluación"
python3 "$ROOT_DIR/scripts/comparar_modelos_fase3.py" --versiones v4 v5 v6 v6_sev

echo "[Fase3 v6] Proceso completado."
