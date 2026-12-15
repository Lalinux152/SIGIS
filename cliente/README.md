# Cliente SIGIS

App Flutter que usa la persona. Muestra el estado de la conexión y el mapa. No habla con PostgreSQL: consulta `GET /salud` en el servidor FastAPI.

La URL del servidor entra por `API_BASE` (por defecto `http://127.0.0.1:8000`). El token público de Mapbox entra por `ACCESS_TOKEN`.

Con el mapa se puede buscar una dirección, usar la ubicación del dispositivo y trazar la ruta hasta un lugar o hasta un siniestro. El token público tiene que incluir Geocoding API y Directions API, además de los permisos del mapa. Eso se activa al editar el token en https://account.mapbox.com/access-tokens/. El navegador pide permiso de ubicación cuando tocás "Mi ubicación" o "Cómo llegar".

```bash
flutter pub get
flutter run -d chrome \
  --dart-define=API_BASE=http://127.0.0.1:8000 \
  --dart-define=ACCESS_TOKEN="$MAPBOX_ACCESS_TOKEN"
```

El servidor tiene que estar corriendo antes. Cómo levantarlo está en `../servidor/README.md` y la instalación completa en `../instal.md`.

En un emulador Android la API del host es `http://10.0.2.2:8000`.

Con la alerta prendida, la app mide la velocidad una vez por minuto con el GPS y, solo dentro de la Región Metropolitana, compara contra el límite de la calle. Si lo superás conduciendo, muestra un aviso en la pantalla y una notificación del sistema. El límite sale de la base (`GET /velocidad/limite`), no del SDK de Mapbox.
