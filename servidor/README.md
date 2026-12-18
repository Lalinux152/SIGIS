# Servidor SIGIS

API FastAPI dedicada al funcionamiento de la app. Aquí se procesa la conexión con PostgreSQL/PostGIS (base `mapa`). El cliente solo consume HTTP.

- `app/main.py` — aplicación FastAPI. `GET /salud` comprueba Postgres, PostGIS y un punto.
- `sql/001_postgis.sql` — extensión PostGIS, rol `sigis` y tabla `puntos`.
- `.env` — credenciales de la base. El ejemplo está en `.env.example`. No se versiona.

## Instalacion base

Desde la raíz del repositorio:

```bash
sudo -u postgres psql -c "CREATE DATABASE mapa;"
sudo -u postgres psql -d mapa -f servidor/sql/001_postgis.sql
cd servidor
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env
```

## Carga de datos

```bash
cd servidor
source .venv/bin/activate
python scripts/cargar_siniestros.py
python scripts/cargar_red_vial_rm_geofabrik.py
python scripts/cargar_limites_velocidad_rm.py
```

Chequeo rapido de carga:

```bash
PGPASSWORD=sigis psql -h localhost -p 5432 -U sigis -d mapa -P pager=off -c "SELECT count(*) AS siniestros FROM public.siniestros;"
PGPASSWORD=sigis psql -h localhost -p 5432 -U sigis -d mapa -P pager=off -c "SELECT count(*) AS vias, min(length_m) AS min_m, max(length_m) AS max_m FROM red_vial_osm_rm;"
PGPASSWORD=sigis psql -h localhost -p 5432 -U sigis -d mapa -P pager=off -c "SELECT fuente, count(*) FROM limite_velocidad_calle_rm GROUP BY fuente ORDER BY 2 DESC;"
```

`cargar_limites_velocidad_rm.py` deja en `limite_velocidad_calle_rm` el límite de cada calle de la Región Metropolitana. Si OpenStreetMap trae `maxspeed`, se usa ese valor. Si no, queda el límite legal de CONASET: 50 km/h en zona urbana, 100 km/h en zona rural y 120 km/h en vía rural de dos o más pistas por sentido.

```bash
curl "http://127.0.0.1:8000/velocidad/limite?lng=-70.648&lat=-33.438"
```

## API

```bash
cd servidor
source .venv/bin/activate
uvicorn app.main:app --reload --host 127.0.0.1 --port 8000 --no-access-log
```

`--no-access-log` evita que las posiciones de los usuarios (van en la URL, p. ej. `/velocidad/limite?lng=...&lat=...`) queden en el registro de acceso.

```bash
curl http://127.0.0.1:8000/salud
```

Tiene que devolver `"ok": true`. La app del cliente se conecta a esa URL con `API_BASE`.

## Replica en otro equipo (companero)

Para dejar otro equipo igual al tuyo, seguir este orden:

1. Clonar el repositorio y entrar a `SIGIS`.
2. Ejecutar `Instalacion base`.
3. Ejecutar `Carga de datos`.
4. Ejecutar `API`.
5. Validar usando los comandos ya definidos en `API` y `Carga de datos`.

## Endpoints de siniestros

### Listado simple (tabla/filtros)

```bash
curl "http://127.0.0.1:8000/siniestros/listado?anio=2024&comuna=Temuco&limit=50&offset=0"
```

Parámetros:

- `anio` (opcional): 2020..2025
- `comuna` (opcional): coincidencia exacta
- `limit` (opcional): 1..5000 (default 500)
- `offset` (opcional): paginación (default 0)

### Resumen para dashboard

```bash
curl "http://127.0.0.1:8000/siniestros/resumen?anio=2024"
```

Devuelve:

- total y rango
- top 10 comunas
- serie mensual
- top 10 causas

### GeoJSON para mapa (con agrupación por zoom)

```bash
curl "http://127.0.0.1:8000/siniestros?oeste=-74&sur=-56&este=-66&norte=-17&zoom=4"
```

