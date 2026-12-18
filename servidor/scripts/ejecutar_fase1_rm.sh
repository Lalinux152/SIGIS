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

SOLO_VALIDAR="false"
if [[ "${1:-}" == "--solo-validar" ]]; then
  SOLO_VALIDAR="true"
fi

run_sql() {
  local file="$1"
  echo "[Fase1] Ejecutando ${file##*/}"
  PGPASSWORD="$PGPASSWORD" psql \
    -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
    -v ON_ERROR_STOP=1 -P pager=off -f "$file"
}

mkdir -p "$REPORTS_DIR"

if [[ "$SOLO_VALIDAR" != "true" ]]; then
  run_sql "$SQL_DIR/003_base_fase1_rm.sql"
  run_sql "$SQL_DIR/004_clasificar_red_vial_rm.sql"
  run_sql "$SQL_DIR/005_asignar_siniestros_a_tramos_rm.sql"
  run_sql "$SQL_DIR/006_asignacion_umbral_30m.sql"
  run_sql "$SQL_DIR/007_features_tramo_ventana_rm.sql"
  run_sql "$SQL_DIR/008_features_tramo_ventana_completo_rm.sql"
  run_sql "$SQL_DIR/009_tau_clase_ventana_rm.sql"
  run_sql "$SQL_DIR/010_parametros_normalizacion_rm.sql"
  run_sql "$SQL_DIR/011_indice_final_tramo_ventana_rm.sql"
  run_sql "$SQL_DIR/012_entorno_tramo_rm.sql"
  run_sql "$SQL_DIR/013_indice_final_con_e_y_niveles_rm.sql"
  # Tipo y zona predominantes por tramo: capa por tipo y radio de las alertas.
  run_sql "$SQL_DIR/025_perfil_siniestro_tramo_rm.sql"
fi

STAMP="$(date +%Y%m%d_%H%M%S)"
REPORTE="$REPORTS_DIR/fase1_validacion_${STAMP}.txt"

echo "[Fase1] Ejecutando validacion final (014_validacion_fase1_rm.sql)"
PGPASSWORD="$PGPASSWORD" psql \
  -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
  -v ON_ERROR_STOP=1 -P pager=off -f "$SQL_DIR/014_validacion_fase1_rm.sql" \
  | tee "$REPORTE"

echo "[Fase1] Cierre completado. Reporte: $REPORTE"
