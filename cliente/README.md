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

Durante la navegación, la app avisa (banner, notificación y voz) antes de entrar a una zona de riesgo alto de la ruta: a 400 m en zona urbana y a 1,5 km en zona rural y autopista. La distancia se mide por la ruta, solo hacia adelante, y cada zona se avisa una vez. Tramos de riesgo alto separados por menos de 100 m cuentan como una sola zona. El riesgo medio no avisa (eran tantos tramos que el aviso se repetía cada poco más de un kilómetro); se ve en el color de la ruta. La zona de cada tramo la entrega `/rutas/opciones` (ver `servidor/README.md`, «Perfil de siniestros por tramo»).

El riesgo de las rutas se calcula para el día (laboral o fin de semana) y la franja horaria de la salida, con la hora de Santiago; la hoja de ruta lo dice («Riesgo calculado para la hora de salida: …»). Por eso la misma ruta puede mostrar tres opciones en un horario y una sola en otro: si la más corta es también la de menor riesgo, sale una sola («óptima»). Las alternativas que entrega Mapbox también cambian con el tráfico.

El riesgo histórico de un tramo combina sus siniestros 2022-2025 y cómo es la vía (velocidad, curvas, cruces, iluminación). Hay tramos de riesgo alto sin siniestros registrados; el banner y los avisos de ruta lo dicen así, no como «más siniestros».

Panel de zona: va en la hoja de ruta de abajo y se oculta al cerrarla (queda tiempo y km). Al tocar una cuadra resume sus siniestros 2020-2025 (los mismos que cuenta su título): frecuencia, tipo, causa y horario. Al navegar, se actualiza solo al pasar por un tramo de riesgo medio o alto, con sus siniestros 2022-2025 y el tipo más frecuente.

En el modo índice, el filtro de tipo deja en el mapa solo los tramos donde predomina un tipo de siniestro (colisión, choque, atropello…). Al tocar un tramo se ve su tipo más frecuente.

## iOS (preparado, sin probar)

La carpeta `ios/` ya está configurada, pero compilar para iPhone exige una Mac con Xcode. Nadie la ha compilado todavía. Lo que ya quedó listo:

- Proyecto Xcode con bundle id `com.sigis.sigis` y mínimo iOS 15 (Mapbox v11 pide 14).
- `ios/Podfile` con `platform :ios, '15.0'`. Mapbox llega por Swift Package Manager y `flutter_tts` por CocoaPods: Flutter mezcla los dos solo.
- `Info.plist` con los textos de permiso de ubicación y de red local, HTTP permitido para la API de pruebas (`NSAppTransportSecurity`) y ubicación en segundo plano (`UIBackgroundModes: location`).
- La vigilancia de velocidad usa `AppleSettings` en vez del servicio en primer plano de Android (`_ajustesVigilancia` en `lib/main.dart`). En segundo plano iOS muestra el indicador azul de ubicación.
- La voz usa la sesión de audio `playback`, para que se oiga aunque el iPhone esté en silencio y para que baje la música mientras habla (`lib/voz_navegacion.dart`).
- `AppDelegate.swift` registra el delegado de notificaciones, para que las alertas se vean con la app abierta.

Primera prueba en una Mac:

```bash
flutter pub get
cd ios && pod install && cd ..
open ios/Runner.xcworkspace   # Signing & Capabilities: elegir un Team (sirve un Apple ID gratis)
flutter run -d <iphone o simulador> \
  --dart-define=API_BASE=http://<IP de la laptop>:8000 \
  --dart-define=ACCESS_TOKEN="$MAPBOX_ACCESS_TOKEN"
```

En el simulador de iOS, `127.0.0.1` es la misma Mac, así que `API_BASE` se puede omitir. En un iPhone físico hay que pasar la IP de la laptop: el respaldo por cable (`adb reverse`) existe solo en Android.

Pendiente de revisar en un iPhone:

- [ ] Que la app compile y abra el mapa (token de Mapbox).
- [ ] Permisos: ubicación, notificaciones y red local (aparece al primer pedido a la API).
- [ ] Vigilancia de velocidad con la pantalla bloqueada: que siga midiendo y avise.
- [ ] Voz: acento (`es-CL`/`es-MX` según las voces instaladas), velocidad y que suene con el interruptor de silencio activado.
- [ ] Alertas de riesgo alto: piden `InterruptionLevel.timeSensitive`. Para que atraviesen el modo Concentración hay que agregar la capability *Time Sensitive Notifications* en Xcode. Sin ella llegan como alerta normal.
- [ ] Ícono de la app: `ios/Runner/Assets.xcassets/AppIcon.appiconset` todavía tiene el ícono por defecto de Flutter.
- [ ] Navegación con la pantalla apagada: hoy el seguimiento de la ruta funciona solo con la app en primer plano, igual que en Android.
- [ ] Antes de publicar: quitar `NSAllowsArbitraryLoads` cuando la API tenga HTTPS. Apple pide justificar la ubicación en segundo plano en la revisión.
