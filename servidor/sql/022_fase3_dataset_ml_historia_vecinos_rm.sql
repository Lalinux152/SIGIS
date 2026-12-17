-- Fase 3 (v5): calendario completo de 021 + historia larga + tramos vecinos (RM, 2020+)
--
-- Mismas filas que fase3_tramo_mes_calendario_rm (v4): mismas series, meses y meta.
-- Agrega variables que v4 no tenía, porque solo veía los últimos 3 meses de la serie.
-- En la comparación sobre 2025, ordenar las series por su total histórico capturaba
-- más siniestros que el modelo v4 (scripts/comparar_modelos_fase3.py).
--
-- Variables nuevas (todas usan meses <= periodo; la meta es el mes siguiente):
--   roll6_siniestros, roll12_siniestros, roll12_severidad   promedios de la serie
--   hist_siniestros, hist_severidad                         acumulados desde el inicio
--   hist_tasa_mes                                           hist_siniestros / meses observados
--   meses_desde_ultimo                                      NULL si la serie aún no tiene siniestros
--   tramo_roll12, tramo_hist                                el tramo en todas sus ventanas
--   vec_n                                                   tramos a <= 50 m
--   vec_roll12, vec_hist                                    vecinos, misma ventana
--   vec_tramo_roll12, vec_tramo_hist                        vecinos, todas las ventanas
--
-- Requiere 021 (fase3_tramo_mes_calendario_rm) y siniestro_tramo_rm_asignacion_ml (018).
-- No modifica tablas de v3 ni de v4.

SET work_mem = '256MB';

-- Vecinos: tramos de la red a <= 50 m de cada tramo del dataset (sin contarse a sí mismo).
-- Prefiltro en grados con índice GiST (0.0007° ≈ 65-78 m en la RM) y distancia real en metros.
DROP TABLE IF EXISTS fase3_vecinos_tramo_rm;
CREATE TABLE fase3_vecinos_tramo_rm AS
WITH tramos AS (
  SELECT DISTINCT tramo_id FROM fase3_tramo_mes_calendario_rm
)
SELECT t.tramo_id, v.id AS vecino_id
FROM tramos t
JOIN red_vial_osm_rm_clasificada a ON a.id = t.tramo_id
JOIN red_vial_osm_rm_clasificada v
  ON v.id <> a.id
 AND ST_DWithin(a.geom, v.geom, 0.0007)
 AND ST_DWithin(a.geom::geography, v.geom::geography, 50);

CREATE INDEX fase3_vecinos_tramo_idx ON fase3_vecinos_tramo_rm (tramo_id);
CREATE INDEX fase3_vecinos_vecino_idx ON fase3_vecinos_tramo_rm (vecino_id);
ANALYZE fase3_vecinos_tramo_rm;

-- La vista de v6 (023) lee esta tabla: se quita aquí y 023 la vuelve a crear.
DROP VIEW IF EXISTS fase3_tramo_mes_calendario_v6_rm;
DROP TABLE IF EXISTS fase3_tramo_mes_calendario_v5_rm;