Parámetros:

- `oeste`, `sur`, `este`, `norte`: límites de la vista
- `zoom`: nivel 0..22

### Resumen para el panel de zona

```bash
curl "http://127.0.0.1:8000/siniestros/zona/resumen?lng=-70.6&lat=-33.4&cuadra_id=44694"
```

Con `cuadra_id` resume los siniestros a menos de 22 m de esa cuadra de `cuadras_rm`, la misma regla de `cantidad` en las cuadras pintadas: la frecuencia coincide con el título de la cuadra. Sin `cuadra_id` usa un círculo de `radio_m` (100-5000) alrededor de `lng`/`lat`. Devuelve `alcance` (`cuadra` o `radio`), `anio_desde`, `anio_hasta`, `frecuencia`, `tipo_predominante`, `causa_principal` y `horarios_mayor_riesgo`. Las cuadras pintadas llevan su `cuadra_id`.

## Endpoint de indice (ya implementado)

### Tramos con indice por ventana temporal

```bash
curl "http://127.0.0.1:8000/indice?tipo_dia=laboral&franja_horaria=06_11&nivel=alto&oeste=-71.0&sur=-33.9&este=-70.3&norte=-33.2&limit=2000"
```

Parámetros:

- `tipo_dia`: `laboral` o `fin_semana`
- `franja_horaria`: `06_11`, `12_17`, `18_21`, `22_05`
- También acepta alias: `manana`, `tarde`, `noche`, `madrugada`
- `nivel` (opcional): `bajo`, `medio`, `moderado`, `alto`, `muy_alto`
- `tipo` (opcional): solo tramos donde predomina ese tipo de siniestro: `colision`, `choque`, `atropello`, `volcadura`, `caida`, `incendio`, `otro`
- `oeste`, `sur`, `este`, `norte`: bbox de consulta
- `limit`: 1..20000

Devuelve `FeatureCollection` de tramos (LineString/MultiLineString) con:

- `indice_0_1`, `indice_0_100`
- `nivel_4`, `nivel_3`
- `clase_via_preliminar`, `siniestros_n`, etc.
- `tipo_predominante`, `tipo_predominante_n`, `siniestros_total_tramo`: tipo de siniestro más frecuente del tramo en 2022-2025 (tabla `perfil_siniestro_tramo_rm`, `sql/025_perfil_siniestro_tramo_rm.sql`). Si la tabla no existe, vienen vacíos y el filtro `tipo` responde con error.

### Perfil de siniestros por tramo (tipo y zona)

`sql/025_perfil_siniestro_tramo_rm.sql` arma `perfil_siniestro_tramo_rm` con dos datos por tramo, sacados de los siniestros asignados a 30 m:

- **Tipo predominante** (`tipo_conaset`): alimenta la capa del mapa por tipo (`/indice`).
- **Zona predominante** (`urbana` o `rural`, según el campo `zona` de Carabineros): decide a qué distancia avisa la app de una zona de riesgo en la ruta (`/rutas/opciones`, campo `zona` de cada tramo). Las autopistas (`motorway`) se marcan `autopista`. La app avisa a 400 m en zona urbana y a 1,5 km en zona rural y autopista (anteproyecto: 300-500 m y 1-2 km).

No se usa `clase_via_preliminar` para esto porque en `sql/004` la clase `rural` es toda vía principal (`trunk`, `primary`, `secondary`, `tertiary`) esté donde esté. De los siniestros en vías de clase `rural`, 53.788 están en zona URBANA según Carabineros y 1.830 en RURAL.

`/rutas/opciones` también entrega `siniestros` por tramo: la suma de `siniestros_total` de los tramos de la red que recorre (0 si no tienen; null sin la tabla). Un tramo puede ser de riesgo medio o alto con 0 siniestros, porque el índice suma el entorno de la vía (`sql/012`). La ventana del índice (`tipo_dia`, `franja_horaria`) se elige con la hora de Santiago (`ZoneInfo("America/Santiago")`, de ahí `tzdata` en `requirements.txt`), no con el reloj del servidor.

