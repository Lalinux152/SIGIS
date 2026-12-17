-- Prepara la base "mapa" para la prueba de conexión.
-- Ejecutar como superusuario:
--   sudo -u postgres psql -d mapa -f servidor/sql/001_postgis.sql

CREATE EXTENSION IF NOT EXISTS postgis;

DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'sigis') THEN
    CREATE ROLE sigis LOGIN PASSWORD 'sigis';
  END IF;
END
$$;

GRANT CONNECT ON DATABASE mapa TO sigis;
GRANT USAGE ON SCHEMA public TO sigis;
-- Desde PostgreSQL 15, public ya no permite crear tablas a cualquier rol.
-- Los scripts de carga y de las fases (002 en adelante) crean tablas como sigis.
GRANT CREATE ON SCHEMA public TO sigis;

CREATE TABLE IF NOT EXISTS puntos (
  id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre text NOT NULL,
  geom geometry(Point, 4326) NOT NULL
);

INSERT INTO puntos (nombre, geom)
SELECT
  'Punto de prueba',
  ST_SetSRID(ST_MakePoint(-56.1913, -34.9055), 4326)
WHERE NOT EXISTS (SELECT 1 FROM puntos);

GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO sigis;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO sigis;
