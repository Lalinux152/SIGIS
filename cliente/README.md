# Cliente SIGIS

App Flutter que usa la persona. Muestra el estado de la conexión y el mapa. No habla con PostgreSQL: consulta `GET /salud` en el servidor FastAPI.

La URL del servidor entra por `API_BASE` (por defecto `http://127.0.0.1:8000`). El token público de Mapbox entra por `ACCESS_TOKEN`.

```bash
flutter pub get
flutter run -d chrome \
  --dart-define=API_BASE=http://127.0.0.1:8000 \
  --dart-define=ACCESS_TOKEN="$MAPBOX_ACCESS_TOKEN"
```

El servidor tiene que estar corriendo antes. Cómo levantarlo está en `../servidor/README.md` y la instalación completa en `../instal.md`.

En un emulador Android la API del host es `http://10.0.2.2:8000`.
