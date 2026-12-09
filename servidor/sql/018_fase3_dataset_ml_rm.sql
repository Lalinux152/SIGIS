-- Fase 3: dataset temporal para indice dinamico con ML (RM, 2020+)
-- Construye base por tramo/ventana/mes y target a mes siguiente.

CREATE OR REPLACE VIEW siniestros_rm_ml_base AS
SELECT
  s.fid,
  s.anio,
  s.fecha,
  s.region,
  s.comuna,
  s.hora_aprox,
  s.fallecidos,
  s.graves,
  s.menos_graves,
  s.leves,
  s.total_lesionados,
  s.atropello,
  s.bicicleta,
  s.motocicleta,
  s.latitud,
  s.longitud,
  s.geom,
  CASE
    WHEN EXTRACT(ISODOW FROM s.fecha)::int BETWEEN 1 AND 5 THEN 'laboral'
    ELSE 'fin_semana'
  END AS tipo_dia,
  CASE
    WHEN s.hora_aprox BETWEEN 6 AND 11 THEN '06_11'
    WHEN s.hora_aprox BETWEEN 12 AND 17 THEN '12_17'
    WHEN s.hora_aprox BETWEEN 18 AND 21 THEN '18_21'
    ELSE '22_05'
  END AS franja_horaria,
  (
    10 * COALESCE(s.fallecidos, 0)
    + 5 * COALESCE(s.graves, 0)
    + 3 * COALESCE(s.menos_graves, 0)
    + COALESCE(s.leves, 0)
  )::int AS severidad_peso_a,
  COALESCE(s.atropello, 0) + COALESCE(s.bicicleta, 0) + COALESCE(s.motocicleta, 0) AS vulnerables_n
FROM public.siniestros s
WHERE s.region ILIKE '%metropolitana%'
  AND s.anio >= 2020
  AND s.anio <= (SELECT MAX(anio) FROM public.siniestros)
  AND s.geom IS NOT NULL;

COMMENT ON VIEW siniestros_rm_ml_base IS
  'Base RM 2020+ para Fase 3; incluye ventanas horarias y severidad ponderada A.';

DROP TABLE IF EXISTS siniestro_tramo_rm_asignacion_ml;

CREATE TABLE siniestro_tramo_rm_asignacion_ml AS
SELECT
  s.fid,
  s.anio,
  s.fecha,
  s.tipo_dia,
  s.franja_horaria,
  s.severidad_peso_a,
  s.vulnerables_n,
  COALESCE(s.total_lesionados, 0) AS total_lesionados,
  t.id AS tramo_id,
  t.osm_way_id,
  t.highway,
  t.clase_via_preliminar,
  t.length_m,
  ST_Distance(s.geom::geography, t.geom::geography) AS distancia_m
FROM siniestros_rm_ml_base s
CROSS JOIN LATERAL (
  SELECT
    c.id,
    c.osm_way_id,
    c.highway,
    c.clase_via_preliminar,
    c.length_m,
    c.geom
  FROM red_vial_osm_rm_clasificada c
  ORDER BY c.geom <-> s.geom
  LIMIT 1
) t;

ALTER TABLE siniestro_tramo_rm_asignacion_ml
  ADD PRIMARY KEY (fid);

CREATE INDEX siniestro_tramo_rm_asig_ml_tramo_idx
  ON siniestro_tramo_rm_asignacion_ml (tramo_id);
CREATE INDEX siniestro_tramo_rm_asig_ml_fecha_idx
  ON siniestro_tramo_rm_asignacion_ml (fecha);
CREATE INDEX siniestro_tramo_rm_asig_ml_clase_idx
  ON siniestro_tramo_rm_asignacion_ml (clase_via_preliminar);

DROP TABLE IF EXISTS fase3_tramo_mes_dataset_rm;

