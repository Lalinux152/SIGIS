-- Paso 5.1 Fase 1: multiplicadores tau por clase y ventana
-- Formula base:
--   tau = (valor_ventana / horas_ventana) / (valor_total_clase / 168)
-- Se calculan dos versiones:
--   tau_s para severidad (H)
--   tau_n para frecuencia (F)

DROP TABLE IF EXISTS indice_tau_clase_ventana_rm;

CREATE TABLE indice_tau_clase_ventana_rm AS
WITH horas AS (
  SELECT *
  FROM (VALUES
    ('laboral'::text, '06_11'::text, 30::int),
    ('laboral'::text, '12_17'::text, 30::int),
    ('laboral'::text, '18_21'::text, 20::int),
    ('laboral'::text, '22_05'::text, 40::int),
    ('fin_semana'::text, '06_11'::text, 12::int),
    ('fin_semana'::text, '12_17'::text, 12::int),
    ('fin_semana'::text, '18_21'::text, 8::int),
    ('fin_semana'::text, '22_05'::text, 16::int)
  ) AS t(tipo_dia, franja_horaria, horas_semana)
),
agg AS (
  SELECT
    f.clase_via_preliminar,
    f.tipo_dia,
    f.franja_horaria,
    h.horas_semana,
    SUM(f.severidad_total)::float8 AS severidad_w,
    SUM(f.siniestros_n)::float8 AS siniestros_w
  FROM indice_features_tramo_ventana_rm f
  JOIN horas h
    ON h.tipo_dia = f.tipo_dia
   AND h.franja_horaria = f.franja_horaria
  GROUP BY f.clase_via_preliminar, f.tipo_dia, f.franja_horaria, h.horas_semana
),
agg_total AS (
  SELECT
    clase_via_preliminar,
    SUM(severidad_w)::float8 AS severidad_total_clase,
    SUM(siniestros_w)::float8 AS siniestros_total_clase
  FROM agg
  GROUP BY clase_via_preliminar
)
SELECT
  a.clase_via_preliminar,
  a.tipo_dia,
  a.franja_horaria,
  a.horas_semana,
  a.severidad_w,
  a.siniestros_w,
  t.severidad_total_clase,
  t.siniestros_total_clase,
  CASE
    WHEN a.horas_semana > 0 AND t.severidad_total_clase > 0
      THEN (a.severidad_w / a.horas_semana) / (t.severidad_total_clase / 168.0)
    ELSE 1.0
  END AS tau_s,
  CASE
    WHEN a.horas_semana > 0 AND t.siniestros_total_clase > 0
      THEN (a.siniestros_w / a.horas_semana) / (t.siniestros_total_clase / 168.0)
    ELSE 1.0
  END AS tau_n
FROM agg a
JOIN agg_total t
  ON t.clase_via_preliminar = a.clase_via_preliminar;

ALTER TABLE indice_tau_clase_ventana_rm
  ADD PRIMARY KEY (clase_via_preliminar, tipo_dia, franja_horaria);

CREATE INDEX indice_tau_clase_ventana_rm_clase_idx
  ON indice_tau_clase_ventana_rm (clase_via_preliminar);
