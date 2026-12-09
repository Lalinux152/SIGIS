# Evidencia de Funcionamiento - Fase 1 SIGIS

## 1) Version y reproducibilidad
- Commit de referencia (cierre base + perfeccionamiento):
  - `9ce0afd` chore(fase1): automatizar cierre y validacion reproducible
  - `15577cd` feat(fase1): agregar sensibilidades de pesos/umbral y normalizacion
  - `479ef89` feat(fase1): agregar auditoria de entorno y plantilla de evidencia
- Fecha de ejecucion: 2026-12-08 a 2026-12-09
- Entorno:
  - PostgreSQL 16.16
  - PostGIS 3.4.2
  - Base: `mapa`
  - Usuario: `sigis`

Comandos ejecutados:
```bash
cd servidor
./scripts/ejecutar_fase1_rm.sh
./scripts/ejecutar_sensibilidad_1.sh
./scripts/ejecutar_sensibilidad_2.sh
./scripts/ejecutar_auditoria_entorno_rm.sh
```

Reportes generados:
- `servidor/reports/fase1_validacion_20261208_231840.txt`
- `servidor/reports/fase1_sensibilidad1_20261208_233323.txt`
- `servidor/reports/fase1_sensibilidad2_20261209_001056.txt`
- `servidor/reports/fase1_auditoria_entorno_20261209_001959.txt`

## 2) Cierre funcional del indice base
Fuente: `014_validacion_fase1_rm.sql`

- Objetos clave presentes: OK (`siniestros`, `red_vial_osm_rm`, `red_vial_osm_rm_clasificada`, `siniestro_tramo_rm_asignacion`, `indice_features_tramo_ventana_rm`, `indice_features_tramo_ventana_rm_completo`, `indice_tau_clase_ventana_rm`, `indice_parametros_normalizacion_rm`, `indice_entorno_tramo_rm`, `indice_tramo_ventana_rm`).
- Conteo total siniestros: 436,521
- Conteo total vias: 394,131
- Vias clasificadas: 292,890
- Cobertura asignacion 30m: 98.04% (82,589 asignados; 1,654 no asignados)
- Rango del indice: [0.0000, 0.9376]
- Nulos/fuera de rango: 0 nulos, 0 fuera de [0,1], 0 nulos en `e_norm`
- Distribucion niveles (`nivel_4`):
  - bajo: 1,523,623
  - moderado: 608,661
  - alto: 53,834
  - muy_alto: 157,002

## 3) Sensibilidad 1 (pesos y umbral)
Escenarios: A/B/C x 15/30/50m

Hallazgos principales:
- Cambio de cobertura por umbral:
  - 15m: 96.16%
  - 30m: 98.04% (base)
  - 50m: 99.01%
- Cambio de severidad total asignada por esquema de pesos:
  - A (10/5/3/1): 77,012 a 79,197
  - B (30/10/3/1): 133,062 a 136,812
  - C (1/1/1/1): 34,676 a 35,676
- Escenario base usado para comparacion: A + 30m

Tabla resumen:

| esquema_pesos | umbral_m | pct_asignados | severidad_total_asignada | delta_severidad_vs_base |
|---|---:|---:|---:|---:|
| A | 15 | 96.16 | 77012.00 | -1446.00 |
| A | 30 | 98.04 | 78458.00 | 0.00 |
| A | 50 | 99.01 | 79197.00 | 739.00 |
| B | 15 | 96.16 | 133062.00 | 54604.00 |
| B | 30 | 98.04 | 135493.00 | 57035.00 |
| B | 50 | 99.01 | 136812.00 | 58354.00 |
| C | 15 | 96.16 | 34676.00 | -43782.00 |
| C | 30 | 98.04 | 35344.00 | -43114.00 |
| C | 50 | 99.01 | 35676.00 | -42782.00 |

## 4) Sensibilidad 2 (normalizacion/suavizado)
Escenarios:
- `base_actual`
- `minmax_directa`
- `log_p01p99_shrink`

Nota metodologica: para asegurar ejecucion estable en entorno local, se uso corrida muestral sistematica (10% de tramos) y comparacion por deltas globales vs base.

