-- Paso 5.2 Fase 1: parametros congelados de normalizacion por clase
-- Se usa transformacion log1p y percentiles p01/p99 por clase.

DROP TABLE IF EXISTS indice_parametros_normalizacion_rm;

CREATE TABLE indice_parametros_normalizacion_rm AS
WITH base AS (
  SELECT
    clase_via_preliminar,
    LN(1 + h_severidad_km_anio) AS h_log,
    LN(1 + f_frecuencia_km_anio) AS f_log,
    LN(1 + proporcion_vulnerables) AS vu_log,
    h_severidad_km_anio,
    f_frecuencia_km_anio,
    proporcion_vulnerables
  FROM indice_features_tramo_ventana_rm_completo
),
h AS (
  SELECT
    clase_via_preliminar,
    percentile_disc(0.01) WITHIN GROUP (ORDER BY h_log) AS h_p01,
    percentile_disc(0.99) WITHIN GROUP (ORDER BY h_log) AS h_p99
  FROM base
  WHERE h_severidad_km_anio > 0
  GROUP BY clase_via_preliminar
),
f AS (
  SELECT
    clase_via_preliminar,
    percentile_disc(0.01) WITHIN GROUP (ORDER BY f_log) AS f_p01,
    percentile_disc(0.99) WITHIN GROUP (ORDER BY f_log) AS f_p99
  FROM base
  WHERE f_frecuencia_km_anio > 0
  GROUP BY clase_via_preliminar
),
vu AS (
  SELECT
    clase_via_preliminar,
    percentile_disc(0.01) WITHIN GROUP (ORDER BY vu_log) AS vu_p01,
    percentile_disc(0.99) WITHIN GROUP (ORDER BY vu_log) AS vu_p99
  FROM base
  WHERE proporcion_vulnerables > 0
  GROUP BY clase_via_preliminar
)
SELECT
  h.clase_via_preliminar,
  h.h_p01,
  h.h_p99,
  f.f_p01,
  f.f_p99,
  vu.vu_p01,
  vu.vu_p99,
  now() AS generado_en,
  'rm_2022_2025_v1'::text AS version_parametros
FROM h
JOIN f USING (clase_via_preliminar)
JOIN vu USING (clase_via_preliminar);

ALTER TABLE indice_parametros_normalizacion_rm
  ADD PRIMARY KEY (clase_via_preliminar);
