# SIGIS

Sistema de Integración de GPS con Información de Siniestros (SIGIS).

Esta base comprueba la cadena mínima: PostgreSQL/PostGIS en la base `mapa`, una API Python y la app Flutter con el SDK de Mapbox.

## 1. Base de datos

El usuario de Linux no es un rol de PostgreSQL. El script crea el rol local `sigis`, activa PostGIS y carga un punto de prueba. Va a pedir la contraseña de sudo:

```bash
sudo -u postgres psql -d mapa -f sql/001_postgis.sql
```

La API lee `backend/.env` (`PGUSER=sigis`, `PGPASSWORD=sigis`). Si ya tenés otro usuario de la base, cambialo ahí.

## 2. API

```bash
cd backend
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
uvicorn app.main:app --reload --host 127.0.0.1 --port 8000
```

http://127.0.0.1:8000/salud tiene que devolver `"ok": true` y el punto.

## 3. App

El SDK de Mapbox corre en Chrome, Android e iOS. En el escritorio Linux no hay mapa nativo; la prueba visual es en el navegador.

```bash
cd mobile
flutter pub get
flutter run -d chrome \
  --dart-define=API_BASE=http://127.0.0.1:8000 \
  --dart-define=ACCESS_TOKEN="$MAPBOX_ACCESS_TOKEN"
```

`ACCESS_TOKEN` es el token público de tu cuenta de Mapbox (`pk...`). Sin ese token la app igual muestra si la API y PostGIS responden; el mapa aparece cuando el token está definido.

En un emulador Android la API del host es `http://10.0.2.2:8000`, no `127.0.0.1`. 
