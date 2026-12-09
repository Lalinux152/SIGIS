-- Paso de perfeccionamiento Fase 1 (paso 3):
-- auditoria de completitud de variables de entorno por clase de via.
--
-- Salidas:
--   fase1_auditoria_completitud_entorno_detalle
--   fase1_auditoria_completitud_entorno_resumen

DROP TABLE IF EXISTS fase1_auditoria_completitud_entorno_detalle;
DROP TABLE IF EXISTS fase1_auditoria_completitud_entorno_resumen;

CREATE TABLE fase1_auditoria_completitud_entorno_detalle (
  variable text NOT NULL,
  clase_via_preliminar text NOT NULL,
  total bigint NOT NULL,
  no_nulo bigint NOT NULL,
  nulo_o_vacio bigint NOT NULL,
  pct_no_nulo numeric(6,2) NOT NULL,
  pct_nulo_o_vacio numeric(6,2) NOT NULL,
  aplica_urbana boolean NOT NULL,
  aplica_rural boolean NOT NULL,
  aplica_autopista boolean NOT NULL,
  comentario text,
  generado_en timestamptz NOT NULL DEFAULT now()
);

INSERT INTO fase1_auditoria_completitud_entorno_detalle (
  variable,
  clase_via_preliminar,
  total,
  no_nulo,
  nulo_o_vacio,
  pct_no_nulo,
  pct_nulo_o_vacio,
  aplica_urbana,
  aplica_rural,
  aplica_autopista,
  comentario
)
SELECT * FROM (
  SELECT
    'highway'::text AS variable,
    clase_via_preliminar,
    COUNT(*)::bigint AS total,
    COUNT(*) FILTER (WHERE highway IS NOT NULL AND btrim(highway) <> '' AND lower(highway) <> '0')::bigint AS no_nulo,
    COUNT(*) FILTER (WHERE highway IS NULL OR btrim(highway) = '' OR lower(highway) = '0')::bigint AS nulo_o_vacio,
    ROUND(100.0 * COUNT(*) FILTER (WHERE highway IS NOT NULL AND btrim(highway) <> '' AND lower(highway) <> '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2) AS pct_no_nulo,
    ROUND(100.0 * COUNT(*) FILTER (WHERE highway IS NULL OR btrim(highway) = '' OR lower(highway) = '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2) AS pct_nulo_o_vacio,
    true AS aplica_urbana,
    true AS aplica_rural,
    true AS aplica_autopista,
    'Jerarquia base de OSM; usada para clasificacion y E.'::text AS comentario
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar

  UNION ALL

  SELECT
    'maxspeed', clase_via_preliminar,
    COUNT(*)::bigint,
    COUNT(*) FILTER (WHERE maxspeed IS NOT NULL AND btrim(maxspeed::text) <> '' AND lower(maxspeed::text) <> '0')::bigint,
    COUNT(*) FILTER (WHERE maxspeed IS NULL OR btrim(maxspeed::text) = '' OR lower(maxspeed::text) = '0')::bigint,
    ROUND(100.0 * COUNT(*) FILTER (WHERE maxspeed IS NOT NULL AND btrim(maxspeed::text) <> '' AND lower(maxspeed::text) <> '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    ROUND(100.0 * COUNT(*) FILTER (WHERE maxspeed IS NULL OR btrim(maxspeed::text) = '' OR lower(maxspeed::text) = '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    true, true, true,
    'Velocidad maxima; clave en E para las tres clases.'
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar

  UNION ALL

  SELECT
    'oneway', clase_via_preliminar,
    COUNT(*)::bigint,
    COUNT(*) FILTER (WHERE oneway IS NOT NULL AND btrim(oneway::text) <> '' AND lower(oneway::text) <> '0')::bigint,
    COUNT(*) FILTER (WHERE oneway IS NULL OR btrim(oneway::text) = '' OR lower(oneway::text) = '0')::bigint,
    ROUND(100.0 * COUNT(*) FILTER (WHERE oneway IS NOT NULL AND btrim(oneway::text) <> '' AND lower(oneway::text) <> '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    ROUND(100.0 * COUNT(*) FILTER (WHERE oneway IS NULL OR btrim(oneway::text) = '' OR lower(oneway::text) = '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    true, true, false,
    'Bidireccionalidad/una via; relevante urbana y rural.'
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar

  UNION ALL

  SELECT
    'bridge', clase_via_preliminar,
    COUNT(*)::bigint,
    COUNT(*) FILTER (WHERE bridge IS NOT NULL AND btrim(bridge::text) <> '' AND lower(bridge::text) <> '0')::bigint,
    COUNT(*) FILTER (WHERE bridge IS NULL OR btrim(bridge::text) = '' OR lower(bridge::text) = '0')::bigint,
    ROUND(100.0 * COUNT(*) FILTER (WHERE bridge IS NOT NULL AND btrim(bridge::text) <> '' AND lower(bridge::text) <> '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    ROUND(100.0 * COUNT(*) FILTER (WHERE bridge IS NULL OR btrim(bridge::text) = '' OR lower(bridge::text) = '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    true, true, true,
    'Estructuras; relevante en E.'
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar

  UNION ALL

  SELECT
    'tunnel', clase_via_preliminar,
    COUNT(*)::bigint,
    COUNT(*) FILTER (WHERE tunnel IS NOT NULL AND btrim(tunnel::text) <> '' AND lower(tunnel::text) <> '0')::bigint,
    COUNT(*) FILTER (WHERE tunnel IS NULL OR btrim(tunnel::text) = '' OR lower(tunnel::text) = '0')::bigint,
    ROUND(100.0 * COUNT(*) FILTER (WHERE tunnel IS NOT NULL AND btrim(tunnel::text) <> '' AND lower(tunnel::text) <> '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    ROUND(100.0 * COUNT(*) FILTER (WHERE tunnel IS NULL OR btrim(tunnel::text) = '' OR lower(tunnel::text) = '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    true, true, true,
    'Estructuras; relevante en E.'
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar

  UNION ALL

  SELECT
    'surface', clase_via_preliminar,
    COUNT(*)::bigint,
    COUNT(*) FILTER (WHERE surface IS NOT NULL AND btrim(surface::text) <> '' AND lower(surface::text) <> '0')::bigint,
    COUNT(*) FILTER (WHERE surface IS NULL OR btrim(surface::text) = '' OR lower(surface::text) = '0')::bigint,
    ROUND(100.0 * COUNT(*) FILTER (WHERE surface IS NOT NULL AND btrim(surface::text) <> '' AND lower(surface::text) <> '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    ROUND(100.0 * COUNT(*) FILTER (WHERE surface IS NULL OR btrim(surface::text) = '' OR lower(surface::text) = '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    false, true, false,
    'Pavimento; objetivo para rural si existe completitud.'
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar

  UNION ALL

  SELECT
    'lit', clase_via_preliminar,
    COUNT(*)::bigint,
    COUNT(*) FILTER (WHERE lit IS NOT NULL AND btrim(lit::text) <> '' AND lower(lit::text) <> '0')::bigint,
    COUNT(*) FILTER (WHERE lit IS NULL OR btrim(lit::text) = '' OR lower(lit::text) = '0')::bigint,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lit IS NOT NULL AND btrim(lit::text) <> '' AND lower(lit::text) <> '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    ROUND(100.0 * COUNT(*) FILTER (WHERE lit IS NULL OR btrim(lit::text) = '' OR lower(lit::text) = '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    true, true, true,
    'Iluminacion; objetivo si existe completitud.'
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar

  UNION ALL

  SELECT
    'lanes', clase_via_preliminar,
    COUNT(*)::bigint,
    COUNT(*) FILTER (WHERE lanes IS NOT NULL AND btrim(lanes::text) <> '' AND lower(lanes::text) <> '0')::bigint,
    COUNT(*) FILTER (WHERE lanes IS NULL OR btrim(lanes::text) = '' OR lower(lanes::text) = '0')::bigint,
    ROUND(100.0 * COUNT(*) FILTER (WHERE lanes IS NOT NULL AND btrim(lanes::text) <> '' AND lower(lanes::text) <> '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    ROUND(100.0 * COUNT(*) FILTER (WHERE lanes IS NULL OR btrim(lanes::text) = '' OR lower(lanes::text) = '0') / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    true, true, true,
    'Cantidad de pistas; variable candidata.'
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar

  UNION ALL

  SELECT
    'length_m', clase_via_preliminar,
    COUNT(*)::bigint,
    COUNT(*) FILTER (WHERE length_m IS NOT NULL AND length_m > 0)::bigint,
    COUNT(*) FILTER (WHERE length_m IS NULL OR length_m <= 0)::bigint,
    ROUND(100.0 * COUNT(*) FILTER (WHERE length_m IS NOT NULL AND length_m > 0) / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    ROUND(100.0 * COUNT(*) FILTER (WHERE length_m IS NULL OR length_m <= 0) / NULLIF(COUNT(*), 0), 2)::numeric(6,2),
    true, true, true,
    'Exposicion por longitud; debe estar completa.'
  FROM red_vial_osm_rm_clasificada
  GROUP BY clase_via_preliminar
) q;

CREATE TABLE fase1_auditoria_completitud_entorno_resumen AS
SELECT
  variable,
  ROUND(AVG(pct_no_nulo)::numeric, 2) AS pct_no_nulo_promedio,
  MIN(pct_no_nulo) AS pct_no_nulo_min,
  MAX(pct_no_nulo) AS pct_no_nulo_max,
  BOOL_OR(aplica_urbana) AS aplica_urbana,
  BOOL_OR(aplica_rural) AS aplica_rural,
  BOOL_OR(aplica_autopista) AS aplica_autopista,
  MAX(comentario) AS comentario,
  CASE
    WHEN AVG(pct_no_nulo) >= 80 THEN 'alta'
    WHEN AVG(pct_no_nulo) >= 50 THEN 'media'
    ELSE 'baja'
  END AS completitud_global,
  now() AS generado_en
FROM fase1_auditoria_completitud_entorno_detalle
GROUP BY variable
ORDER BY pct_no_nulo_promedio DESC;

CREATE INDEX fase1_auditoria_completitud_entorno_detalle_idx
  ON fase1_auditoria_completitud_entorno_detalle (variable, clase_via_preliminar);

CREATE INDEX fase1_auditoria_completitud_entorno_resumen_idx
  ON fase1_auditoria_completitud_entorno_resumen (variable);
