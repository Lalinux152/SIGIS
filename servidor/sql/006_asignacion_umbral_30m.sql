-- Paso 3.1 Fase 1: consolidar regla operacional de asignacion (30 m)

DROP VIEW IF EXISTS siniestro_tramo_rm_asignados_30m;
DROP VIEW IF EXISTS siniestros_rm_no_asignados_30m;

CREATE VIEW siniestro_tramo_rm_asignados_30m AS
SELECT *
FROM siniestro_tramo_rm_asignacion
WHERE distancia_m <= 30;

CREATE VIEW siniestros_rm_no_asignados_30m AS
SELECT *
FROM siniestro_tramo_rm_asignacion
WHERE distancia_m > 30;
