import 'package:flutter_local_notifications/flutter_local_notifications.dart';

const _idAlto = 71;
const _idMedio = 72;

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

Future<void> _pedirPermiso() async {
  await _asegurar();
  final android = _avisos
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  final ios = _avisos
      .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
  await android?.requestNotificationsPermission();
  await ios?.requestPermissions(alert: true, sound: true, badge: false);
}

Future<bool> publicarAlertaRiesgo({
  required String nivel,
  required String titulo,
  required String cuerpo,
}) async {
  await _asegurar();
  await _pedirPermiso();
  final alto = nivel == 'alto';
  await _avisos.show(
    id: alto ? _idAlto : _idMedio,
    title: titulo,
    body: cuerpo,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        alto ? 'riesgo_alto' : 'riesgo_medio',
        alto ? 'Zonas de alto riesgo' : 'Zonas de riesgo medio',
        channelDescription: alto
            ? 'Avisa con prioridad máxima al acercarte a tramos de alto riesgo.'
            : 'Avisa al acercarte a tramos de riesgo medio.',
        importance: alto ? Importance.max : Importance.high,
        priority: alto ? Priority.max : Priority.high,
        playSound: true,
        onlyAlertOnce: !alto,
        category: AndroidNotificationCategory.alarm,
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentSound: true,
        interruptionLevel: alto
            ? InterruptionLevel.timeSensitive
            : InterruptionLevel.active,
      ),
    ),
  );
  return true;
}

Future<void> retirarAlertaRiesgo() async {
  if (!_listo) {
    return;
  }
  await _avisos.cancel(id: _idAlto);
  await _avisos.cancel(id: _idMedio);
}
