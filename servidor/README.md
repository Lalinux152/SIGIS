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
