-- Paso 2 Fase 1: clasificacion preliminar de red vial RM
-- Crea una vista materializada vehicular y una clase de via inicial.
-- Nota: es una clasificacion base por tipo highway; se refinara con
-- datos de zona urbana/rural y validaciones posteriores.

DROP MATERIALIZED VIEW IF EXISTS red_vial_osm_rm_clasificada;

CREATE MATERIALIZED VIEW red_vial_osm_rm_clasificada AS
SELECT
  id,
  osm_way_id,
  highway,
  nombre,
  maxspeed,
  lanes,
  lit,
  surface,
  oneway,
  bridge,
  tunnel,
  length_m,
  geom,
  CASE
    WHEN highway IN ('motorway', 'motorway_link') THEN 'autopista'
    WHEN highway IN (
      'trunk', 'trunk_link',
      'primary', 'primary_link',
      'secondary', 'secondary_link',
      'tertiary', 'tertiary_link'
    ) THEN 'rural'
    ELSE 'urbana'
  END AS clase_via_preliminar
FROM red_vial_osm_rm
WHERE highway IN (
  'motorway', 'motorway_link',
  'trunk', 'trunk_link',
  'primary', 'primary_link',
  'secondary', 'secondary_link',
  'tertiary', 'tertiary_link',
  'unclassified', 'residential', 'living_street', 'service',
  'busway'
);

CREATE INDEX red_vial_osm_rm_clasificada_geom_gix
  ON red_vial_osm_rm_clasificada USING GIST (geom);
CREATE INDEX red_vial_osm_rm_clasificada_clase_idx
  ON red_vial_osm_rm_clasificada (clase_via_preliminar);
CREATE INDEX red_vial_osm_rm_clasificada_highway_idx
  ON red_vial_osm_rm_clasificada (highway);

ANALYZE red_vial_osm_rm_clasificada;
