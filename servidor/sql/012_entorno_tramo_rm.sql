-- Paso 5.4 Fase 1: componente E (entorno) por tramo
-- Nota: version operacional con variables disponibles en la red vial cargada.

DROP TABLE IF EXISTS indice_entorno_tramo_rm;

CREATE TABLE indice_entorno_tramo_rm AS
WITH base AS (
  SELECT
    t.id AS tramo_id,
    t.osm_way_id,
    t.highway,
    t.clase_via_preliminar,
    t.length_m,
    CASE
      WHEN t.maxspeed ~ '^[0-9]+(\.[0-9]+)?$' THEN t.maxspeed::float8
      ELSE 0.0
    END AS maxspeed_num,
    CASE WHEN t.oneway = 'B' THEN 1.0 ELSE 0.0 END AS bidireccional,
    CASE WHEN t.bridge = 'T' OR t.tunnel = 'T' THEN 1.0 ELSE 0.0 END AS estructura,
    CASE
      WHEN t.highway = 'motorway' THEN 1.00
      WHEN t.highway = 'trunk' THEN 0.90
      WHEN t.highway = 'primary' THEN 0.80
      WHEN t.highway = 'secondary' THEN 0.70
      WHEN t.highway = 'tertiary' THEN 0.60
      WHEN t.highway = 'unclassified' THEN 0.50
      WHEN t.highway = 'busway' THEN 0.45
      WHEN t.highway = 'residential' THEN 0.35
      WHEN t.highway = 'service' THEN 0.25
      WHEN t.highway = 'living_street' THEN 0.20
      WHEN t.highway LIKE '%_link' THEN 0.70
      ELSE 0.40
    END AS jerarquia,
    CASE WHEN t.highway = 'motorway_link' THEN 1.0 ELSE 0.0 END AS enlace_autopista
  FROM red_vial_osm_rm_clasificada t
),
vel_stats AS (
  SELECT
    clase_via_preliminar,
    percentile_disc(0.01) WITHIN GROUP (ORDER BY LN(1 + NULLIF(maxspeed_num, 0))) AS vel_p01,
    percentile_disc(0.99) WITHIN GROUP (ORDER BY LN(1 + NULLIF(maxspeed_num, 0))) AS vel_p99,
    percentile_disc(0.50) WITHIN GROUP (ORDER BY NULLIF(maxspeed_num, 0)) AS vel_mediana
  FROM base
  WHERE maxspeed_num > 0
  GROUP BY clase_via_preliminar
),
feat AS (
  SELECT
    b.*,
    COALESCE(NULLIF(b.maxspeed_num, 0), s.vel_mediana, 50.0) AS maxspeed_imp,
    s.vel_p01,
    s.vel_p99
  FROM base b
  LEFT JOIN vel_stats s
    ON s.clase_via_preliminar = b.clase_via_preliminar
),
calc AS (
  SELECT
    tramo_id,
    osm_way_id,
    highway,
    clase_via_preliminar,
    length_m,
    maxspeed_imp,
    bidireccional,
    estructura,
    jerarquia,
    enlace_autopista,
    CASE
      WHEN vel_p99 > vel_p01 THEN
        LEAST(GREATEST((LN(1 + maxspeed_imp) - vel_p01) / NULLIF(vel_p99 - vel_p01, 0), 0.0), 1.0)
      ELSE 0.0
    END AS vel_norm
  FROM feat
),
raw AS (
  SELECT
    c.*,
    CASE
      WHEN clase_via_preliminar = 'urbana' THEN
        (0.40 * vel_norm) + (0.30 * jerarquia) + (0.20 * bidireccional) + (0.10 * estructura)
      WHEN clase_via_preliminar = 'rural' THEN
        (0.50 * vel_norm) + (0.20 * jerarquia) + (0.20 * bidireccional) + (0.10 * estructura)
      ELSE
        (0.45 * vel_norm) + (0.25 * estructura) + (0.30 * enlace_autopista)
    END AS e_raw
  FROM calc c
),
norm_stats AS (
  SELECT
    clase_via_preliminar,
    percentile_disc(0.01) WITHIN GROUP (ORDER BY e_raw) AS e_p01,
    percentile_disc(0.99) WITHIN GROUP (ORDER BY e_raw) AS e_p99
  FROM raw
  GROUP BY clase_via_preliminar
)
SELECT
  r.tramo_id,
  r.osm_way_id,
  r.highway,
  r.clase_via_preliminar,
  r.length_m,
  r.maxspeed_imp,
  r.vel_norm,
  r.bidireccional,
  r.estructura,
  r.jerarquia,
  r.enlace_autopista,
  r.e_raw,
  CASE
    WHEN n.e_p99 > n.e_p01 THEN
      LEAST(GREATEST((r.e_raw - n.e_p01) / NULLIF(n.e_p99 - n.e_p01, 0), 0.0), 1.0)
    ELSE 0.0
  END AS e_norm,
  n.e_p01,
  n.e_p99,
  now() AS generado_en,
  'rm_2022_2025_v1_e_provisional'::text AS version_e
FROM raw r
JOIN norm_stats n
  ON n.clase_via_preliminar = r.clase_via_preliminar;

ALTER TABLE indice_entorno_tramo_rm
  ADD PRIMARY KEY (tramo_id);

CREATE INDEX indice_entorno_tramo_rm_clase_idx
  ON indice_entorno_tramo_rm (clase_via_preliminar);
