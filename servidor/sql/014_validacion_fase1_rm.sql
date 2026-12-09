-- Validacion de cierre Fase 1 (RM 2022-2025)

\echo '=== 1) Existencia de objetos clave ==='
SELECT
  to_regclass('public.siniestros') AS siniestros,
  to_regclass('public.red_vial_osm_rm') AS red_vial_osm_rm,
  to_regclass('public.red_vial_osm_rm_clasificada') AS red_vial_osm_rm_clasificada,
  to_regclass('public.siniestro_tramo_rm_asignacion') AS siniestro_tramo_rm_asignacion,
  to_regclass('public.indice_features_tramo_ventana_rm') AS indice_features_tramo_ventana_rm,
  to_regclass('public.indice_features_tramo_ventana_rm_completo') AS indice_features_tramo_ventana_rm_completo,
  to_regclass('public.indice_tau_clase_ventana_rm') AS indice_tau_clase_ventana_rm,
  to_regclass('public.indice_parametros_normalizacion_rm') AS indice_parametros_normalizacion_rm,
  to_regclass('public.indice_entorno_tramo_rm') AS indice_entorno_tramo_rm,
  to_regclass('public.indice_tramo_ventana_rm') AS indice_tramo_ventana_rm;

\echo '=== 2) Conteos base ==='
SELECT 'siniestros_total' AS metrica, COUNT(*)::bigint AS valor FROM siniestros
UNION ALL
SELECT 'vias_total', COUNT(*)::bigint FROM red_vial_osm_rm
UNION ALL
SELECT 'vias_clasificadas', COUNT(*)::bigint FROM red_vial_osm_rm_clasificada
UNION ALL
SELECT 'asignaciones_nn', COUNT(*)::bigint FROM siniestro_tramo_rm_asignacion
UNION ALL
SELECT 'features_tramo_ventana_no_ceros', COUNT(*)::bigint FROM indice_features_tramo_ventana_rm
UNION ALL
SELECT 'features_tramo_ventana_completo', COUNT(*)::bigint FROM indice_features_tramo_ventana_rm_completo
UNION ALL
SELECT 'indice_final_tramo_ventana', COUNT(*)::bigint FROM indice_tramo_ventana_rm
ORDER BY 1;

\echo '=== 3) Cobertura asignacion 30m (RM 2022-2025) ==='
WITH t AS (
  SELECT COUNT(*)::bigint AS total
  FROM siniestros_rm_2022_2025_base
),
a AS (
  SELECT COUNT(*)::bigint AS asignados
  FROM siniestro_tramo_rm_asignados_30m
),
n AS (
  SELECT COUNT(*)::bigint AS no_asignados
  FROM siniestros_rm_no_asignados_30m
)
SELECT
  t.total,
  a.asignados,
  n.no_asignados,
  ROUND(100.0 * a.asignados / NULLIF(t.total, 0), 2) AS pct_asignados,
  ROUND(100.0 * n.no_asignados / NULLIF(t.total, 0), 2) AS pct_no_asignados
FROM t, a, n;

\echo '=== 4) Calidad indice final ==='
SELECT
  MIN(indice_0_1) AS min_indice,
  MAX(indice_0_1) AS max_indice,
  COUNT(*) FILTER (WHERE indice_0_1 IS NULL) AS null_indice,
  COUNT(*) FILTER (WHERE indice_0_1 < 0 OR indice_0_1 > 1) AS fuera_rango,
  COUNT(*) FILTER (WHERE e_norm IS NULL) AS null_e_norm
FROM indice_tramo_ventana_rm;

\echo '=== 5) Distribucion niveles ==='
SELECT nivel_4, COUNT(*)::bigint AS n
FROM indice_tramo_ventana_rm
GROUP BY nivel_4
ORDER BY n DESC;

\echo '=== 6) Ventanas temporales ==='
SELECT tipo_dia, franja_horaria, COUNT(*)::bigint AS n
FROM indice_tramo_ventana_rm
GROUP BY tipo_dia, franja_horaria
ORDER BY tipo_dia, franja_horaria;

\echo '=== 7) Resumen por clase (promedio y maximo) ==='
SELECT
  clase_via_preliminar,
  COUNT(*)::bigint AS tramos_ventana,
  ROUND(AVG(indice_0_1)::numeric, 4) AS indice_promedio,
  ROUND(MAX(indice_0_1)::numeric, 4) AS indice_maximo
FROM indice_tramo_ventana_rm
GROUP BY clase_via_preliminar
ORDER BY indice_promedio DESC;
