import 'notificacion_velocidad_web.dart'
    if (dart.library.io) 'notificacion_velocidad_io.dart' as canal;

Future<bool> publicarAlertaVelocidad({
  required String titulo,
  required String cuerpo,
}) {
  return canal.publicarAlertaVelocidad(titulo: titulo, cuerpo: cuerpo);
}

Future<void> retirarAlertaVelocidad() {
  return canal.retirarAlertaVelocidad();
}

Future<bool> pedirPermisoAviso() {
  return canal.pedirPermisoAviso();
}
