import 'dart:js_interop';

import 'package:web/web.dart' as web;

web.Notification? _abierta;

Future<bool> publicarAlertaRiesgo({
  required String nivel,
  required String titulo,
  required String cuerpo,
}) async {
  try {
    if (web.Notification.permission != 'granted') {
      return false;
    }
    _abierta?.close();
    final alto = nivel == 'alto';
    _abierta = web.Notification(
      titulo,
      web.NotificationOptions(
        body: cuerpo,
        tag: alto ? 'sigis-riesgo-alto' : 'sigis-riesgo-medio',
        renotify: alto,
      ),
    );
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> retirarAlertaRiesgo() async {
  _abierta?.close();
  _abierta = null;
}
