-- Límites de velocidad por calle, solo Región Metropolitana.
-- Lo ejecuta scripts/cargar_limites_velocidad_rm.py después de cargar
-- limite_region_metropolitana.
--
-- Fuente, en este orden:
--   1. maxspeed numérico de OpenStreetMap (señal o límite mapeado), en km/h.
--   2. Si la calle no lo trae, el límite legal de CONASET / Ley de Tránsito:
--        zona urbana: 50 km/h
--        zona rural, una pista por sentido: 100 km/h
--        zona rural, dos o más pistas por sentido: 120 km/h
--      La zona urbana se aproxima con las calles residential y living_street:
--      una vía es urbana si está a menos de ~400 m de una de ellas.
--      Una autopista sin dato, dentro de esa zona, queda en 100 km/h
--      (el valor publicado más habitual en las autopistas urbanas de la RM).
--      El SDK de Mapbox no trae un catastro de límites de la región.

SET statement_timeout = 0;

DROP TABLE IF EXISTS limite_velocidad_calle_rm;
DROP TABLE IF EXISTS _ejes_urbanos_rm;

CREATE UNLOGGED TABLE _ejes_urbanos_rm AS
SELECT geom
FROM red_vial_osm_rm
WHERE highway IN ('residential', 'living_street');

CREATE INDEX _ejes_urbanos_rm_gix ON _ejes_urbanos_rm USING GIST (geom);
ANALYZE _ejes_urbanos_rm;

CREATE TABLE limite_velocidad_calle_rm (
  tramo_id bigint PRIMARY KEY,
  osm_way_id bigint,
  nombre text,
  highway text,
  oneway text,
  limite_kmh smallint NOT NULL CHECK (limite_kmh BETWEEN 5 AND 120),
  fuente text NOT NULL CHECK (fuente IN (
    'osm',
    'conaset_urbana',
    'conaset_rural',
    'conaset_multipista',
    'conaset_autopista_urbana'
  )),
  maxspeed_osm text,
  geom geometry(LineString, 4326) NOT NULL
);

INSERT INTO limite_velocidad_calle_rm (
  tramo_id, osm_way_id, nombre, highway, oneway,
  limite_kmh, fuente, maxspeed_osm, geom
)
SELECT
  id,
  osm_way_id,
  nombre,
  highway,
  oneway,
  CASE
    WHEN maxspeed_kmh IS NOT NULL THEN maxspeed_kmh
    WHEN highway = 'motorway' AND en_zona_urbana THEN 100
    WHEN highway = 'motorway' THEN 120
    WHEN highway = 'motorway_link' AND en_zona_urbana THEN 50
    WHEN highway = 'motorway_link' THEN 100
    WHEN en_zona_urbana THEN 50
    WHEN multipista THEN 120
    ELSE 100
  END::smallint AS limite_kmh,
  CASE
    WHEN maxspeed_kmh IS NOT NULL THEN 'osm'
    WHEN highway = 'motorway' AND en_zona_urbana THEN 'conaset_autopista_urbana'
    WHEN highway = 'motorway' THEN 'conaset_multipista'
    WHEN highway = 'motorway_link' AND en_zona_urbana THEN 'conaset_urbana'
    WHEN highway = 'motorway_link' THEN 'conaset_rural'
    WHEN en_zona_urbana THEN 'conaset_urbana'
    WHEN multipista THEN 'conaset_multipista'
    ELSE 'conaset_rural'
  END AS fuente,
  maxspeed,
  geom
FROM (
  SELECT
    v.id,
    v.osm_way_id,
    v.nombre,
    v.highway,
    v.oneway,
    v.maxspeed,
    v.geom,
    CASE
      WHEN v.maxspeed ~ '^[0-9]+$' AND v.maxspeed::int BETWEEN 5 AND 120
        THEN v.maxspeed::int
      ELSE NULL
    END AS maxspeed_kmh,
    CASE
      WHEN v.maxspeed ~ '^[0-9]+$' AND v.maxspeed::int BETWEEN 5 AND 120 THEN false
      ELSE EXISTS (
        SELECT 1
        FROM _ejes_urbanos_rm u
        WHERE u.geom && ST_Expand(v.geom, 0.004)
          AND ST_DWithin(u.geom, v.geom, 0.004)
      )
    END AS en_zona_urbana,
    (
      v.highway NOT IN ('motorway', 'motorway_link')
      AND (
        (
          lower(COALESCE(v.oneway, '')) IN ('f', 't')
          AND CASE
            WHEN v.lanes ~ '^[0-9]+' THEN substring(v.lanes FROM '^[0-9]+')::int
            ELSE 0
          END >= 2
        )
        OR (
          lower(COALESCE(v.oneway, '')) IN ('b', '')
          AND CASE
            WHEN v.lanes ~ '^[0-9]+' THEN substring(v.lanes FROM '^[0-9]+')::int
            ELSE 0
          END >= 4
        )
      )
    ) AS multipista
  FROM red_vial_osm_rm v
  WHERE EXISTS (
    SELECT 1
    FROM limite_region_metropolitana rm
    WHERE v.geom && rm.geom
      AND ST_Intersects(v.geom, rm.geom)
  )
) base;

CREATE INDEX limite_velocidad_calle_rm_geom_gix
  ON limite_velocidad_calle_rm USING GIST (geom);

DROP TABLE _ejes_urbanos_rm;

ANALYZE limite_velocidad_calle_rm;

GRANT SELECT ON limite_velocidad_calle_rm TO sigis;
GRANT SELECT ON limite_region_metropolitana TO sigis;

SELECT fuente,
       COUNT(*)::bigint AS tramos,
       ROUND(SUM(ST_Length(geom::geography)) / 1000.0)::bigint AS km
FROM limite_velocidad_calle_rm
GROUP BY fuente
ORDER BY tramos DESC;
