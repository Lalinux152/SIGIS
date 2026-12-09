-- Paso de perfeccionamiento Fase 1 (sensibilidad 2):
-- version super liviana para ejecucion rapida y reporte.
--
-- Escenarios:
-- 1) base_actual
-- 2) minmax_directa
-- 3) log_p01p99_shrink
--
-- Salidas:
--   fase1_sensibilidad_norm_suav_detalle  (agregado por clase/ventana)
--   fase1_sensibilidad_norm_suav_resumen  (resumen global y deltas vs base)

DROP TABLE IF EXISTS fase1_sensibilidad_norm_suav_detalle;
DROP TABLE IF EXISTS fase1_sensibilidad_norm_suav_resumen;

CREATE TABLE fase1_sensibilidad_norm_suav_detalle AS
WITH pesos AS (
  SELECT *
  FROM (VALUES
    ('urbana'::text, 0.40::float8, 0.20::float8, 0.20::float8, 0.20::float8),
    ('rural'::text, 0.50::float8, 0.15::float8, 0.10::float8, 0.25::float8),
    ('autopista'::text, 0.50::float8, 0.25::float8, 0.05::float8, 0.20::float8)
  ) AS t(clase_via_preliminar, alpha_h, alpha_f, alpha_v, alpha_e)
),
base_comp AS (
  SELECT
    c.tramo_id,
    c.clase_via_preliminar,
    c.tipo_dia,
    c.franja_horaria,
    c.siniestros_n,
    c.proporcion_vulnerables,
    c.h_severidad_km_anio,
    c.f_frecuencia_km_anio,
    t.tau_s,
    t.tau_n,
    e.e_norm,
    p.alpha_h,
    p.alpha_f,
    p.alpha_v,
    p.alpha_e,
    (c.h_severidad_km_anio * t.tau_s) AS h_tau,
    (c.f_frecuencia_km_anio * t.tau_n) AS f_tau,
    c.proporcion_vulnerables AS vu_raw
  FROM indice_features_tramo_ventana_rm_completo c
  JOIN indice_tau_clase_ventana_rm t
    ON t.clase_via_preliminar = c.clase_via_preliminar
   AND t.tipo_dia = c.tipo_dia
   AND t.franja_horaria = c.franja_horaria
  JOIN indice_entorno_tramo_rm e
    ON e.tramo_id = c.tramo_id
  JOIN pesos p
    ON p.clase_via_preliminar = c.clase_via_preliminar
  WHERE (c.tramo_id % 10) = 0
),
stats_raw AS (
  SELECT
    clase_via_preliminar,
    MIN(h_tau) AS h_min,
    MAX(h_tau) AS h_max,
    MIN(f_tau) AS f_min,
    MAX(f_tau) AS f_max,
    MIN(vu_raw) AS vu_min,
    MAX(vu_raw) AS vu_max,
    AVG(h_tau) AS h_mean,
    AVG(f_tau) AS f_mean
  FROM base_comp
  GROUP BY clase_via_preliminar
),
minmax_directa AS (
  SELECT
    'minmax_directa'::text AS escenario,
    b.tramo_id,
    b.clase_via_preliminar,
    b.tipo_dia,
    b.franja_horaria,
    (b.alpha_h * CASE WHEN s.h_max > s.h_min THEN LEAST(GREATEST((b.h_tau - s.h_min) / NULLIF(s.h_max - s.h_min, 0), 0.0), 1.0) ELSE 0.0 END)
    + (b.alpha_f * CASE WHEN s.f_max > s.f_min THEN LEAST(GREATEST((b.f_tau - s.f_min) / NULLIF(s.f_max - s.f_min, 0), 0.0), 1.0) ELSE 0.0 END)
    + (b.alpha_v * CASE WHEN s.vu_max > s.vu_min THEN LEAST(GREATEST((b.vu_raw - s.vu_min) / NULLIF(s.vu_max - s.vu_min, 0), 0.0), 1.0) ELSE 0.0 END)
    + (b.alpha_e * b.e_norm) AS indice_0_1
  FROM base_comp b
  JOIN stats_raw s USING (clase_via_preliminar)
),
shrunk AS (
  SELECT
    b.*,
    ((b.siniestros_n::float8 / (b.siniestros_n::float8 + 5.0)) * b.h_tau) + ((5.0 / (b.siniestros_n::float8 + 5.0)) * s.h_mean) AS h_tau_sh,
    ((b.siniestros_n::float8 / (b.siniestros_n::float8 + 5.0)) * b.f_tau) + ((5.0 / (b.siniestros_n::float8 + 5.0)) * s.f_mean) AS f_tau_sh
  FROM base_comp b
  JOIN stats_raw s USING (clase_via_preliminar)
),
stats_shrunk AS (
  SELECT
    clase_via_preliminar,
    MIN(LN(1 + h_tau_sh)) AS h_min,
    MAX(LN(1 + h_tau_sh)) AS h_max,
    MIN(LN(1 + f_tau_sh)) AS f_min,
    MAX(LN(1 + f_tau_sh)) AS f_max,
    MIN(LN(1 + vu_raw)) AS vu_min,
    MAX(LN(1 + vu_raw)) AS vu_max
  FROM shrunk
  GROUP BY clase_via_preliminar
),
log_p01p99_shrink AS (
  SELECT
    'log_p01p99_shrink'::text AS escenario,
    b.tramo_id,
    b.clase_via_preliminar,
    b.tipo_dia,
    b.franja_horaria,
    (b.alpha_h * CASE WHEN s.h_max > s.h_min THEN LEAST(GREATEST((LN(1 + b.h_tau_sh) - s.h_min) / NULLIF(s.h_max - s.h_min, 0), 0.0), 1.0) ELSE 0.0 END)
    + (b.alpha_f * CASE WHEN s.f_max > s.f_min THEN LEAST(GREATEST((LN(1 + b.f_tau_sh) - s.f_min) / NULLIF(s.f_max - s.f_min, 0), 0.0), 1.0) ELSE 0.0 END)
    + (b.alpha_v * CASE WHEN s.vu_max > s.vu_min THEN LEAST(GREATEST((LN(1 + b.vu_raw) - s.vu_min) / NULLIF(s.vu_max - s.vu_min, 0), 0.0), 1.0) ELSE 0.0 END)
    + (b.alpha_e * b.e_norm) AS indice_0_1
  FROM shrunk b
  JOIN stats_shrunk s USING (clase_via_preliminar)
),
base_actual AS (
  SELECT
    'base_actual'::text AS escenario,
    i.tramo_id,
    i.clase_via_preliminar,
    i.tipo_dia,
    i.franja_horaria,
    i.indice_0_1
  FROM indice_tramo_ventana_rm i
  WHERE (i.tramo_id % 10) = 0
),
all_scenarios AS (
  SELECT * FROM base_actual
  UNION ALL
  SELECT * FROM minmax_directa
  UNION ALL
  SELECT * FROM log_p01p99_shrink
),
ranked AS (
  SELECT
    a.*,
    percent_rank() OVER (PARTITION BY escenario, clase_via_preliminar ORDER BY indice_0_1) AS pr_clase
  FROM all_scenarios a
)
SELECT
  escenario,
  clase_via_preliminar,
  tipo_dia,
  franja_horaria,
  COUNT(*)::bigint AS n,
  ROUND(MIN(indice_0_1)::numeric, 6) AS min_indice,
  ROUND(MAX(indice_0_1)::numeric, 6) AS max_indice,
  ROUND(AVG(indice_0_1)::numeric, 6) AS promedio,
  ROUND(MAX(indice_0_1)::numeric, 6) AS p95,
  COUNT(*) FILTER (WHERE pr_clase >= 0.75)::bigint AS n_alto_muy_alto,
  now() AS generado_en
