-- Paso 5.5 Fase 1: indice final 0-1 con componente E y niveles de riesgo

DROP TABLE IF EXISTS indice_tramo_ventana_rm;

CREATE TABLE indice_tramo_ventana_rm AS
WITH pesos AS (
  SELECT *
  FROM (VALUES
    ('urbana'::text, 0.40::float8, 0.20::float8, 0.20::float8, 0.20::float8),
    ('rural'::text, 0.50::float8, 0.15::float8, 0.10::float8, 0.25::float8),
    ('autopista'::text, 0.50::float8, 0.25::float8, 0.05::float8, 0.20::float8)
  ) AS t(clase_via_preliminar, alpha_h, alpha_f, alpha_v, alpha_e)
),
base AS (
  SELECT
    c.tramo_id,
    c.osm_way_id,
    c.highway,
    c.clase_via_preliminar,
    c.tipo_dia,
    c.franja_horaria,
    c.length_m,
    c.siniestros_n,
    c.severidad_total,
    c.proporcion_vulnerables,
    c.h_severidad_km_anio,
    c.f_frecuencia_km_anio,
    t.tau_s,
    t.tau_n,
    p.h_p01,
    p.h_p99,
    p.f_p01,
    p.f_p99,
    p.vu_p01,
    p.vu_p99,
    e.e_norm,
    w.alpha_h,
    w.alpha_f,
    w.alpha_v,
    w.alpha_e,
    LN(1 + c.h_severidad_km_anio * t.tau_s) AS h_log_tau,
    LN(1 + c.f_frecuencia_km_anio * t.tau_n) AS f_log_tau,
    LN(1 + c.proporcion_vulnerables) AS vu_log
  FROM indice_features_tramo_ventana_rm_completo c
  JOIN indice_tau_clase_ventana_rm t
    ON t.clase_via_preliminar = c.clase_via_preliminar
   AND t.tipo_dia = c.tipo_dia
   AND t.franja_horaria = c.franja_horaria
  JOIN indice_parametros_normalizacion_rm p
    ON p.clase_via_preliminar = c.clase_via_preliminar
  JOIN indice_entorno_tramo_rm e
    ON e.tramo_id = c.tramo_id
  JOIN pesos w
    ON w.clase_via_preliminar = c.clase_via_preliminar
),
norm AS (
  SELECT
    *,
    CASE
      WHEN h_p99 > h_p01 THEN LEAST(GREATEST((h_log_tau - h_p01) / NULLIF(h_p99 - h_p01, 0), 0.0), 1.0)
      ELSE 0.0
    END AS h_norm,
    CASE
      WHEN f_p99 > f_p01 THEN LEAST(GREATEST((f_log_tau - f_p01) / NULLIF(f_p99 - f_p01, 0), 0.0), 1.0)
      ELSE 0.0
    END AS f_norm,
    CASE
      WHEN vu_p99 > vu_p01 THEN LEAST(GREATEST((vu_log - vu_p01) / NULLIF(vu_p99 - vu_p01, 0), 0.0), 1.0)
      ELSE 0.0
    END AS vu_norm
  FROM base
),
score AS (
  SELECT
    *,
    (alpha_h * h_norm) + (alpha_f * f_norm) + (alpha_v * vu_norm) + (alpha_e * e_norm) AS indice_0_1
  FROM norm
),
ranked AS (
  SELECT
    s.*,
    percent_rank() OVER (
      PARTITION BY s.clase_via_preliminar
      ORDER BY s.indice_0_1
    ) AS pr_clase
  FROM score s
)
SELECT
  tramo_id,
  osm_way_id,
  highway,
  clase_via_preliminar,
  tipo_dia,
  franja_horaria,
  length_m,
  siniestros_n,
  severidad_total,
  proporcion_vulnerables,
  h_severidad_km_anio,
  f_frecuencia_km_anio,
  tau_s,
  tau_n,
  h_norm,
  f_norm,
  vu_norm,
  e_norm,
  alpha_h,
  alpha_f,
  alpha_v,
  alpha_e,
  indice_0_1,
  ROUND(100 * indice_0_1::numeric, 2) AS indice_0_100,
  pr_clase,
  CASE
    WHEN pr_clase >= 0.90 THEN 'muy_alto'
    WHEN pr_clase >= 0.75 THEN 'alto'
    WHEN pr_clase >= 0.50 THEN 'moderado'
    ELSE 'bajo'
  END AS nivel_4,
  CASE
    WHEN pr_clase >= 0.75 THEN 'alto'
    WHEN pr_clase >= 0.50 THEN 'medio'
    ELSE 'bajo'
  END AS nivel_3,
  'rm_2022_2025_v2_con_E'::text AS version_indice
FROM ranked;

ALTER TABLE indice_tramo_ventana_rm
  ADD PRIMARY KEY (tramo_id, tipo_dia, franja_horaria);

CREATE INDEX indice_tramo_ventana_rm_clase_idx
  ON indice_tramo_ventana_rm (clase_via_preliminar);
CREATE INDEX indice_tramo_ventana_rm_idx
  ON indice_tramo_ventana_rm (indice_0_1 DESC);
CREATE INDEX indice_tramo_ventana_rm_nivel4_idx
  ON indice_tramo_ventana_rm (nivel_4);