CREATE TABLE fase3_tramo_mes_calendario_v5_rm AS
WITH conteos AS (
  SELECT
    date_trunc('month', a.fecha)::date AS periodo,
    a.tramo_id,
    a.tipo_dia,
    a.franja_horaria,
    COUNT(*)::int AS n
  FROM siniestro_tramo_rm_asignacion_ml a
  WHERE a.distancia_m <= 30
  GROUP BY 1, 2, 3, 4
),
tramo_mes AS (
  SELECT periodo, tramo_id, SUM(n)::int AS n
  FROM conteos
  GROUP BY 1, 2
),
vec_mes AS (
  SELECT v.tramo_id, c.tipo_dia, c.franja_horaria, c.periodo, SUM(c.n)::int AS n
  FROM fase3_vecinos_tramo_rm v
  JOIN conteos c ON c.tramo_id = v.vecino_id
  GROUP BY 1, 2, 3, 4
),
vec_tramo_mes AS (
  SELECT tramo_id, periodo, SUM(n)::int AS n
  FROM vec_mes
  GROUP BY 1, 2
),
vec_n AS (
  SELECT tramo_id, COUNT(*)::int AS n
  FROM fase3_vecinos_tramo_rm
  GROUP BY 1
),
base AS (
  SELECT
    d.*,
    COALESCE(tm.n, 0) AS tramo_mes_n,
    COALESCE(vm.n, 0) AS vec_mes_n,
    COALESCE(vtm.n, 0) AS vec_tramo_mes_n,
    COALESCE(vn.n, 0) AS vec_n
  FROM fase3_tramo_mes_calendario_rm d
  LEFT JOIN tramo_mes tm
    ON tm.tramo_id = d.tramo_id AND tm.periodo = d.periodo
  LEFT JOIN vec_mes vm
    ON vm.tramo_id = d.tramo_id AND vm.tipo_dia = d.tipo_dia
   AND vm.franja_horaria = d.franja_horaria AND vm.periodo = d.periodo
  LEFT JOIN vec_tramo_mes vtm
    ON vtm.tramo_id = d.tramo_id AND vtm.periodo = d.periodo
  LEFT JOIN vec_n vn
    ON vn.tramo_id = d.tramo_id
),
ventanas AS (
  SELECT
    b.*,
    AVG(b.siniestros_n::float8) OVER w6 AS roll6_siniestros,
    AVG(b.siniestros_n::float8) OVER w12 AS roll12_siniestros,
    AVG(b.severidad_total::float8) OVER w12 AS roll12_severidad,
    SUM(b.siniestros_n) OVER wacc AS hist_siniestros,
    SUM(b.severidad_total) OVER wacc AS hist_severidad,
    ROW_NUMBER() OVER wacc AS meses_obs,
    MAX(CASE WHEN b.siniestros_n > 0 THEN b.periodo END) OVER wacc AS ultimo_con_siniestro,
    SUM(b.tramo_mes_n) OVER w12 AS tramo_roll12,
    SUM(b.tramo_mes_n) OVER wacc AS tramo_hist,
    SUM(b.vec_mes_n) OVER w12 AS vec_roll12,
    SUM(b.vec_mes_n) OVER wacc AS vec_hist,
    SUM(b.vec_tramo_mes_n) OVER w12 AS vec_tramo_roll12,
    SUM(b.vec_tramo_mes_n) OVER wacc AS vec_tramo_hist
  FROM base b
  WINDOW
    w6 AS (PARTITION BY b.tramo_id, b.tipo_dia, b.franja_horaria ORDER BY b.periodo
           ROWS BETWEEN 5 PRECEDING AND CURRENT ROW),
    w12 AS (PARTITION BY b.tramo_id, b.tipo_dia, b.franja_horaria ORDER BY b.periodo
            ROWS BETWEEN 11 PRECEDING AND CURRENT ROW),
    wacc AS (PARTITION BY b.tramo_id, b.tipo_dia, b.franja_horaria ORDER BY b.periodo
             ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
)
SELECT
  v.periodo, v.periodo_objetivo, v.anio, v.mes, v.tramo_id, v.osm_way_id, v.highway,
  v.clase_via_preliminar, v.tipo_dia, v.franja_horaria, v.length_m, v.siniestros_n,
  v.severidad_total, v.vulnerables_total, v.lesionados_total, v.proporcion_vulnerables,
  v.h_severidad_km, v.f_frecuencia_km, v.lag1_siniestros, v.lag3_siniestros,
  v.lag1_severidad, v.roll3_siniestros, v.roll3_severidad, v.periodo_pandemia,
  v.gap_meses, v.e_norm,
  v.roll6_siniestros,
  v.roll12_siniestros,
  v.roll12_severidad,
  v.hist_siniestros::float8 AS hist_siniestros,
  v.hist_severidad::float8 AS hist_severidad,
  v.hist_siniestros::float8 / v.meses_obs AS hist_tasa_mes,
  CASE
    WHEN v.ultimo_con_siniestro IS NULL THEN NULL
    ELSE ((EXTRACT(YEAR FROM v.periodo)::int - EXTRACT(YEAR FROM v.ultimo_con_siniestro)::int) * 12
          + (EXTRACT(MONTH FROM v.periodo)::int - EXTRACT(MONTH FROM v.ultimo_con_siniestro)::int))::float8
  END AS meses_desde_ultimo,
  v.tramo_roll12::float8 AS tramo_roll12,
  v.tramo_hist::float8 AS tramo_hist,
  v.vec_n::float8 AS vec_n,
  v.vec_roll12::float8 AS vec_roll12,
  v.vec_hist::float8 AS vec_hist,
  v.vec_tramo_roll12::float8 AS vec_tramo_roll12,
  v.vec_tramo_hist::float8 AS vec_tramo_hist,
  v.y_siniestros_next,
  v.y_severidad_next,
  'rm_2020_plus_ml_historia_vecinos_v5'::text AS version_dataset
FROM ventanas v;

CREATE INDEX fase3_tramo_mes_cal_v5_periodo_idx
  ON fase3_tramo_mes_calendario_v5_rm (periodo, periodo_objetivo);
CREATE INDEX fase3_tramo_mes_cal_v5_split_idx
  ON fase3_tramo_mes_calendario_v5_rm (anio, tramo_id, tipo_dia, franja_horaria);

ANALYZE fase3_tramo_mes_calendario_v5_rm;
