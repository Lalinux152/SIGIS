-- Índice híbrido para la app: Fase 1 en toda la red + pronóstico de Fase 3 donde existe.
--
-- Fase 1 (indice_tramo_ventana_rm) cubre todos los tramos de la RM, pero es estático.
-- El pronóstico de Fase 3 (indice_dinamico_pronostico_rm) cubre solo las series con
-- siniestros previos y ordena mejor el riesgo del mes siguiente.
--
-- Regla: en cada clase de vía, tipo de día y franja, los tramos con pronóstico conservan
-- el conjunto de valores de Fase 1 que ya tenían (indice_0_1 y pr_clase), pero repartido
-- según el orden del pronóstico: el tramo con mayor pronóstico recibe el mayor valor de
-- Fase 1 del grupo, el segundo el segundo, y así. Así la escala, los umbrales de nivel y
-- la cantidad de tramos por nivel en el mapa no cambian; cambia qué tramos son los más
-- riesgosos dentro de los que tienen historial. El resto de la red queda igual que Fase 1.
--
-- Lo ejecuta scripts/publicar_pronostico_fase3.py después de publicar el pronóstico.

DROP TABLE IF EXISTS indice_hibrido_tramo_ventana_rm;

CREATE TABLE indice_hibrido_tramo_ventana_rm AS
WITH con_pronostico AS (
  SELECT
    i.tramo_id,
    i.tipo_dia,
    i.franja_horaria,
    i.clase_via_preliminar,
    p.pred,
    p.indice_dinamico_0_1,
    p.periodo_objetivo,
    p.version_modelo,
    ROW_NUMBER() OVER (
      PARTITION BY i.clase_via_preliminar, i.tipo_dia, i.franja_horaria
      ORDER BY p.pred DESC, i.indice_0_1 DESC, i.tramo_id
    ) AS rango_modelo,
    ROW_NUMBER() OVER (
      PARTITION BY i.clase_via_preliminar, i.tipo_dia, i.franja_horaria
      ORDER BY i.indice_0_1 DESC, i.tramo_id
    ) AS rango_fase1,
    i.indice_0_1,
    i.pr_clase
  FROM indice_tramo_ventana_rm i
  JOIN indice_dinamico_pronostico_rm p
    ON p.tramo_id = i.tramo_id
   AND p.tipo_dia = i.tipo_dia
   AND p.franja_horaria = i.franja_horaria
),
reasignado AS (
  SELECT
    m.tramo_id,
    m.tipo_dia,
    m.franja_horaria,
    f.indice_0_1,
    f.pr_clase,
    m.indice_dinamico_0_1,
    m.periodo_objetivo,
    m.version_modelo
  FROM con_pronostico m
  JOIN con_pronostico f
    ON f.clase_via_preliminar = m.clase_via_preliminar
   AND f.tipo_dia = m.tipo_dia
   AND f.franja_horaria = m.franja_horaria
   AND f.rango_fase1 = m.rango_modelo
),
base AS (
  SELECT
    i.tramo_id,
    i.osm_way_id,
    i.highway,
    i.clase_via_preliminar,
    i.tipo_dia,
    i.franja_horaria,
    i.length_m,
    i.siniestros_n,
    i.severidad_total,
    COALESCE(r.indice_0_1, i.indice_0_1) AS indice_0_1,
    COALESCE(r.pr_clase, i.pr_clase) AS pr_clase,
    i.indice_0_1 AS indice_fase1_0_1,
    i.nivel_4 AS nivel_4_fase1,
    r.indice_dinamico_0_1,
    r.periodo_objetivo AS periodo_pronostico,
    CASE WHEN r.tramo_id IS NULL THEN 'historico' ELSE 'dinamico' END AS fuente,
    COALESCE(r.version_modelo, i.version_indice) AS version
  FROM indice_tramo_ventana_rm i
  LEFT JOIN reasignado r
    ON r.tramo_id = i.tramo_id
   AND r.tipo_dia = i.tipo_dia
   AND r.franja_horaria = i.franja_horaria
)
SELECT
  b.*,
  ROUND(100 * b.indice_0_1::numeric, 2) AS indice_0_100,
  -- Mismos umbrales que Fase 1 (013).
  CASE
    WHEN b.pr_clase >= 0.90 THEN 'muy_alto'
    WHEN b.pr_clase >= 0.75 THEN 'alto'
    WHEN b.pr_clase >= 0.50 THEN 'moderado'
    ELSE 'bajo'
  END AS nivel_4,
  CASE
    WHEN b.pr_clase >= 0.75 THEN 'alto'
    WHEN b.pr_clase >= 0.50 THEN 'medio'
    ELSE 'bajo'
  END AS nivel_3
FROM base b;

ALTER TABLE indice_hibrido_tramo_ventana_rm
  ADD PRIMARY KEY (tramo_id, tipo_dia, franja_horaria);
CREATE INDEX indice_hibrido_tramo_ventana_rm_idx
  ON indice_hibrido_tramo_ventana_rm (tipo_dia, franja_horaria, indice_0_1 DESC);
CREATE INDEX indice_hibrido_tramo_ventana_rm_nivel4_idx
  ON indice_hibrido_tramo_ventana_rm (nivel_4);

ANALYZE indice_hibrido_tramo_ventana_rm;
