import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:sigis/navegacion.dart';

/// Voces en orden de preferencia. En el piloto la voz es-ES sonó «de España»
/// y costó entenderla; se prueba primero una voz latinoamericana y, si el
/// teléfono no la tiene instalada, se vuelve a es-ES.
const idiomasPreferidos = ['es-CL', 'es-US', 'es-MX', 'es-419', 'es-ES'];

/// Velocidad de lectura. Más lenta que antes (0,48): un adulto mayor pidió
/// que hablara más despacio.
const velocidadLectura = 0.44;

/// Cuánto dura más o menos una frase leída a [velocidadLectura]. Solo sirve
/// para no cortar una maniobra con un aviso; no necesita ser exacto.
Duration duracionEstimada(String texto) =>
    Duration(milliseconds: 600 + texto.length * 80);

/// Cuánto debe esperar un aviso para no pisar la maniobra que se está leyendo.
Duration esperaParaAviso(DateTime? finManiobra, DateTime ahora) {
  if (finManiobra == null || !finManiobra.isAfter(ahora)) {
    return Duration.zero;
  }
  return finManiobra.difference(ahora);
}

/// Lectura en voz de maniobras y avisos durante la navegación.
///
/// Las maniobras tienen prioridad: un aviso (zona de riesgo, velocidad) espera
/// a que termine la maniobra en curso en vez de cortarla, como pasaba en el
/// piloto.
class VozNavegacion {
  VozNavegacion();

  final FlutterTts _tts = FlutterTts();
  bool mutada = false;
  bool _listo = false;
  String? _ultimoTexto;
  DateTime? _finManiobra;

  Future<void> init() async {
    if (_listo) {
      return;
    }
    try {
      await _prepararAudioIos();
      await _elegirIdioma();
      await _tts.setSpeechRate(velocidadLectura);
      await _tts.setVolume(1);
      await _tts.setPitch(1);
      _listo = true;
    } catch (_) {
      _listo = false;
    }
  }

  /// En iOS la sesión de audio por defecto se calla con el interruptor de
  /// silencio. Para indicaciones de manejo se usa «playback»: suena igual,
  /// baja el volumen de la música mientras habla y pausa podcasts.
  Future<void> _prepararAudioIos() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    try {
      await _tts.setSharedInstance(true);
      await _tts.setIosAudioCategory(
        IosTextToSpeechAudioCategory.playback,
        const [
          IosTextToSpeechAudioCategoryOptions.duckOthers,
          IosTextToSpeechAudioCategoryOptions
              .interruptSpokenAudioAndMixWithOthers,
        ],
        IosTextToSpeechAudioMode.voicePrompt,
      );
    } catch (_) {
      // Sin esto la voz igual funciona, solo que respeta el modo silencio.
    }
  }

  Future<void> _elegirIdioma() async {
    for (final idioma in idiomasPreferidos) {
      try {
        final disponible = await _tts.isLanguageAvailable(idioma);
        if (disponible == true || disponible == 1) {
          await _tts.setLanguage(idioma);
          return;
        }
      } catch (_) {
        // Algunas plataformas no saben responder; se prueba el siguiente.
      }
    }
    await _tts.setLanguage('es-ES');
  }

  /// Lee [texto]. Con [aviso] en true, espera a que termine la maniobra que
  /// se esté leyendo; si no, es una maniobra y se lee de inmediato.
  Future<void> decir(
    String texto, {
    bool forzar = false,
    bool aviso = false,
  }) async {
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
    if (aviso) {
      // Dos vueltas como máximo: si mientras esperaba empezó otra maniobra,
      // se espera también a esa.
      for (var vuelta = 0; vuelta < 2; vuelta++) {
        final espera = esperaParaAviso(_finManiobra, DateTime.now());
        if (espera == Duration.zero) {
          break;
        }
        await Future<void>.delayed(espera);
      }
      if (mutada) {
        return;
      }
    } else {
      _finManiobra = DateTime.now().add(duracionEstimada(limpio));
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
    _finManiobra = null;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  void dispose() {
    silenciar();
  }
}

/// Duración para leer en voz: «24 minutos» en vez de «24 min».
String duracionHablada(double segundos) {
  final minutos = (segundos / 60).round();
  final total = minutos < 1 ? 1 : minutos;
  String unidad(int n, String singular, String plural) =>
      '$n ${n == 1 ? singular : plural}';
  if (total < 60) {
    return unidad(total, 'minuto', 'minutos');
  }
  final horas = unidad(total ~/ 60, 'hora', 'horas');
  final resto = total % 60;
  return resto == 0 ? horas : '$horas y ${unidad(resto, 'minuto', 'minutos')}';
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
