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

echo "[Auditoria-Entorno] Ejecutando 017_auditoria_completitud_entorno_rm.sql"
PGPASSWORD="$PGPASSWORD" psql \
  -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
  -v ON_ERROR_STOP=1 -P pager=off -f "$SQL_DIR/017_auditoria_completitud_entorno_rm.sql"

STAMP="$(date +%Y%m%d_%H%M%S)"
REPORTE="$REPORTS_DIR/fase1_auditoria_entorno_${STAMP}.txt"

echo "[Auditoria-Entorno] Exportando resumen de completitud"
{
  PGPASSWORD="$PGPASSWORD" psql \
    -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
    -v ON_ERROR_STOP=1 -P pager=off \
    -c "SELECT variable, pct_no_nulo_promedio, pct_no_nulo_min, pct_no_nulo_max, completitud_global FROM fase1_auditoria_completitud_entorno_resumen ORDER BY pct_no_nulo_promedio DESC;"

  echo ""
  echo "=== Detalle por clase ==="

  PGPASSWORD="$PGPASSWORD" psql \
    -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
    -v ON_ERROR_STOP=1 -P pager=off \
    -c "SELECT variable, clase_via_preliminar, pct_no_nulo, pct_nulo_o_vacio FROM fase1_auditoria_completitud_entorno_detalle ORDER BY variable, clase_via_preliminar;"
} | tee "$REPORTE"

echo "[Auditoria-Entorno] Listo. Reporte: $REPORTE"
