# SIGIS

Sistema de Integración de GPS con Información de Siniestros.

El repositorio tiene dos partes. La persona usa la app. El servidor procesa la conexión con la base. Se hablan por HTTP: la app llama a la API FastAPI y no abre PostgreSQL.

- `cliente/` — app Flutter (Chrome, Android e iOS) con el mapa de Mapbox.
- `servidor/` — API FastAPI, configuración de la base y el esquema PostGIS (`servidor/sql/`).

La instalación completa está en [instal.md](instal.md).

## Servidor

```bash
cd servidor
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
uvicorn app.main:app --reload --host 127.0.0.1 --port 8000 --no-access-log
```

Antes, la base `mapa` tiene que existir y estar preparada:

```bash
sudo -u postgres psql -d mapa -f servidor/sql/001_postgis.sql
```

La API lee `servidor/.env` (`PGUSER=sigis`, `PGPASSWORD=sigis`). Si ya tienes otro usuario de la base, cámbialo ahí.

http://127.0.0.1:8000/salud tiene que devolver `"ok": true` y el punto.

## Cliente

El SDK de Mapbox corre en Chrome, Android e iOS. En el escritorio Linux no hay mapa nativo; la prueba visual es en el navegador.

```bash
cd cliente
flutter pub get
flutter run -d chrome \
  --dart-define=API_BASE=http://127.0.0.1:8000 \
  --dart-define=ACCESS_TOKEN="$MAPBOX_ACCESS_TOKEN"
```

`ACCESS_TOKEN` es el token público de tu cuenta de Mapbox (`pk...`). Sin ese token la app igual muestra si la API y PostGIS responden; el mapa aparece cuando el token está definido. Para buscar una dirección y trazar cómo llegar, el token también necesita Geocoding API y Directions API.

En un emulador Android la API del host es `http://10.0.2.2:8000`, no `127.0.0.1`.