Se ejecuta al final de `scripts/ejecutar_fase1_rm.sh`. Para crearla sola:

```bash
psql -d mapa -f servidor/sql/025_perfil_siniestro_tramo_rm.sql
```

### Resumen del indice para dashboard

```bash
curl "http://127.0.0.1:8000/indice/resumen?tipo_dia=laboral&franja_horaria=06_11"
```

Devuelve:

- base estadistica (`total`, `promedio`, `mediana`, `maximo`)
- distribucion por `nivel_4` y `nivel_3`
- resumen por clase de via (`por_clase`)
- `top_tramos` (top 20 por indice)

## Red vial OSM (Region Metropolitana)

Para construir el indice por segmento, primero hay que cargar la red vial de la RM.

Metodo recomendado (estable): Geofabrik (shapefile Chile) + recorte por bbox RM.

Este paso ya está incluido en `Carga de datos`.

Este script descarga `chile-latest-free.shp.zip`, extrae `roads` y carga
la tabla `red_vial_osm_rm` con indices y largo en metros.

El script `scripts/cargar_red_vial_rm.py`:

- descarga vias desde Overpass (OpenStreetMap),
- crea/recarga la tabla `red_vial_osm_rm`,
- calcula largo en metros e indices espaciales.

Overpass puede fallar por limites/bloqueos de IP. Si eso pasa, usar el
metodo Geofabrik de arriba.

Ejecucion:

```bash
cd servidor
source .venv/bin/activate
python scripts/cargar_red_vial_rm.py
```

Chequeo rapido:

```bash
PGPASSWORD=sigis psql -h localhost -p 5432 -U sigis -d mapa -P pager=off -c "SELECT count(*) AS vias, min(length_m) AS min_m, max(length_m) AS max_m FROM red_vial_osm_rm;"
```

## Estado Fase 1 (indice contextualizado)

Implementado (ya hecho):

- Base RM 2022-2025 preparada (excluye 2020-2021 para parametros base).
- Red vial OSM RM cargada y clasificacion preliminar por clase de via.
- Asignacion siniestro-tramo por vecino mas cercano con umbral operativo 30 m.
- Features por tramo-ventana construidas (H/F/Vu base).
- Multiplicadores `tau` por clase y ventana.
- Parametros de normalizacion por clase (`p01/p99`) y versionado base.
- Componente `E` (entorno) operacional por tramo, normalizado por clase.
- Indice final por tramo-ventana en escala 0-1 con `H/F/Vu/E` y pesos por clase.
- Niveles de riesgo para app (`nivel_4` y `nivel_3`).
- Endpoint API `/indice` para consumo directo de frontend.

Scripts/SQL involucrados:

- `servidor/sql/003_base_fase1_rm.sql`
- `servidor/sql/004_clasificar_red_vial_rm.sql`
- `servidor/sql/005_asignar_siniestros_a_tramos_rm.sql`
- `servidor/sql/006_asignacion_umbral_30m.sql`
- `servidor/sql/007_features_tramo_ventana_rm.sql`
- `servidor/sql/008_features_tramo_ventana_completo_rm.sql`
- `servidor/sql/009_tau_clase_ventana_rm.sql`
- `servidor/sql/010_parametros_normalizacion_rm.sql`
- `servidor/sql/011_indice_final_tramo_ventana_rm.sql`
- `servidor/sql/012_entorno_tramo_rm.sql`
- `servidor/sql/013_indice_final_con_e_y_niveles_rm.sql`
- `servidor/sql/025_perfil_siniestro_tramo_rm.sql` (tipo y zona predominantes por tramo, para la app)

## Cierre reproducible Fase 1

Para cerrar Fase 1 en una maquina (ejecucion + validacion + reporte):

```bash
cd servidor
./scripts/ejecutar_fase1_rm.sh
```

