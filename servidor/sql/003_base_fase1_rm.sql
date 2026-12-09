-- Base de trabajo para Fase 1 (indice contextualizado)
-- Crea una vista con siniestros de la Region Metropolitana, anios 2022-2025,
-- excluyendo pandemia y agregando campos derivados para ventanas y calidad.

CREATE OR REPLACE VIEW siniestros_rm_2022_2025_base AS
WITH repetidos_20 AS (
  SELECT latitud, longitud
  FROM public.siniestros
  WHERE region ILIKE '%metropolitana%'
    AND anio BETWEEN 2022 AND 2025
    AND latitud IS NOT NULL
    AND longitud IS NOT NULL
  GROUP BY latitud, longitud
  HAVING COUNT(*) >= 20
)
SELECT
  s.fid,
  s.id_siniestro,
  s.anio,
  s.fecha,
  s.hora,
  s.region,
  s.provincia,
  s.comuna,
  s.zona,
  s.zona_urbana,
  s.tipo_siniestro,
  s.tipo_conaset,
  s.causa,
  s.causa_nueva,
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
  EXTRACT(ISODOW FROM s.fecha)::int AS iso_dia_semana,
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
    ABS(s.latitud - ROUND(s.latitud::numeric, 2)::float8) > 1e-9
    OR ABS(s.longitud - ROUND(s.longitud::numeric, 2)::float8) > 1e-9
  ) AS coord_mas_de_2_decimales,
  (r.latitud IS NOT NULL) AS coord_repetida_20,
  (
    10 * COALESCE(s.fallecidos, 0)
    + 5 * COALESCE(s.graves, 0)
    + 3 * COALESCE(s.menos_graves, 0)
    + COALESCE(s.leves, 0)
  )::int AS severidad_peso_a
FROM public.siniestros s
LEFT JOIN repetidos_20 r
  ON s.latitud = r.latitud
 AND s.longitud = r.longitud
WHERE s.region ILIKE '%metropolitana%'
  AND s.anio BETWEEN 2022 AND 2025;

COMMENT ON VIEW siniestros_rm_2022_2025_base IS
  'Base RM 2022-2025 para Fase 1 del indice contextualizado; incluye calidad de coordenadas, ventanas y severidad 10/5/3/1.';
