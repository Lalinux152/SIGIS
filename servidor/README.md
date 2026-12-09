# Servidor SIGIS

API FastAPI dedicada al funcionamiento de la app. Acá se procesa la conexión con PostgreSQL/PostGIS (base `mapa`). El cliente solo consume HTTP.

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
```

Chequeo rapido de carga:

```bash
PGPASSWORD=sigis psql -h localhost -p 5432 -U sigis -d mapa -P pager=off -c "SELECT count(*) AS siniestros FROM public.siniestros;"
PGPASSWORD=sigis psql -h localhost -p 5432 -U sigis -d mapa -P pager=off -c "SELECT count(*) AS vias, min(length_m) AS min_m, max(length_m) AS max_m FROM red_vial_osm_rm;"
```

## API

```bash
cd servidor
source .venv/bin/activate
uvicorn app.main:app --reload --host 127.0.0.1 --port 8000
```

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
