# Instalación de SIGIS

Guía para probar en otra máquina la cadena mínima. El repo tiene dos partes: `cliente/` (app Flutter con Mapbox) y `servidor/` (API FastAPI más el esquema de PostgreSQL/PostGIS, base `mapa`). La app se conecta al servidor por HTTP y no abre la base.

Probado en Ubuntu 24.04 con PostgreSQL 16, PostGIS 3.4, Python 3.12 y Flutter 3.47 (Dart 3.13).

## Qué hace falta

- Linux con `sudo` (los comandos de paquetes son de Ubuntu o Debian).
- PostgreSQL 16 y PostGIS 3.
- Python 3.12 o superior, con el módulo `venv`.
- Flutter stable con Dart 3.13 o superior. El `pubspec.yaml` de la app pide `sdk: ^3.13.5`.
- Google Chrome, para ver el mapa. El SDK de Mapbox funciona en Chrome, Android e iOS. En el escritorio Linux no hay mapa nativo.
- Un token público de Mapbox (`pk...`) si quieres ver el mapa. Sin token igual se puede comprobar la API y PostGIS. Se crea en https://account.mapbox.com/access-tokens/. Para buscar direcciones y calcular rutas, el token tiene que incluir Geocoding API y Directions API.

## 1. Clonar el proyecto

```bash
git clone https://github.com/Lalinux152/SIGIS.git
cd SIGIS
```

## 2. PostgreSQL y PostGIS

```bash
sudo apt update
sudo apt install postgresql postgresql-16-postgis-3 postgresql-client python3 python3-venv
```

Comprueba que el servicio acepta conexiones:

```bash
pg_isready
```

Tiene que decir `accepting connections`. Si no arranca:

```bash
sudo systemctl enable --now postgresql
```

Crea la base y preparala. El script activa PostGIS, crea el rol local `sigis` con contraseña `sigis` y carga un punto de prueba.

```bash
sudo -u postgres psql -c "CREATE DATABASE mapa;"
sudo -u postgres psql -d mapa -f servidor/sql/001_postgis.sql
```

`CREATE DATABASE` falla si `mapa` ya existe. En ese caso sigue con el segundo comando.

El usuario de Linux no es un rol de PostgreSQL. La API entra con `sigis`, no con tu usuario del sistema.

## 3. Servidor (API FastAPI)

El servidor vive en `servidor/`. Ahí está la API, el `.env` y el esquema SQL. El cliente no entra a la base.

```bash
cd servidor
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env
uvicorn app.main:app --reload --host 127.0.0.1 --port 8000 --no-access-log
```

`.env` queda así:

```text
PGHOST=localhost
PGPORT=5432
PGDATABASE=mapa
PGUSER=sigis
PGPASSWORD=sigis
```

con esa terminal abierta. En otra:

```bash
curl http://127.0.0.1:8000/salud
```

Tiene que devolver `"ok": true`, la versión de PostGIS y un punto con latitud y longitud. El punto de prueba está en `-34.9055, -56.1913`. Para usar otro lugar, cámbialo en `servidor/sql/001_postgis.sql` y vuelve a ejecutar el script.

## 4. Cliente (app Flutter)

La app vive en `cliente/`. Se conecta al servidor por `API_BASE`.

Instala Flutter stable si todavía no está, y déjalo en el `PATH`. Comprobación:

```bash
flutter --version
```

El token público no se guarda en el repositorio. En bash:

```bash
echo 'export MAPBOX_ACCESS_TOKEN="pk.TU_TOKEN"' >> ~/.bashrc
source ~/.bashrc
```

En otra terminal, desde la raíz del proyecto:

```bash
cd cliente
flutter pub get
flutter run -d chrome \
  --dart-define=API_BASE=http://127.0.0.1:8000 \
  --dart-define=ACCESS_TOKEN="$MAPBOX_ACCESS_TOKEN"
```

La pantalla tiene que decir que la API, PostgreSQL y PostGIS responden, y mostrar el mapa centrado en el punto. Sin `ACCESS_TOKEN` la tarjeta de conexión funciona igual y el mapa muestra que falta el token.

En un emulador Android la API del host no es `127.0.0.1`. Usa:

```bash
flutter run \
  --dart-define=API_BASE=http://10.0.2.2:8000 \
  --dart-define=ACCESS_TOKEN="$MAPBOX_ACCESS_TOKEN"
```

## Si algo no conecta

| Qué ves | Qué hacer |
| --- | --- |
| `role "..." does not exist` al usar `psql` sin `-U` | Entra con `sudo -u postgres psql`. El usuario de Linux no existe en PostgreSQL. |
| `/salud` dice `password authentication failed for user "sigis"` | No se corrió `servidor/sql/001_postgis.sql`, o `servidor/.env` no coincide con el rol. |
| `/salud` dice que falta PostGIS o la tabla `puntos` | Vuelve a ejecutar `sudo -u postgres psql -d mapa -f servidor/sql/001_postgis.sql`. |
| La app dice que no llega a la API | La API tiene que estar en el puerto 8000. En el emulador Android usa `10.0.2.2`, no `127.0.0.1`. |
| La conexión está bien y no hay mapa | Falta `ACCESS_TOKEN`, o la app se abrió en el escritorio Linux. Córrela en Chrome, Android o iOS. |
| `address already in use` en el puerto 8000 | Ya hay una API corriendo. Ciérrala o usa otro puerto y el mismo valor en `API_BASE`. |
