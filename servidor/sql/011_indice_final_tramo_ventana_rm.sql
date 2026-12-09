-- Paso 5.3 Fase 1: indice final 0-1 por tramo y ventana
-- Version provisional: sin componente E (entorno) aun.
-- Se renormalizan pesos H/F/V para sumar 1 sin E.

DROP TABLE IF EXISTS indice_tramo_ventana_rm;

CREATE TABLE indice_tramo_ventana_rm AS
WITH pesos AS (
  SELECT *
  FROM (VALUES
    -- sin E: normalizacion de pesos originales H/F/V
    ('urbana'::text, 0.50::float8, 0.25::float8, 0.25::float8),
    ('rural'::text, 0.6666667::float8, 0.20::float8, 0.1333333::float8),
    ('autopista'::text, 0.625::float8, 0.3125::float8, 0.0625::float8)
  ) AS t(clase_via_preliminar, alpha_h, alpha_f, alpha_v)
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
    w.alpha_h,
    w.alpha_f,
    w.alpha_v,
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
  JOIN pesos w
    ON w.clase_via_preliminar = c.clase_via_preliminar
),
norm AS (
  SELECT
    *,
    -- Winsorizacion implicita por recorte en p01/p99 y min-max en [0,1]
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
  alpha_h,
  alpha_f,
  alpha_v,
  (alpha_h * h_norm) + (alpha_f * f_norm) + (alpha_v * vu_norm) AS indice_0_1,
  ROUND(100 * ((alpha_h * h_norm) + (alpha_f * f_norm) + (alpha_v * vu_norm))::numeric, 2) AS indice_0_100,
  'rm_2022_2025_v1_sin_E'::text AS version_indice
FROM norm;

ALTER TABLE indice_tramo_ventana_rm
  ADD PRIMARY KEY (tramo_id, tipo_dia, franja_horaria);

CREATE INDEX indice_tramo_ventana_rm_clase_idx
  ON indice_tramo_ventana_rm (clase_via_preliminar);
CREATE INDEX indice_tramo_ventana_rm_idx
  ON indice_tramo_ventana_rm (indice_0_1 DESC);

ANALYZE indice_tramo_ventana_rm;
