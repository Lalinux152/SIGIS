-- Paso 4 Fase 1: features por tramo y ventana (RM 2022-2025)
-- Insumo: siniestro_tramo_rm_asignados_30m + red_vial_osm_rm_clasificada.

DROP TABLE IF EXISTS indice_features_tramo_ventana_rm;

CREATE TABLE indice_features_tramo_ventana_rm AS
WITH base AS (
  SELECT
    a.fid,
    a.tramo_id,
    a.anio,
    a.tipo_dia,
    a.franja_horaria,
    a.clase_via_preliminar,
    a.severidad_peso_a,
    COALESCE(s.fallecidos, 0) AS fallecidos,
    COALESCE(s.graves, 0) AS graves,
    COALESCE(s.menos_graves, 0) AS menos_graves,
    COALESCE(s.leves, 0) AS leves,
    COALESCE(s.atropello, 0) AS atropello,
    COALESCE(s.bicicleta, 0) AS bicicleta,
    COALESCE(s.motocicleta, 0) AS motocicleta,
    COALESCE(s.total_lesionados, 0) AS total_lesionados
  FROM siniestro_tramo_rm_asignados_30m a
  JOIN siniestros_rm_2022_2025_base s
    ON s.fid = a.fid
),
agg AS (
  SELECT
    tramo_id,
    clase_via_preliminar,
    tipo_dia,
    franja_horaria,
    COUNT(*)::int AS siniestros_n,
    COUNT(DISTINCT anio)::int AS anios_observados,
    SUM(severidad_peso_a)::int AS severidad_total,
    SUM(fallecidos)::int AS fallecidos_total,
    SUM(graves)::int AS graves_total,
    SUM(menos_graves)::int AS menos_graves_total,
    SUM(leves)::int AS leves_total,
    SUM(total_lesionados)::int AS lesionados_total,
    SUM(atropello + bicicleta + motocicleta)::int AS vulnerables_total
  FROM base
  GROUP BY tramo_id, clase_via_preliminar, tipo_dia, franja_horaria
)
SELECT
  a.tramo_id,
  t.osm_way_id,
  t.highway,
  a.clase_via_preliminar,
  a.tipo_dia,
  a.franja_horaria,
  t.length_m,
  a.anios_observados,
  a.siniestros_n,
  a.severidad_total,
  a.fallecidos_total,
  a.graves_total,
  a.menos_graves_total,
  a.leves_total,
  a.lesionados_total,
  a.vulnerables_total,
  CASE
    WHEN a.lesionados_total > 0 THEN a.vulnerables_total::float8 / a.lesionados_total
    ELSE 0.0
  END AS proporcion_vulnerables,
  -- H: severidad por km-anio
  CASE
    WHEN t.length_m > 0 AND a.anios_observados > 0
      THEN a.severidad_total::float8 / ((t.length_m / 1000.0) * a.anios_observados)
    ELSE NULL
  END AS h_severidad_km_anio,
  -- F: frecuencia de siniestros por km-anio
  CASE
    WHEN t.length_m > 0 AND a.anios_observados > 0
      THEN a.siniestros_n::float8 / ((t.length_m / 1000.0) * a.anios_observados)
    ELSE NULL
  END AS f_frecuencia_km_anio
FROM agg a
JOIN red_vial_osm_rm_clasificada t
  ON t.id = a.tramo_id;

ALTER TABLE indice_features_tramo_ventana_rm
  ADD PRIMARY KEY (tramo_id, tipo_dia, franja_horaria);

CREATE INDEX indice_features_tramo_ventana_rm_clase_idx
  ON indice_features_tramo_ventana_rm (clase_via_preliminar);
CREATE INDEX indice_features_tramo_ventana_rm_hw_idx
  ON indice_features_tramo_ventana_rm (highway);

ANALYZE indice_features_tramo_ventana_rm;