CREATE TABLE fase3_tramo_mes_dataset_rm AS
WITH mensual AS (
  SELECT
    date_trunc('month', a.fecha)::date AS periodo,
    a.tramo_id,
    a.osm_way_id,
    a.highway,
    a.clase_via_preliminar,
    a.tipo_dia,
    a.franja_horaria,
    a.length_m,
    COUNT(*)::int AS siniestros_n,
    SUM(a.severidad_peso_a)::int AS severidad_total,
    SUM(a.vulnerables_n)::int AS vulnerables_total,
    SUM(a.total_lesionados)::int AS lesionados_total
  FROM siniestro_tramo_rm_asignacion_ml a
  WHERE a.distancia_m <= 30
  GROUP BY
    date_trunc('month', a.fecha)::date,
    a.tramo_id,
    a.osm_way_id,
    a.highway,
    a.clase_via_preliminar,
    a.tipo_dia,
    a.franja_horaria,
    a.length_m
),
series AS (
  SELECT
    m.*,
    EXTRACT(YEAR FROM m.periodo)::int AS anio,
    EXTRACT(MONTH FROM m.periodo)::int AS mes,
    CASE
      WHEN m.lesionados_total > 0 THEN m.vulnerables_total::float8 / m.lesionados_total
      ELSE 0.0
    END AS proporcion_vulnerables,
    CASE
      WHEN m.length_m > 0 THEN m.severidad_total::float8 / (m.length_m / 1000.0)
      ELSE 0.0
    END AS h_severidad_km,
    CASE
      WHEN m.length_m > 0 THEN m.siniestros_n::float8 / (m.length_m / 1000.0)
      ELSE 0.0
    END AS f_frecuencia_km
  FROM mensual m
),
lagged AS (
  SELECT
    s.*,
    LAG(s.periodo, 1) OVER w AS periodo_prev,
    LAG(s.siniestros_n, 1) OVER w AS lag1_siniestros,
    LAG(s.siniestros_n, 3) OVER w AS lag3_siniestros,
    LAG(s.severidad_total, 1) OVER w AS lag1_severidad,
    AVG(s.siniestros_n::float8) OVER (
      PARTITION BY s.tramo_id, s.tipo_dia, s.franja_horaria
      ORDER BY s.periodo
      ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ) AS roll3_siniestros,
    AVG(s.severidad_total::float8) OVER (
      PARTITION BY s.tramo_id, s.tipo_dia, s.franja_horaria
      ORDER BY s.periodo
      ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ) AS roll3_severidad,
    LEAD(s.periodo, 1) OVER w AS periodo_objetivo,
    LEAD(s.siniestros_n, 1) OVER w AS y_siniestros_next,
    LEAD(s.severidad_total, 1) OVER w AS y_severidad_next
  FROM series s
  WINDOW w AS (
    PARTITION BY s.tramo_id, s.tipo_dia, s.franja_horaria
    ORDER BY s.periodo
  )
)
SELECT
  l.periodo,
  l.periodo_objetivo,
  l.anio,
  l.mes,
  l.tramo_id,
  l.osm_way_id,
  l.highway,
  l.clase_via_preliminar,
  l.tipo_dia,
  l.franja_horaria,
  l.length_m,
  l.siniestros_n,
  l.severidad_total,
  l.vulnerables_total,
  l.lesionados_total,
  l.proporcion_vulnerables,
  l.h_severidad_km,
  l.f_frecuencia_km,
  COALESCE(l.lag1_siniestros, 0) AS lag1_siniestros,
  COALESCE(l.lag3_siniestros, 0) AS lag3_siniestros,
  COALESCE(l.lag1_severidad, 0) AS lag1_severidad,
  COALESCE(l.roll3_siniestros, 0.0) AS roll3_siniestros,
  COALESCE(l.roll3_severidad, 0.0) AS roll3_severidad,
  CASE
    WHEN EXTRACT(YEAR FROM l.periodo)::int IN (2020, 2021) THEN 1
    ELSE 0
  END AS periodo_pandemia,
  CASE
    WHEN l.periodo_prev IS NULL THEN NULL
    ELSE ((EXTRACT(YEAR FROM l.periodo)::int - EXTRACT(YEAR FROM l.periodo_prev)::int) * 12)
         + (EXTRACT(MONTH FROM l.periodo)::int - EXTRACT(MONTH FROM l.periodo_prev)::int)
  END AS gap_meses,
  COALESCE(e.e_norm, 0.0) AS e_norm,
  COALESCE(l.y_siniestros_next, 0) AS y_siniestros_next,
  COALESCE(l.y_severidad_next, 0) AS y_severidad_next,
  'rm_2020_plus_ml_v2'::text AS version_dataset
FROM lagged l
LEFT JOIN indice_entorno_tramo_rm e
  ON e.tramo_id = l.tramo_id
WHERE l.periodo_objetivo IS NOT NULL;

CREATE INDEX fase3_tramo_mes_dataset_periodo_idx
  ON fase3_tramo_mes_dataset_rm (periodo, periodo_objetivo);
CREATE INDEX fase3_tramo_mes_dataset_split_idx
  ON fase3_tramo_mes_dataset_rm (anio, tramo_id, tipo_dia, franja_horaria);
CREATE INDEX fase3_tramo_mes_dataset_target_idx
  ON fase3_tramo_mes_dataset_rm (y_siniestros_next);

ANALYZE fase3_tramo_mes_dataset_rm;
