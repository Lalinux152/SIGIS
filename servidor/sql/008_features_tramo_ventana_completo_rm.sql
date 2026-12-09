-- Paso 4.1 Fase 1: matriz completa tramo x ventana (incluye ceros)
-- Usa la clasificacion de tramos y completa las 8 ventanas por tramo.

DROP VIEW IF EXISTS indice_features_tramo_ventana_rm_completo;

CREATE VIEW indice_features_tramo_ventana_rm_completo AS
WITH ventanas AS (
  SELECT *
  FROM (VALUES
    ('laboral'::text, '06_11'::text),
    ('laboral'::text, '12_17'::text),
    ('laboral'::text, '18_21'::text),
    ('laboral'::text, '22_05'::text),
    ('fin_semana'::text, '06_11'::text),
    ('fin_semana'::text, '12_17'::text),
    ('fin_semana'::text, '18_21'::text),
    ('fin_semana'::text, '22_05'::text)
  ) AS t(tipo_dia, franja_horaria)
)
SELECT
  t.id AS tramo_id,
  t.osm_way_id,
  t.highway,
  t.clase_via_preliminar,
  v.tipo_dia,
  v.franja_horaria,
  t.length_m,
  COALESCE(f.anios_observados, 4) AS anios_observados,
  COALESCE(f.siniestros_n, 0) AS siniestros_n,
  COALESCE(f.severidad_total, 0) AS severidad_total,
  COALESCE(f.fallecidos_total, 0) AS fallecidos_total,
  COALESCE(f.graves_total, 0) AS graves_total,
  COALESCE(f.menos_graves_total, 0) AS menos_graves_total,
  COALESCE(f.leves_total, 0) AS leves_total,
  COALESCE(f.lesionados_total, 0) AS lesionados_total,
  COALESCE(f.vulnerables_total, 0) AS vulnerables_total,
  COALESCE(f.proporcion_vulnerables, 0.0) AS proporcion_vulnerables,
  COALESCE(f.h_severidad_km_anio, 0.0) AS h_severidad_km_anio,
  COALESCE(f.f_frecuencia_km_anio, 0.0) AS f_frecuencia_km_anio
FROM red_vial_osm_rm_clasificada t
CROSS JOIN ventanas v
LEFT JOIN indice_features_tramo_ventana_rm f
  ON f.tramo_id = t.id
 AND f.tipo_dia = v.tipo_dia
 AND f.franja_horaria = v.franja_horaria;
