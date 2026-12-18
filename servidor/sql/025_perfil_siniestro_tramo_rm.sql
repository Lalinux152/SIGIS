-- Perfil de siniestros por tramo (RM 2022-2025): tipo y zona predominantes.
--
-- Anteproyecto 4.2:
--   * La capa de zonas de riesgo se clasifica por nivel de peligrosidad y por
--     tipo de siniestro predominante. El nivel viene del índice; esta tabla
--     agrega el tipo (lo usa GET /indice).
--   * El radio de las alertas depende del contexto: 300-500 m en zona urbana y
--     1-2 km en zona rural y autopista. Esta tabla agrega la zona urbana/rural
--     que registró Carabineros (lo usa GET /rutas/opciones).
--
-- Por qué la zona de Carabineros y no clase_via_preliminar: en sql/004 la
-- clase 'rural' agrupa trunk/primary/secondary/tertiary donde sea que estén,
-- así que la Alameda queda como 'rural'. De los siniestros en vías de clase
-- 'rural', 53.788 están registrados en zona URBANA y 1.830 en RURAL.
--
-- Usa la misma asignación siniestro -> tramo que la Fase 1 (umbral de 30 m,
-- sql/006) y la categoría tipo_conaset (colisión, choque, atropello,
-- volcadura, caída, incendio, otro tipo). Se cuenta sobre todo el período, no
-- por franja: por franja hay muy pocos siniestros por tramo.
--
-- Empates de tipo: gana el de más fallecidos y lesionados; si siguen
-- empatados, el orden alfabético, para que no cambie entre corridas.
-- Empates de zona: queda URBANA (el radio más corto, el aviso menos invasivo).
--
-- Requiere: siniestro_tramo_rm_asignados_30m (sql/006) y
--           siniestros_rm_2022_2025_base.

DROP TABLE IF EXISTS perfil_siniestro_tramo_rm;

CREATE TABLE perfil_siniestro_tramo_rm AS
WITH asignados AS (
  SELECT
    a.tramo_id,
    COALESCE(NULLIF(TRIM(s.tipo_conaset), ''), 'OTRO TIPO') AS tipo,
    UPPER(TRIM(COALESCE(s.zona, ''))) AS zona,
    COALESCE(s.fallecidos, 0) + COALESCE(s.total_lesionados, 0) AS victimas
  FROM siniestro_tramo_rm_asignados_30m a
  JOIN siniestros_rm_2022_2025_base s
    ON s.fid = a.fid
),
por_tipo AS (
  SELECT tramo_id, tipo, COUNT(*)::int AS n, SUM(victimas)::int AS victimas
  FROM asignados
  GROUP BY tramo_id, tipo
),
tipo_top AS (
  SELECT DISTINCT ON (tramo_id)
    tramo_id,
    tipo AS tipo_predominante,
    n AS tipo_predominante_n
  FROM por_tipo
  ORDER BY tramo_id, n DESC, victimas DESC, tipo
),
por_tramo AS (
  SELECT
    tramo_id,
    COUNT(*)::int AS siniestros_total,
    COUNT(*) FILTER (WHERE zona = 'RURAL')::int AS siniestros_zona_rural
  FROM asignados
  GROUP BY tramo_id
)
SELECT
  t.tramo_id,
  t.tipo_predominante,
  t.tipo_predominante_n,
  p.siniestros_total,
  p.siniestros_zona_rural,
  CASE
    WHEN p.siniestros_zona_rural * 2 > p.siniestros_total THEN 'rural'
    ELSE 'urbana'
  END AS zona_predominante
FROM tipo_top t
JOIN por_tramo p
  ON p.tramo_id = t.tramo_id;

ALTER TABLE perfil_siniestro_tramo_rm ADD PRIMARY KEY (tramo_id);
CREATE INDEX perfil_siniestro_tramo_rm_tipo_idx
  ON perfil_siniestro_tramo_rm (tipo_predominante);

ANALYZE perfil_siniestro_tramo_rm;