Para solo validar (sin recalcular 003..013):

```bash
cd servidor
./scripts/validar_fase1_rm.sh
```

Salida esperada:

- imprime chequeos de existencia de tablas/vistas clave
- imprime conteos base, cobertura de asignacion 30m, rango del indice y niveles
- genera un reporte en `servidor/reports/fase1_validacion_YYYYMMDD_HHMMSS.txt`

Archivos de cierre:

- `servidor/scripts/ejecutar_fase1_rm.sh`
- `servidor/scripts/validar_fase1_rm.sh`
- `servidor/sql/014_validacion_fase1_rm.sql`

## Perfeccionamiento Fase 1 (paso 1)

Sensibilidad implementada ahora:

- Pesos de severidad: A (10/5/3/1), B (30/10/3/1), C (1/1/1/1)
- Umbral de asignacion: 15, 30 y 50 metros

Ejecucion:

```bash
cd servidor
./scripts/ejecutar_sensibilidad_1.sh
```

Salida:

- tabla `fase1_sensibilidad_pesos_umbral_resumen`
- reporte en `servidor/reports/fase1_sensibilidad1_YYYYMMDD_HHMMSS.txt`

Archivos de este paso:

- `servidor/sql/015_sensibilidad_1_pesos_umbral_rm.sql`
- `servidor/scripts/ejecutar_sensibilidad_1.sh`

## Perfeccionamiento Fase 1 (paso 2)

Sensibilidad implementada ahora:

- normalizacion alternativa `minmax_directa`
- variante `log_p01p99_shrink` (shrinkage simple en H y F)
- comparacion contra `base_actual` con:
	- deltas de promedio y p95 del indice
	- delta de cantidad de tramos alto/muy_alto

Ejecucion:

```bash
cd servidor
./scripts/ejecutar_sensibilidad_2.sh
```

Salida:

- tabla `fase1_sensibilidad_norm_suav_detalle`
- tabla `fase1_sensibilidad_norm_suav_resumen`
- reporte en `servidor/reports/fase1_sensibilidad2_YYYYMMDD_HHMMSS.txt`

Archivos de este paso:

- `servidor/sql/016_sensibilidad_2_normalizacion_suavizado_rm.sql`
- `servidor/scripts/ejecutar_sensibilidad_2.sh`

## Perfeccionamiento Fase 1 (paso 3)

Auditoria de completitud de variables de entorno por clase (`urbana`, `rural`, `autopista`).

Ejecucion:

```bash
cd servidor
./scripts/ejecutar_auditoria_entorno_rm.sh
```

Salida:

- tabla `fase1_auditoria_completitud_entorno_detalle`
- tabla `fase1_auditoria_completitud_entorno_resumen`
- reporte en `servidor/reports/fase1_auditoria_entorno_YYYYMMDD_HHMMSS.txt`

Archivos de este paso:

- `servidor/sql/017_auditoria_completitud_entorno_rm.sql`
- `servidor/scripts/ejecutar_auditoria_entorno_rm.sh`

## Evidencia para informe (paso 4)

Documento final completado con resultados reales:

- `servidor/docs/evidencia_fase1_20261209.md`

Plantilla base (opcional, para futuras iteraciones):

- `servidor/docs/plantilla_evidencia_fase1.md`

## Fase 3 (indice dinamico con machine learning)

Objetivo:

- Entrenar un modelo de riesgo dinamico por tramo con historial georreferenciado disponible (actualmente 2020-2025).
- Usar la base de Fase 1 (`red_vial_osm_rm_clasificada`, componente `E`, ventanas por tipo de dia/franja).

Pipeline implementado:

- `servidor/sql/018_fase3_dataset_ml_rm.sql`
	- crea vista `siniestros_rm_ml_base` (2020+)
	- crea asignacion `siniestro_tramo_rm_asignacion_ml`
	- crea dataset `fase3_tramo_mes_dataset_rm` con lags/rolling y target a mes siguiente