Hallazgos principales:
- `log_p01p99_shrink` aumenta promedio global del indice respecto a base (+0.022572).
- `minmax_directa` reduce promedio global frente a base (-0.006580).
- Cambia la masa de tramos `alto/muy_alto` respecto a base:
  - `log_p01p99_shrink`: +2,006
  - `minmax_directa`: +1,532

Tabla resumen:

| escenario | n | min_indice | max_indice | promedio | p95 | n_alto_muy_alto |
|---|---:|---:|---:|---:|---:|---:|
| base_actual | 234008 | 0.000000 | 0.902565 | 0.122749 | 0.758486 | 19365 |
| log_p01p99_shrink | 234008 | 0.004737 | 0.789226 | 0.145321 | 0.621550 | 21371 |
| minmax_directa | 234008 | 0.000000 | 0.764063 | 0.116169 | 0.395341 | 20897 |

## 5) Auditoria de variables de entorno por clase
Fuente: `017_auditoria_completitud_entorno_rm.sql`

Hallazgos principales:
- Variables con completitud alta (>=80%):
  - `highway`, `oneway`, `bridge`, `tunnel`, `length_m` (100%)
- Variables con completitud media (50-79%):
  - `maxspeed` (promedio 50.87%; con heterogeneidad por clase)
- Variables con completitud baja (<50%):
  - `surface`, `lanes`, `lit` (0%)
- Variables recomendadas para version productiva de E (con datos actuales):
  - `maxspeed` (con imputacion), `oneway`, `bridge`, `tunnel`, `highway`

Tabla resumen:

| variable | pct_no_nulo_promedio | pct_no_nulo_min | pct_no_nulo_max | completitud_global |
|---|---:|---:|---:|---|
| oneway | 100.00 | 100.00 | 100.00 | alta |
| length_m | 100.00 | 100.00 | 100.00 | alta |
| bridge | 100.00 | 100.00 | 100.00 | alta |
| tunnel | 100.00 | 100.00 | 100.00 | alta |
| highway | 100.00 | 100.00 | 100.00 | alta |
| maxspeed | 50.87 | 6.45 | 79.65 | media |
| surface | 0.00 | 0.00 | 0.00 | baja |
| lanes | 0.00 | 0.00 | 0.00 | baja |
| lit | 0.00 | 0.00 | 0.00 | baja |

## 6) Decision de cierre Fase 1
- Estado: cerrada con salvedades metodologicas menores.
- Parametros congelados:
  - pesos por clase para H/F/Vu/E
  - normalizacion operativa por clase
  - niveles de riesgo por percent_rank
- Supuestos vigentes:
  - indice interpretado como frecuencia ponderada por severidad (no probabilidad por vehiculo)
  - sin exposicion de flujo vehicular por tramo
  - datos georreferenciados RM 2022-2025 como base segmentada
- Limitaciones declaradas:
  - completitud parcial de `maxspeed` (muy baja en urbana)
  - sin datos operativos para `surface`, `lanes`, `lit` en esta version
  - sensibilidad 2 ejecutada en muestra sistematica 10% para estabilidad de runtime local
- Proximo paso (Fase 2 / ML):
  - integrar validacion predictiva temporal
  - evaluar mejoras de E al incorporar nuevas capas y/o completitud OSM

## 7) Anexos
- Endpoints verificados:
  - `/salud`
  - `/indice/resumen`
- Scripts SQL/Bash usados:
  - `servidor/scripts/ejecutar_fase1_rm.sh`
  - `servidor/scripts/validar_fase1_rm.sh`
  - `servidor/scripts/ejecutar_sensibilidad_1.sh`
  - `servidor/scripts/ejecutar_sensibilidad_2.sh`
  - `servidor/scripts/ejecutar_auditoria_entorno_rm.sh`
  - `servidor/sql/014_validacion_fase1_rm.sql`
  - `servidor/sql/015_sensibilidad_1_pesos_umbral_rm.sql`
  - `servidor/sql/016_sensibilidad_2_normalizacion_suavizado_rm.sql`
  - `servidor/sql/017_auditoria_completitud_entorno_rm.sql`
