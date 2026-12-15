import 'dart:js_interop';

import 'package:web/web.dart' as web;

web.Notification? _abierta;

Future<bool> pedirPermisoAviso() async {
  try {
    if (web.Notification.permission == 'granted') {
      return true;
    }
    if (web.Notification.permission == 'denied') {
      return false;
    }
    final permiso = (await web.Notification.requestPermission().toDart).toDart;
    return permiso == 'granted';
  } catch (_) {
    return false;
  }
}

Future<bool> publicarAlertaVelocidad({
  required String titulo,
  required String cuerpo,
}) async {
  try {
    if (web.Notification.permission != 'granted') {
      return false;
    }
    _abierta?.close();
    _abierta = web.Notification(
      titulo,
      web.NotificationOptions(
        body: cuerpo,
        tag: 'sigis-velocidad',
        renotify: true,
      ),
    );
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> retirarAlertaVelocidad() async {
  _abierta?.close();
  _abierta = null;
}