- `servidor/scripts/entrenar_indice_dinamico_ml.py`
	- entrena modelo `HistGradientBoostingRegressor(poisson)` con seleccion de configuracion orientada a ranking/estabilidad (v3)
	- compara `global` vs `por_clase` y escenarios pandemia (`exclude_pandemia`, `downweight_pandemia`)
	- valida en el ultimo anio disponible (split temporal automatico)
	- prioriza `capture_top10_mean` y `capture_top10_min` en validacion temporal
	- guarda artefacto en `servidor/modelos/indice_dinamico_v3.joblib`
	- publica scoring en tabla `indice_dinamico_tramo_mes_rm`
- `servidor/scripts/ejecutar_fase3_ml.sh`
	- ejecuta SQL + entrenamiento + reporte resumen

Ejecucion:

```bash
cd servidor
source .venv/bin/activate
pip install -r requirements.txt
./scripts/ejecutar_fase3_ml.sh
```

Salida esperada:

- tabla `fase3_tramo_mes_dataset_rm`
- tabla `indice_dinamico_tramo_mes_rm`
- modelo `servidor/modelos/indice_dinamico_v3.joblib`
- metricas `servidor/reports/fase3_ml_metricas_YYYYMMDD_HHMMSS.json`
- resumen `servidor/reports/fase3_ml_resumen_YYYYMMDD_HHMMSS.txt`

Nuevos endpoints API:

```bash
curl "http://127.0.0.1:8000/indice/dinamico/resumen?tipo_dia=laboral&franja_horaria=06_11&periodo=2024-12"
curl "http://127.0.0.1:8000/indice/dinamico?tipo_dia=laboral&franja_horaria=06_11&periodo=2024-12&nivel=alto&oeste=-71.0&sur=-33.9&este=-70.3&norte=-33.2&limit=2000"
```

Notas metodologicas:

- Si en `public.siniestros` no existen anos 2017-2019 georreferenciados, el pipeline usa el historial georreferenciado disponible (2020+).
- El pipeline es compatible con datos nuevos: al cargar nuevos anios en `siniestros`, el dataset y la validacion temporal se actualizan automaticamente.
- Para reducir sesgo por pandemia, el entrenamiento evalua escenarios de exclusión o subponderacion de 2020-2021 y selecciona automaticamente el mas robusto en validacion temporal.
- El indice dinamico queda normalizado por grupo (`periodo_objetivo`, `clase_via_preliminar`, `tipo_dia`, `franja_horaria`) para mantener comparabilidad operativa con la logica de niveles usada en Fase 1.
- Se incorpora estabilidad operativa mensual/franja con metrica de captura top-10 por segmento temporal (`capture_top10_by_periodo_franja_eval`).

Estado de cierre Fase 3 (v3, corrida 2026-12-09 13:58):

- cobertura temporal efectiva del dataset: 2020-02 a 2025-12 (segun datos cargados)
- filas dataset/score: 54202 / 54202
- configuracion seleccionada: `global` + `exclude_pandemia`
- MAE / RMSE (eval anual): 0.1658 / 0.3135
- baseline lag-1 (MAE / RMSE): 0.4283 / 0.7064
- mejora vs baseline: 61.29% (MAE) y 55.62% (RMSE)
- captura top-10 (eval anual): 0.1175 (lift 1.175x sobre azar)
- estabilidad top-10 (mes/franja):
	- min: 0.0952
	- p25: 0.1059
	- std: 0.0174
	- porcentaje >= 0.11: 63.54% (umbral objetivo operacional: 70%)

Alcance declarado:

- Fase 3 queda cerrada como modelo dinamico operacional por tramo con datos georreferenciados 2020-2025.
- La extension 2017-2019 requiere microdato georreferenciable (o proceso de geocodificacion documentado) para incorporacion completa al entrenamiento espacial.
- La optimizacion de estabilidad queda en mejora continua (brecha actual en umbral 70% de captura top-10 por mes/franja).
