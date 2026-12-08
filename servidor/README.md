# Servidor SIGIS

API FastAPI dedicada al funcionamiento de la app. Acá se procesa la conexión con PostgreSQL/PostGIS (base `mapa`). El cliente solo consume HTTP.

- `app/main.py` — aplicación FastAPI. `GET /salud` comprueba Postgres, PostGIS y un punto.
- `sql/001_postgis.sql` — extensión PostGIS, rol `sigis` y tabla `puntos`.
- `.env` — credenciales de la base. El ejemplo está en `.env.example`. No se versiona.

## Base

Desde la raíz del repositorio:

```bash
sudo -u postgres psql -c "CREATE DATABASE mapa;"
sudo -u postgres psql -d mapa -f servidor/sql/001_postgis.sql
```

## API

```bash
cd servidor
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env
uvicorn app.main:app --reload --host 127.0.0.1 --port 8000
```

```bash
curl http://127.0.0.1:8000/salud
```

Tiene que devolver `"ok": true`. La app del cliente se conecta a esa URL con `API_BASE`.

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
