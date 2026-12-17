import 'notificacion_riesgo_web.dart'
    if (dart.library.io) 'notificacion_riesgo_io.dart' as canal;

Future<bool> publicarAlertaRiesgo({
  required String nivel,
  required String titulo,
  required String cuerpo,
}) {
  return canal.publicarAlertaRiesgo(
    nivel: nivel,
    titulo: titulo,
    cuerpo: cuerpo,
  );
}

Future<void> retirarAlertaRiesgo() {
  return canal.retirarAlertaRiesgo();
}
