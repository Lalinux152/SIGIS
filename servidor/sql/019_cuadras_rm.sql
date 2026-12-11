-- Caras de la red vial. La consulta de abajo arma todo de una vez y puede
-- tardar mucho. Para construir la tabla conviene:
--   servidor/.venv/bin/python servidor/scripts/construir_cuadras_rm.py
--
-- Cada polígono es una cuadra o, donde no hay calles, la zona que queda
-- entre las calles que sí existen. Las calles de servicio no parten la cuadra.

DROP TABLE IF EXISTS cuadras_rm;

CREATE TABLE cuadras_rm AS
WITH env AS (
  SELECT ST_SetSRID(ST_Expand(ST_Extent(geom), 0.02), 4326) AS geom
  FROM red_vial_osm_rm_clasificada
  WHERE highway <> 'service'
),
red AS (
  SELECT ST_Node(ST_UnaryUnion(ST_Collect(geom))) AS geom
  FROM (
    SELECT geom
    FROM red_vial_osm_rm_clasificada
    WHERE highway <> 'service'
    UNION ALL
    SELECT ST_Boundary(geom) FROM env
  ) lineas
),
caras AS (
  SELECT (ST_Dump(ST_Polygonize(geom))).geom AS geom
  FROM red
)
SELECT
  row_number() OVER ()::int AS id,
  geom,
  ST_Area(geom::geography) AS area_m2
FROM caras
WHERE ST_Area(geom::geography) > 120;

CREATE INDEX cuadras_rm_geom_gix ON cuadras_rm USING GIST (geom);
ANALYZE cuadras_rm;
