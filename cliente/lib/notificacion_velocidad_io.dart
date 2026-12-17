import 'package:flutter_local_notifications/flutter_local_notifications.dart';

const _idAlerta = 70;

final FlutterLocalNotificationsPlugin _avisos = FlutterLocalNotificationsPlugin();
bool _listo = false;

Future<void> _asegurar() async {
  if (_listo) {
    return;
  }
  await _avisos.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    ),
  );
  _listo = true;
}

Future<bool> pedirPermisoAviso() async {
  await _asegurar();
  final android = _avisos
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  final ios = _avisos
      .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
  final androidOk = await android?.requestNotificationsPermission();
  final iosOk = await ios?.requestPermissions(alert: true, sound: true, badge: false);
  if (android != null) {
    return androidOk ?? false;
  }
  if (ios != null) {
    return iosOk ?? false;
  }
  return true;
}

Future<bool> publicarAlertaVelocidad({
  required String titulo,
  required String cuerpo,
}) async {
  await _asegurar();
  await pedirPermisoAviso();
  await _avisos.show(
    id: _idAlerta,
    title: titulo,
    body: cuerpo,
    notificationDetails: const NotificationDetails(
      android: AndroidNotificationDetails(
        'velocidad_rm',
        'Límite de velocidad',
        channelDescription:
            'Avisa cuando vas sobre el límite de una calle en la Región Metropolitana.',
        importance: Importance.high,
        priority: Priority.high,
        playSound: true,
        onlyAlertOnce: false,
      ),
      iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
    ),
  );
  return true;
}

Future<void> retirarAlertaVelocidad() async {
  if (!_listo) {
    return;
  }
  await _avisos.cancel(id: _idAlerta);
}
