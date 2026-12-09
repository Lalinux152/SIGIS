-- Paso 3 Fase 1: asignacion siniestro -> tramo vial (RM 2022-2025)
-- Metodo: vecino mas cercano por distancia planar (KNN) y distancia real en metros.
-- Salida: tabla con distancia y flags para umbrales 15/30/50 m.

DROP TABLE IF EXISTS siniestro_tramo_rm_asignacion;

CREATE TABLE siniestro_tramo_rm_asignacion AS
SELECT
  s.fid,
  s.anio,
  s.comuna,
  s.tipo_dia,
  s.franja_horaria,
  s.severidad_peso_a,
  s.coord_repetida_20,
  t.id AS tramo_id,
  t.osm_way_id,
  t.highway,
  t.clase_via_preliminar,
  ST_Distance(s.geom::geography, t.geom::geography) AS distancia_m
FROM siniestros_rm_2022_2025_base s
CROSS JOIN LATERAL (
  SELECT
    c.id,
    c.osm_way_id,
    c.highway,
    c.clase_via_preliminar,
    c.geom
  FROM red_vial_osm_rm_clasificada c
  ORDER BY c.geom <-> s.geom
  LIMIT 1
) t;

ALTER TABLE siniestro_tramo_rm_asignacion
  ADD PRIMARY KEY (fid);

CREATE INDEX siniestro_tramo_rm_asignacion_tramo_idx
  ON siniestro_tramo_rm_asignacion (tramo_id);
CREATE INDEX siniestro_tramo_rm_asignacion_dist_idx
  ON siniestro_tramo_rm_asignacion (distancia_m);
CREATE INDEX siniestro_tramo_rm_asignacion_clase_idx
  ON siniestro_tramo_rm_asignacion (clase_via_preliminar);

ANALYZE siniestro_tramo_rm_asignacion;
