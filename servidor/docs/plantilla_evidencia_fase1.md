# Plantilla de Evidencia - Fase 1 SIGIS

## 1) Version y reproducibilidad
- Commit de referencia:
- Fecha de ejecucion:
- Entorno (host, PostgreSQL, PostGIS):

Comandos ejecutados:
```bash
cd servidor
./scripts/ejecutar_fase1_rm.sh
./scripts/ejecutar_sensibilidad_1.sh
./scripts/ejecutar_sensibilidad_2.sh
./scripts/ejecutar_auditoria_entorno_rm.sh
```

Reportes generados:
- fase1_validacion_YYYYMMDD_HHMMSS.txt
- fase1_sensibilidad1_YYYYMMDD_HHMMSS.txt
- fase1_sensibilidad2_YYYYMMDD_HHMMSS.txt
- fase1_auditoria_entorno_YYYYMMDD_HHMMSS.txt

## 2) Cierre funcional del indice base
Resumen de 014_validacion_fase1_rm.sql:
- Objetos clave presentes:
- Conteo total siniestros:
- Conteo total vias:
- Cobertura asignacion 30m (%):
- Rango del indice [min, max]:
- Nulos/fuera de rango:
- Distribucion niveles:

## 3) Sensibilidad 1 (pesos y umbral)
Escenarios: A/B/C x 15/30/50m

Hallazgos principales:
- Cambio de cobertura por umbral:
- Cambio de severidad total asignada por esquema de pesos:
- Escenario base usado para comparacion: A + 30m

Tabla resumen (copiar de fase1_sensibilidad1):
- esquema_pesos
- umbral_m
- pct_asignados
- severidad_total_asignada
- delta_severidad_vs_base

## 4) Sensibilidad 2 (normalizacion/suavizado)
Escenarios:
- base_actual
- minmax_directa
- log_p01p99_shrink

Hallazgos principales:
- Delta promedio del indice vs base:
- Delta p95 vs base:
- Delta tramos alto/muy_alto vs base:

Tabla resumen (copiar de fase1_sensibilidad2):
- escenario
- promedio
- p95
- n_alto_muy_alto
- delta_promedio_vs_base
- delta_p95_vs_base
- delta_altos_vs_base

## 5) Auditoria de variables de entorno por clase
Fuente: 017_auditoria_completitud_entorno_rm.sql

Hallazgos principales:
- Variables con completitud alta (>=80%):
- Variables con completitud media (50-79%):
- Variables con completitud baja (<50%):
- Variables recomendadas para version productiva de E:

Tabla resumen:
- variable
- pct_no_nulo_promedio
- pct_no_nulo_min
- pct_no_nulo_max
- completitud_global

## 6) Decision de cierre Fase 1
- Estado: [cerrada / cerrada con salvedades]
- Parametros congelados:
- Supuestos vigentes:
- Limitaciones declaradas:
- Proximo paso (Fase 2 / ML):

## 7) Anexos
- Capturas de endpoints:
  - /salud
  - /indice/resumen
- Referencia a scripts SQL y bash usados.
