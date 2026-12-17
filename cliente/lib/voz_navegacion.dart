import 'package:flutter_tts/flutter_tts.dart';
import 'package:sigis/navegacion.dart';

/// Lectura en voz de maniobras y avisos durante la navegación.
class VozNavegacion {
  VozNavegacion();

  final FlutterTts _tts = FlutterTts();
  bool mutada = false;
  bool _listo = false;
  String? _ultimoTexto;

  Future<void> init() async {
    if (_listo) {
      return;
    }
    try {
      await _tts.setLanguage('es-ES');
      await _tts.setSpeechRate(0.48);
      await _tts.setVolume(1);
      await _tts.setPitch(1);
      _listo = true;
    } catch (_) {
      _listo = false;
    }
  }

  Future<void> decir(String texto, {bool forzar = false}) async {
    final limpio = texto.trim();
    if (limpio.isEmpty || mutada) {
      return;
    }
    if (!forzar && limpio == _ultimoTexto) {
      return;
    }
    await init();
    if (!_listo) {
      return;
    }
    _ultimoTexto = limpio;
    try {
      await _tts.stop();
      await _tts.speak(limpio);
    } catch (_) {}
  }

  Future<void> anunciarPaso(PasoNav paso) {
    return decir(frasePaso(paso), forzar: true);
  }

  Future<void> silenciar() async {
    _ultimoTexto = null;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  void dispose() {
    silenciar();
  }
}

String frasePaso(PasoNav paso) {
  final calle = paso.calle.trim();
  final base = paso.instruccion.trim();
  if (calle.isEmpty) {
    return base;
  }
  if (base.toLowerCase().contains(calle.toLowerCase())) {
    return base;
  }
  final sinPunto = base.endsWith('.') ? base.substring(0, base.length - 1) : base;
  return '$sinPunto por $calle.';
}
