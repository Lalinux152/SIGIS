-- Fase 3 (v4): dataset temporal con calendario completo (RM, 2020+)
--
-- Corrige el dataset de 018. En 018 solo existen los meses con siniestros, así que
-- LEAD toma el siguiente mes CON siniestros (no el mes calendario siguiente) y la
-- meta nunca vale 0. Aquí cada serie (tramo, tipo de día, franja) tiene todos los
-- meses del período, con 0 cuando no hubo siniestros, y la meta es el mes siguiente.
--
-- Series incluidas: las que tienen al menos un siniestro antes del año de evaluación
-- (el último año con datos), para no usar el período evaluado al elegir las series.
--
-- Mismas variables, ponderación y ventanas que 018. Requiere la tabla
-- siniestro_tramo_rm_asignacion_ml (creada por 018) e indice_entorno_tramo_rm.
-- No modifica las tablas de 018 ni indice_dinamico_tramo_mes_rm (v3).
--
-- El último mes con datos queda como fila de pronóstico: periodo_objetivo es el mes
-- siguiente y la meta (y_siniestros_next, y_severidad_next) es NULL. El entrenamiento
-- y la evaluación la excluyen (cargar_dataset filtra metas NULL); la usa
-- scripts/publicar_pronostico_fase3.py para predecir el mes que viene.

SET work_mem = '256MB';

DROP TABLE IF EXISTS fase3_tramo_mes_calendario_rm;

CREATE TABLE fase3_tramo_mes_calendario_rm AS
WITH limites AS (
  SELECT
    date_trunc('month', MIN(a.fecha))::date AS desde,
    date_trunc('month', MAX(a.fecha))::date AS hasta,
    date_trunc('year', MAX(a.fecha))::date AS inicio_eval
  FROM siniestro_tramo_rm_asignacion_ml a
  WHERE a.distancia_m <= 30
),
meses AS (
  SELECT generate_series(l.desde, l.hasta, interval '1 month')::date AS periodo
  FROM limites l
),
series_hist AS (
  SELECT DISTINCT a.tramo_id, a.tipo_dia, a.franja_horaria
  FROM siniestro_tramo_rm_asignacion_ml a
  CROSS JOIN limites l
  WHERE a.distancia_m <= 30
    AND a.fecha < l.inicio_eval
),
conteos AS (
  SELECT
    date_trunc('month', a.fecha)::date AS periodo,
    a.tramo_id,
    a.tipo_dia,
    a.franja_horaria,
    COUNT(*)::int AS siniestros_n,
    SUM(a.severidad_peso_a)::int AS severidad_total,
    SUM(a.vulnerables_n)::int AS vulnerables_total,
    SUM(a.total_lesionados)::int AS lesionados_total
  FROM siniestro_tramo_rm_asignacion_ml a
  WHERE a.distancia_m <= 30
  GROUP BY 1, 2, 3, 4
),
mensual AS (
  SELECT
    m.periodo,
    s.tramo_id,
    c.osm_way_id,
    c.highway,
    c.clase_via_preliminar,
    s.tipo_dia,
    s.franja_horaria,
    c.length_m,
    COALESCE(k.siniestros_n, 0) AS siniestros_n,
    COALESCE(k.severidad_total, 0) AS severidad_total,
    COALESCE(k.vulnerables_total, 0) AS vulnerables_total,
    COALESCE(k.lesionados_total, 0) AS lesionados_total
  FROM series_hist s
  CROSS JOIN meses m
  JOIN red_vial_osm_rm_clasificada c
    ON c.id = s.tramo_id
  LEFT JOIN conteos k
    ON k.periodo = m.periodo
   AND k.tramo_id = s.tramo_id
   AND k.tipo_dia = s.tipo_dia
   AND k.franja_horaria = s.franja_horaria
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
  COALESCE(l.periodo_objetivo, (l.periodo + interval '1 month')::date) AS periodo_objetivo,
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
  l.y_siniestros_next,
  l.y_severidad_next,
  'rm_2020_plus_ml_calendario_v4'::text AS version_dataset
FROM lagged l
LEFT JOIN indice_entorno_tramo_rm e
  ON e.tramo_id = l.tramo_id;

CREATE INDEX fase3_tramo_mes_cal_periodo_idx
  ON fase3_tramo_mes_calendario_rm (periodo, periodo_objetivo);
CREATE INDEX fase3_tramo_mes_cal_split_idx
  ON fase3_tramo_mes_calendario_rm (anio, tramo_id, tipo_dia, franja_horaria);

ANALYZE fase3_tramo_mes_calendario_rm;
