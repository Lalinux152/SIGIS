-- Paso de perfeccionamiento Fase 1 (sensibilidad 1):
-- combinaciones de pesos de severidad (A/B/C) y umbral de asignacion (15/30/50 m).
--
-- Salida principal:
--   fase1_sensibilidad_pesos_umbral_resumen
-- con metricas comparables por escenario.

DROP TABLE IF EXISTS fase1_sensibilidad_pesos_umbral_resumen;

CREATE TABLE fase1_sensibilidad_pesos_umbral_resumen AS
WITH escenarios AS (
  SELECT *
  FROM (VALUES
    ('A'::text, 10::float8, 5::float8, 3::float8, 1::float8, 15::float8),
    ('A'::text, 10::float8, 5::float8, 3::float8, 1::float8, 30::float8),
    ('A'::text, 10::float8, 5::float8, 3::float8, 1::float8, 50::float8),
    ('B'::text, 30::float8, 10::float8, 3::float8, 1::float8, 15::float8),
    ('B'::text, 30::float8, 10::float8, 3::float8, 1::float8, 30::float8),
    ('B'::text, 30::float8, 10::float8, 3::float8, 1::float8, 50::float8),
    ('C'::text, 1::float8, 1::float8, 1::float8, 1::float8, 15::float8),
    ('C'::text, 1::float8, 1::float8, 1::float8, 1::float8, 30::float8),
    ('C'::text, 1::float8, 1::float8, 1::float8, 1::float8, 50::float8)
  ) AS t(esquema_pesos, w_fallecidos, w_graves, w_menos_graves, w_leves, umbral_m)
),
eventos AS (
  SELECT
    e.esquema_pesos,
    e.umbral_m,
    a.fid,
    a.tramo_id,
    a.tipo_dia,
    a.franja_horaria,
    a.anio,
    a.distancia_m,
    COALESCE(s.fallecidos, 0) AS fallecidos,
    COALESCE(s.graves, 0) AS graves,
    COALESCE(s.menos_graves, 0) AS menos_graves,
    COALESCE(s.leves, 0) AS leves,
    COALESCE(s.atropello, 0) AS atropello,
    COALESCE(s.bicicleta, 0) AS bicicleta,
    COALESCE(s.motocicleta, 0) AS motocicleta,
    COALESCE(s.total_lesionados, 0) AS total_lesionados,
    (
      e.w_fallecidos * COALESCE(s.fallecidos, 0)
      + e.w_graves * COALESCE(s.graves, 0)
      + e.w_menos_graves * COALESCE(s.menos_graves, 0)
      + e.w_leves * COALESCE(s.leves, 0)
    )::float8 AS severidad_ponderada
  FROM escenarios e
  JOIN siniestro_tramo_rm_asignacion a ON TRUE
  JOIN siniestros_rm_2022_2025_base s
    ON s.fid = a.fid
),
eventos_asignados AS (
  SELECT *
  FROM eventos
  WHERE distancia_m <= umbral_m
),
agg_tramo_ventana AS (
  SELECT
    esquema_pesos,
    umbral_m,
    tramo_id,
    tipo_dia,
    franja_horaria,
    COUNT(*)::int AS siniestros_n,
    COUNT(DISTINCT anio)::int AS anios_observados,
    SUM(severidad_ponderada)::float8 AS severidad_total,
    SUM(total_lesionados)::float8 AS lesionados_total,
    SUM(atropello + bicicleta + motocicleta)::float8 AS vulnerables_total
  FROM eventos_asignados
  GROUP BY esquema_pesos, umbral_m, tramo_id, tipo_dia, franja_horaria
),
features AS (
  SELECT
    a.esquema_pesos,
    a.umbral_m,
    a.tramo_id,
    a.tipo_dia,
    a.franja_horaria,
    t.clase_via_preliminar,
    t.length_m,
    a.siniestros_n,
    a.anios_observados,
    a.severidad_total,
    CASE
      WHEN a.lesionados_total > 0 THEN a.vulnerables_total / a.lesionados_total
      ELSE 0.0
    END AS proporcion_vulnerables,
    CASE
      WHEN t.length_m > 0 AND a.anios_observados > 0
        THEN a.severidad_total / ((t.length_m / 1000.0) * a.anios_observados)
      ELSE 0.0
    END AS h_severidad_km_anio,
    CASE
      WHEN t.length_m > 0 AND a.anios_observados > 0
        THEN a.siniestros_n::float8 / ((t.length_m / 1000.0) * a.anios_observados)
      ELSE 0.0
    END AS f_frecuencia_km_anio
  FROM agg_tramo_ventana a
  JOIN red_vial_osm_rm_clasificada t
    ON t.id = a.tramo_id
),
resumen_eventos AS (
  SELECT
    esquema_pesos,
    umbral_m,
    COUNT(*)::bigint AS eventos_totales,
    COUNT(*) FILTER (WHERE distancia_m <= umbral_m)::bigint AS eventos_asignados,
    ROUND(
      100.0 * COUNT(*) FILTER (WHERE distancia_m <= umbral_m) / NULLIF(COUNT(*), 0),
      2
    ) AS pct_asignados,
    ROUND(SUM(severidad_ponderada) FILTER (WHERE distancia_m <= umbral_m)::numeric, 2) AS severidad_total_asignada
  FROM eventos
  GROUP BY esquema_pesos, umbral_m
),
resumen_features AS (
  SELECT
    esquema_pesos,
    umbral_m,
    COUNT(*)::bigint AS tramo_ventanas_con_eventos,
    ROUND(AVG(h_severidad_km_anio)::numeric, 4) AS h_promedio,
    ROUND(AVG(f_frecuencia_km_anio)::numeric, 4) AS f_promedio,
    ROUND(AVG(proporcion_vulnerables)::numeric, 4) AS vu_promedio,
    ROUND(percentile_disc(0.95) WITHIN GROUP (ORDER BY h_severidad_km_anio)::numeric, 4) AS h_p95,
    ROUND(percentile_disc(0.95) WITHIN GROUP (ORDER BY f_frecuencia_km_anio)::numeric, 4) AS f_p95
  FROM features
  GROUP BY esquema_pesos, umbral_m
),
base_ref AS (
  SELECT
    r.esquema_pesos,
    r.umbral_m,
    r.severidad_total_asignada AS sev_base,
    r.pct_asignados AS pct_base
  FROM resumen_eventos r
  WHERE r.esquema_pesos = 'A'
    AND r.umbral_m = 30
)
SELECT
  e.esquema_pesos,
  e.umbral_m,
  e.eventos_totales,
  e.eventos_asignados,
  e.pct_asignados,
  e.severidad_total_asignada,
  f.tramo_ventanas_con_eventos,
  f.h_promedio,
  f.f_promedio,
  f.vu_promedio,
  f.h_p95,
  f.f_p95,
  ROUND((e.severidad_total_asignada - b.sev_base)::numeric, 2) AS delta_severidad_vs_base,
  ROUND((e.pct_asignados - b.pct_base)::numeric, 2) AS delta_pct_asignados_vs_base,
  CASE
    WHEN e.esquema_pesos = 'A' AND e.umbral_m = 30 THEN true
    ELSE false
  END AS escenario_base,
  now() AS generado_en
FROM resumen_eventos e
JOIN resumen_features f
  ON f.esquema_pesos = e.esquema_pesos
 AND f.umbral_m = e.umbral_m
CROSS JOIN base_ref b
ORDER BY
  CASE e.esquema_pesos WHEN 'A' THEN 1 WHEN 'B' THEN 2 ELSE 3 END,
  e.umbral_m;

CREATE INDEX fase1_sensibilidad_pesos_umbral_resumen_idx
  ON fase1_sensibilidad_pesos_umbral_resumen (esquema_pesos, umbral_m);