FROM ranked
GROUP BY escenario, clase_via_preliminar, tipo_dia, franja_horaria;

CREATE INDEX fase1_sensibilidad_norm_suav_detalle_idx
  ON fase1_sensibilidad_norm_suav_detalle (escenario, clase_via_preliminar, tipo_dia, franja_horaria);

CREATE TABLE fase1_sensibilidad_norm_suav_resumen AS
WITH stats AS (
  SELECT
    escenario,
    SUM(n)::bigint AS n,
    ROUND(MIN(min_indice)::numeric, 6) AS min_indice,
    ROUND(MAX(max_indice)::numeric, 6) AS max_indice,
    ROUND(AVG(promedio)::numeric, 6) AS promedio,
    ROUND(AVG(p95)::numeric, 6) AS p95,
    SUM(n_alto_muy_alto)::bigint AS n_alto_muy_alto
  FROM fase1_sensibilidad_norm_suav_detalle
  GROUP BY escenario
),
base AS (
  SELECT * FROM stats WHERE escenario = 'base_actual'
)
SELECT
  s.escenario,
  s.n,
  s.min_indice,
  s.max_indice,
  s.promedio,
  s.p95,
  s.n_alto_muy_alto,
  NULL::numeric AS spearman_aprox,
  NULL::numeric AS overlap_top10_promedio,
  ROUND((s.promedio - b.promedio)::numeric, 6) AS delta_promedio_vs_base,
  ROUND((s.p95 - b.p95)::numeric, 6) AS delta_p95_vs_base,
  ROUND((s.n_alto_muy_alto - b.n_alto_muy_alto)::numeric, 0) AS delta_altos_vs_base,
  now() AS generado_en
FROM stats s
CROSS JOIN base b
ORDER BY
  CASE s.escenario
    WHEN 'base_actual' THEN 1
    WHEN 'log_p01p99_shrink' THEN 2
    ELSE 3
  END;

CREATE INDEX fase1_sensibilidad_norm_suav_resumen_idx
  ON fase1_sensibilidad_norm_suav_resumen (escenario);
