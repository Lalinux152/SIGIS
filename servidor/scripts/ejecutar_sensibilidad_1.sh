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

echo "[Sensibilidad-1] Ejecutando 015_sensibilidad_1_pesos_umbral_rm.sql"
PGPASSWORD="$PGPASSWORD" psql \
  -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
  -v ON_ERROR_STOP=1 -P pager=off -f "$SQL_DIR/015_sensibilidad_1_pesos_umbral_rm.sql"

STAMP="$(date +%Y%m%d_%H%M%S)"
REPORTE="$REPORTS_DIR/fase1_sensibilidad1_${STAMP}.txt"

echo "[Sensibilidad-1] Exportando resumen comparativo"
PGPASSWORD="$PGPASSWORD" psql \
  -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
  -v ON_ERROR_STOP=1 -P pager=off \
  -c "SELECT esquema_pesos, umbral_m, eventos_asignados, pct_asignados, severidad_total_asignada, h_promedio, f_promedio, vu_promedio, delta_severidad_vs_base, delta_pct_asignados_vs_base FROM fase1_sensibilidad_pesos_umbral_resumen ORDER BY esquema_pesos, umbral_m;" \
  | tee "$REPORTE"

echo "[Sensibilidad-1] Listo. Reporte: $REPORTE"
