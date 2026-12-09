-- Paso 5.4 Fase 1: componente E (entorno) por tramo
-- Nota: version operacional con variables disponibles en la red vial cargada.

DROP TABLE IF EXISTS indice_entorno_tramo_rm;

CREATE TABLE indice_entorno_tramo_rm AS
WITH nodos AS (
  -- Proxy de complejidad urbana/rural: grado de conectividad en extremos de segmento.
  SELECT
    ST_SnapToGrid(ST_StartPoint(geom), 0.00005) AS nodo,
    COUNT(*)::float8 AS grado
  FROM red_vial_osm_rm_clasificada
  GROUP BY 1
  UNION ALL
  SELECT
    ST_SnapToGrid(ST_EndPoint(geom), 0.00005) AS nodo,
    COUNT(*)::float8 AS grado
  FROM red_vial_osm_rm_clasificada
  GROUP BY 1
),
nodo_grado AS (
  SELECT
    nodo,
    AVG(grado) AS grado
  FROM nodos
  GROUP BY 1
),
base AS (
  SELECT
    t.id AS tramo_id,
    t.osm_way_id,
    t.highway,
    t.clase_via_preliminar,
    t.length_m,
    t.geom,
    CASE
      WHEN t.maxspeed ~ '^[0-9]+(\.[0-9]+)?$' THEN t.maxspeed::float8
      ELSE 0.0
    END AS maxspeed_num,
    CASE
      WHEN t.lanes ~ '^[0-9]+(\.[0-9]+)?$' THEN t.lanes::float8
      ELSE NULL
    END AS lanes_num,
    CASE
      WHEN LOWER(COALESCE(t.lit, '')) IN ('no', '0', 'false', 'n') THEN 1.0
      ELSE 0.0
    END AS sin_iluminacion,
    CASE
      WHEN LOWER(COALESCE(t.surface, '')) IN ('unpaved', 'gravel', 'dirt', 'ground', 'compacted', 'earth', 'sand') THEN 1.0
      ELSE 0.0
    END AS superficie_riesgo,
    CASE WHEN t.oneway = 'B' THEN 1.0 ELSE 0.0 END AS bidireccional,
    CASE WHEN t.bridge = 'T' THEN 1.0 ELSE 0.0 END AS puente,
    CASE WHEN t.tunnel = 'T' THEN 1.0 ELSE 0.0 END AS tunel,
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
    CASE WHEN t.highway = 'motorway_link' THEN 1.0 ELSE 0.0 END AS enlace_autopista,
    ST_Distance(ST_StartPoint(t.geom)::geography, ST_EndPoint(t.geom)::geography) AS distancia_recta_m
  FROM red_vial_osm_rm_clasificada t
),
base_nodos AS (
  SELECT
    b.*,
    COALESCE(ns.grado, 1.0) AS grado_inicio,
    COALESCE(ne.grado, 1.0) AS grado_fin,
    (COALESCE(ns.grado, 1.0) + COALESCE(ne.grado, 1.0)) / 2.0 AS grado_nodo_prom,
    CASE
      WHEN b.distancia_recta_m > 0 THEN b.length_m / b.distancia_recta_m
      ELSE 1.0
    END AS sinuosidad
  FROM base b
  LEFT JOIN nodo_grado ns
    ON ns.nodo = ST_SnapToGrid(ST_StartPoint(b.geom), 0.00005)
  LEFT JOIN nodo_grado ne
    ON ne.nodo = ST_SnapToGrid(ST_EndPoint(b.geom), 0.00005)
),
vel_stats AS (
  SELECT
    clase_via_preliminar,
    percentile_disc(0.01) WITHIN GROUP (ORDER BY LN(1 + NULLIF(maxspeed_num, 0))) AS vel_p01,
    percentile_disc(0.99) WITHIN GROUP (ORDER BY LN(1 + NULLIF(maxspeed_num, 0))) AS vel_p99,
    percentile_disc(0.50) WITHIN GROUP (ORDER BY NULLIF(maxspeed_num, 0)) AS vel_mediana,
    percentile_disc(0.50) WITHIN GROUP (ORDER BY lanes_num) AS lanes_mediana,
    percentile_disc(0.01) WITHIN GROUP (ORDER BY sinuosidad) AS sinuosidad_p01,
    percentile_disc(0.99) WITHIN GROUP (ORDER BY sinuosidad) AS sinuosidad_p99,
    percentile_disc(0.01) WITHIN GROUP (ORDER BY grado_nodo_prom) AS nodo_p01,
    percentile_disc(0.99) WITHIN GROUP (ORDER BY grado_nodo_prom) AS nodo_p99
  FROM base_nodos
  WHERE maxspeed_num > 0
  GROUP BY clase_via_preliminar
),
feat AS (
  SELECT
    b.tramo_id,
    b.osm_way_id,
    b.highway,
    b.clase_via_preliminar,
    b.length_m,
    b.maxspeed_num,
    b.lanes_num,
    b.sin_iluminacion,
    b.superficie_riesgo,
    b.bidireccional,
    b.puente,
    b.tunel,
    b.estructura,
    b.jerarquia,
    b.enlace_autopista,
    b.grado_nodo_prom,
    b.sinuosidad,
    COALESCE(NULLIF(b.maxspeed_num, 0), s.vel_mediana, 50.0) AS maxspeed_imp,
    COALESCE(b.lanes_num, s.lanes_mediana, 1.0) AS lanes_imp,
    s.vel_p01,
    s.vel_p99,
    s.sinuosidad_p01,
    s.sinuosidad_p99,
    s.nodo_p01,
    s.nodo_p99
  FROM base_nodos b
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
    lanes_imp,
    CASE WHEN lanes_imp <= 1.0 THEN 1.0 ELSE 0.0 END AS calzada_simple,
    sin_iluminacion,
    superficie_riesgo,
    bidireccional,
    puente,
    tunel,
    estructura,
    jerarquia,
    enlace_autopista,
    grado_nodo_prom,
    sinuosidad,
    CASE
      WHEN vel_p99 > vel_p01 THEN
        LEAST(GREATEST((LN(1 + maxspeed_imp) - vel_p01) / NULLIF(vel_p99 - vel_p01, 0), 0.0), 1.0)
      ELSE 0.0
    END AS vel_norm,
    CASE
      WHEN sinuosidad_p99 > sinuosidad_p01 THEN
        LEAST(GREATEST((sinuosidad - sinuosidad_p01) / NULLIF(sinuosidad_p99 - sinuosidad_p01, 0), 0.0), 1.0)
      ELSE 0.0
    END AS sinuosidad_norm,
    CASE
      WHEN nodo_p99 > nodo_p01 THEN
        LEAST(GREATEST((grado_nodo_prom - nodo_p01) / NULLIF(nodo_p99 - nodo_p01, 0), 0.0), 1.0)
      ELSE 0.0
    END AS nodo_norm
  FROM feat
),
raw AS (
  SELECT
    c.*,
    CASE
      WHEN clase_via_preliminar = 'urbana' THEN
        (0.26 * vel_norm)
        + (0.20 * jerarquia)
        + (0.20 * nodo_norm)
        + (0.14 * bidireccional)
        + (0.10 * sin_iluminacion)
        + (0.10 * calzada_simple)
      WHEN clase_via_preliminar = 'rural' THEN
        (0.28 * vel_norm)
        + (0.24 * sinuosidad_norm)
        + (0.18 * superficie_riesgo)
        + (0.16 * sin_iluminacion)
        + (0.14 * calzada_simple)
      ELSE
        (0.30 * vel_norm)
        + (0.26 * sinuosidad_norm)
        + (0.20 * estructura)
        + (0.14 * enlace_autopista)
        + (0.10 * sin_iluminacion)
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
  r.lanes_imp,
  r.vel_norm,
  r.sinuosidad_norm,
  r.nodo_norm,
  r.bidireccional,
  r.calzada_simple,
  r.sin_iluminacion,
  r.superficie_riesgo,
  r.puente,
  r.tunel,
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
