-- Fase 3 (v6): variables de entorno por tramo y dataset v6 (RM)
--
-- Variables estáticas por tramo, que no usan siniestros:
--   * componentes de indice_entorno_tramo_rm (012), que hasta v5 el modelo veía
--     solo resumidos en e_norm. Se omiten pistas, iluminación, superficie y calzada
--     simple: el shapefile de Geofabrik no trae esas etiquetas y son constantes.
--   * elementos de OpenStreetMap a <= 30 m del tramo (scripts/cargar_entorno_osm_rm.py):
--     semáforos, cruces peatonales, señales PARE, paraderos, establecimientos
--     educacionales, comercio, cruces ferroviarios y salidas de autopista.
--   * uso de suelo urbano en el punto medio del tramo.
--
-- Limitación: OpenStreetMap es una foto de diciembre de 2026, posterior al período
-- evaluado; se asume que el entorno cambió poco entre 2020 y 2026.
--
-- fase3_tramo_mes_calendario_v6_rm es una vista: las filas de v5 (022) más estas
-- columnas. Requiere 022, osm_puntos_rm y osm_landuse_rm.

SET work_mem = '256MB';

DROP VIEW IF EXISTS fase3_tramo_mes_calendario_v6_rm;
DROP TABLE IF EXISTS fase3_entorno_tramo_rm;

CREATE TABLE fase3_entorno_tramo_rm AS
WITH tramos AS (
  SELECT c.id AS tramo_id, c.geom, GREATEST(c.length_m, 50.0) / 1000.0 AS km
  FROM red_vial_osm_rm_clasificada c
  WHERE c.id IN (SELECT DISTINCT tramo_id FROM fase3_tramo_mes_calendario_rm)
),
puntos AS (
  SELECT
    t.tramo_id,
    COUNT(*) FILTER (WHERE p.fclass = 'traffic_signals') AS n_semaforos,
    COUNT(*) FILTER (WHERE p.fclass = 'pedestrian_crossing') AS n_cruces_peatonales,
    COUNT(*) FILTER (WHERE p.fclass IN ('stop', 'give_way')) AS n_pare_ceda,
    COUNT(*) FILTER (WHERE p.fclass IN ('bus_stop', 'bus_station')) AS n_paraderos,
    COUNT(*) FILTER (WHERE p.fclass IN ('school', 'kindergarten', 'college', 'university')) AS n_educacion,
    COUNT(*) FILTER (WHERE p.fclass IN (
      'restaurant', 'fast_food', 'convenience', 'supermarket', 'cafe', 'bakery', 'pharmacy',
      'clothes', 'beverages', 'bar', 'pub', 'kiosk', 'mall', 'department_store',
      'marketplace', 'butcher', 'greengrocer', 'hairdresser', 'bank', 'atm', 'doctors',
      'hospital', 'clinic', 'dentist', 'mobile_phone_shop', 'shoe_shop', 'bookshop',
      'chemist', 'florist', 'gift_shop', 'jeweller', 'optician', 'toy_shop', 'butcher',
      'car_dealership', 'car_repair', 'fuel'
    )) AS n_comercio,
    COUNT(*) FILTER (WHERE p.fclass = 'railway_crossing') AS n_cruce_ferroviario,
    COUNT(*) FILTER (WHERE p.fclass = 'motorway_junction') AS n_salida_autopista
  FROM tramos t
  JOIN osm_puntos_rm p
    ON ST_DWithin(t.geom, p.geom, 0.0004)
   AND ST_DWithin(t.geom::geography, p.geom::geography, 30)
  GROUP BY t.tramo_id
),
uso AS (
  SELECT DISTINCT ON (t.tramo_id)
    t.tramo_id,
    l.fclass AS uso_suelo
  FROM tramos t
  JOIN osm_landuse_rm l
    ON ST_Intersects(l.geom, ST_LineInterpolatePoint(t.geom, 0.5))
  ORDER BY t.tramo_id,
    CASE l.fclass WHEN 'commercial' THEN 1 WHEN 'retail' THEN 2
                  WHEN 'industrial' THEN 3 ELSE 4 END
)
SELECT
  t.tramo_id,
  e.maxspeed_imp AS ent_vel_max,
  e.sinuosidad_norm AS ent_sinuosidad,
  e.nodo_norm AS ent_nodos,
  e.bidireccional::float8 AS ent_bidireccional,
  e.puente::float8 AS ent_puente,
  e.tunel::float8 AS ent_tunel,
  e.enlace_autopista::float8 AS ent_enlace_autopista,
  e.jerarquia::float8 AS ent_jerarquia,
  COALESCE(p.n_semaforos, 0)::float8 AS ent_semaforos,
  COALESCE(p.n_cruces_peatonales, 0)::float8 AS ent_cruces_peatonales,
  COALESCE(p.n_pare_ceda, 0)::float8 AS ent_pare_ceda,
  COALESCE(p.n_paraderos, 0)::float8 AS ent_paraderos,
  COALESCE(p.n_educacion, 0)::float8 AS ent_educacion,
  COALESCE(p.n_comercio, 0)::float8 AS ent_comercio,
  COALESCE(p.n_cruce_ferroviario, 0)::float8 AS ent_cruce_ferroviario,
  COALESCE(p.n_salida_autopista, 0)::float8 AS ent_salida_autopista,
  COALESCE(p.n_semaforos, 0) / t.km AS ent_semaforos_km,
  COALESCE(p.n_cruces_peatonales, 0) / t.km AS ent_cruces_peatonales_km,
  COALESCE(p.n_paraderos, 0) / t.km AS ent_paraderos_km,
  COALESCE(p.n_comercio, 0) / t.km AS ent_comercio_km,
  COALESCE(u.uso_suelo, 'ninguno') AS uso_suelo
FROM tramos t
LEFT JOIN indice_entorno_tramo_rm e ON e.tramo_id = t.tramo_id
LEFT JOIN puntos p ON p.tramo_id = t.tramo_id
LEFT JOIN uso u ON u.tramo_id = t.tramo_id;

ALTER TABLE fase3_entorno_tramo_rm ADD PRIMARY KEY (tramo_id);
ANALYZE fase3_entorno_tramo_rm;

CREATE VIEW fase3_tramo_mes_calendario_v6_rm AS
SELECT d.*, e.ent_vel_max, e.ent_sinuosidad, e.ent_nodos, e.ent_bidireccional,
       e.ent_puente, e.ent_tunel, e.ent_enlace_autopista, e.ent_jerarquia,
       e.ent_semaforos, e.ent_cruces_peatonales, e.ent_pare_ceda, e.ent_paraderos,
       e.ent_educacion, e.ent_comercio, e.ent_cruce_ferroviario, e.ent_salida_autopista,
       e.ent_semaforos_km, e.ent_cruces_peatonales_km, e.ent_paraderos_km,
       e.ent_comercio_km, e.uso_suelo
FROM fase3_tramo_mes_calendario_v5_rm d
LEFT JOIN fase3_entorno_tramo_rm e ON e.tramo_id = d.tramo_id;
