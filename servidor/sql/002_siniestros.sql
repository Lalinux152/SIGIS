-- Siniestros de tránsito CONASET, años 2020 a 2025.
-- Fuente pública:
--   https://www.arcgis.com/home/item.html?id=ddca5b69799f47c88f134393c78c07c2
--   FeatureServer Base_SINIESTROS_2020_2025
--
-- Crea la tabla vacía. Las filas las carga:
--   python3 servidor/scripts/cargar_siniestros.py

CREATE TABLE IF NOT EXISTS siniestros (
  fid integer PRIMARY KEY,
  id_siniestro integer,
  anio smallint NOT NULL,
  fecha date NOT NULL,
  dia_semana text,
  mes text,
  hora text,
  hora_aprox smallint,
  region text,
  provincia text,
  comuna text,
  tipo_siniestro text,
  tipo_conaset text,
  zona text,
  causa text,
  causa_nueva text,
  ubicacion text,
  calle_uno text,
  calle_dos text,
  numero double precision,
  ruta text,
  km double precision,
  direccion text,
  fallecidos integer,
  total_lesionados integer,
  graves integer,
  menos_graves integer,
  leves integer,
  siniestro text,
  latitud double precision NOT NULL,
  longitud double precision NOT NULL,
  zona_urbana text,
  atropello integer,
  bicicleta integer,
  motocicleta integer,
  am text,
  geom geometry(Point, 4326) NOT NULL
);

COMMENT ON TABLE siniestros IS
  'Base SINIESTROS 2020-2025 (CONASET). Item ArcGIS ddca5b69799f47c88f134393c78c07c2.';

COMMENT ON COLUMN siniestros.fid IS 'FID del FeatureServer.';
COMMENT ON COLUMN siniestros.id_siniestro IS 'Campo ID de la capa de origen.';
COMMENT ON COLUMN siniestros.tipo_siniestro IS 'Campo TIPO_SINIE.';
COMMENT ON COLUMN siniestros.tipo_conaset IS 'Campo TIPO__CONA.';
COMMENT ON COLUMN siniestros.causa IS 'Campo CAUSA_SINI.';
COMMENT ON COLUMN siniestros.causa_nueva IS 'Campo CAUSA_NUEV.';
COMMENT ON COLUMN siniestros.km IS 'Campo Ubicación (numérico, hito kilométrico).';
COMMENT ON COLUMN siniestros.total_lesionados IS 'Campo TOTAL_LESI.';
COMMENT ON COLUMN siniestros.menos_graves IS 'Campo MENOS_GRAV.';
COMMENT ON COLUMN siniestros.zona_urbana IS 'Campo Zonas_urb_.';
COMMENT ON COLUMN siniestros.motocicleta IS 'Campo Motociclet.';

CREATE INDEX IF NOT EXISTS siniestros_geom_gix ON siniestros USING GIST (geom);
CREATE INDEX IF NOT EXISTS siniestros_anio_idx ON siniestros (anio);
CREATE INDEX IF NOT EXISTS siniestros_comuna_idx ON siniestros (comuna);
CREATE INDEX IF NOT EXISTS siniestros_region_idx ON siniestros (region);

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE siniestros TO sigis;
