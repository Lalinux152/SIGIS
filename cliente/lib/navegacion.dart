import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:sigis/rutas.dart';

const colorSigis = Color(0xFF0E6B57);
const colorSigisOscuro = Color(0xFF0B5346);
const colorMenta = Color(0xFFE7F5F0);
const colorBorde = Color(0xFFB7DDD2);
const colorBajo = Color(0xFF1B7F4E);
const colorMedio = Color(0xFFE39B2B);
const colorAlto = Color(0xFFD4533E);
const colorPapel = Color(0xFFF4F7F4);

/// Franjas del índice con un nombre que se entienda. La clave es el código que
/// usa la API («06_11»); en el piloto ese código no se entendía en pantalla.
const franjasHorarias = {
  '06_11': 'Mañana · 06:00 a 11:59',
  '12_17': 'Tarde · 12:00 a 17:59',
  '18_21': 'Noche · 18:00 a 21:59',
  '22_05': 'Madrugada · 22:00 a 05:59',
};

String textoFranja(String codigo) => franjasHorarias[codigo] ?? codigo;

/// Para qué horario se calculó el riesgo de las rutas. El servidor elige la
/// ventana según la hora de salida; sin decirlo, que una ruta mostrara tres
/// opciones en la tarde y una sola de noche parecía un error.
String? textoVentanaRiesgo(Object? ventana) {
  if (ventana is! Map) {
    return null;
  }
  final franja = franjasHorarias[ventana['franja_horaria']];
  final tipo = switch (ventana['tipo_dia']) {
    'laboral' => 'día laboral',
    'fin_semana' => 'fin de semana',
    _ => null,
  };
  if (franja == null || tipo == null) {
    return null;
  }
  final partes = franja.split(' · ');
  return 'Riesgo calculado para la hora de salida: $tipo, '
      '${partes.first.toLowerCase()} (${partes.last}).';
}

/// Tipos de siniestro (tipo_conaset) para filtrar la capa del índice. La
/// clave es el valor de ?tipo= en /indice.
const tiposSiniestro = {
  'colision': 'Colisión',
  'choque': 'Choque',
  'atropello': 'Atropello',
  'volcadura': 'Volcadura',
  'caida': 'Caída',
  'otro': 'Otro tipo',
};

/// Nombre legible del tipo predominante tal como viene de la base
/// («COLISION», «OTRO TIPO»).
String textoTipoSiniestro(String? valor) {
  final limpio = (valor ?? '').trim().toUpperCase();
  return switch (limpio) {
    'COLISION' => 'Colisión',
    'CHOQUE' => 'Choque',
    'ATROPELLO' => 'Atropello',
    'VOLCADURA' => 'Volcadura',
    'CAIDA' => 'Caída',
    'INCENDIO' => 'Incendio',
    'OTRO TIPO' => 'Otro tipo',
    '' => 'Sin datos',
    _ => limpio[0] + limpio.substring(1).toLowerCase(),
  };
}

/// Línea del panel del tramo: «Más frecuente: Atropello (8 de 12 siniestros)».
String lineaTipoPredominante(Map<String, Object?> propiedades) {
  final tipo = propiedades['tipo_predominante']?.toString();
  if (tipo == null || tipo.isEmpty || tipo == 'null') {
    return 'Sin siniestros registrados en este tramo (2022-2025)';
  }
  final n = int.tryParse('${propiedades['tipo_predominante_n']}');
  final total = int.tryParse('${propiedades['siniestros_total_tramo']}');
  final cuenta = n != null && total != null
      ? ' ($n de $total ${total == 1 ? 'siniestro' : 'siniestros'})'
      : '';
  return 'Más frecuente: ${textoTipoSiniestro(tipo)}$cuenta';
}

class PasoNav {
  const PasoNav({
    required this.instruccion,
    required this.calle,
    required this.distanciaMetros,
    required this.duracionSegundos,
    this.lng,
    this.lat,
  });

  final String instruccion;
  final String calle;
  final double distanciaMetros;
  final double duracionSegundos;
  final double? lng;
  final double? lat;
}

class TramoColor {
  const TramoColor({
    required this.nivel,
    required this.coordenadas,
    this.zona = 'urbana',
    this.tipo,
    this.siniestros,
  });

  final String nivel;
  final List<List<double>> coordenadas;

  /// Siniestros 2022-2025 de los tramos de la red que recorre, o null.
  final int? siniestros;

  /// urbana, rural o autopista: decide a qué distancia se avisa.
  final String zona;

  /// Tipo de siniestro más frecuente (como viene de la base), o null.
  final String? tipo;
}

class OpcionRuta {
  const OpcionRuta({
    required this.rol,
    required this.etiqueta,
    required this.subtitulo,
    required this.detalle,
    required this.duracionSegundos,
    required this.distanciaMetros,
    required this.riesgo,
    required this.zonasAltas,
    required this.zonasMedias,
    required this.pasos,
    required this.tramos,
  });

  final String rol;
  final String etiqueta;
  final String subtitulo;
  final String detalle;
  final double duracionSegundos;
  final double distanciaMetros;
  final double riesgo;
  final int zonasAltas;
  final int zonasMedias;
  final List<PasoNav> pasos;
  final List<TramoColor> tramos;
}

List<OpcionRuta> opcionesDesdeJson(Object? cuerpo) {
  if (cuerpo is! Map || cuerpo['ok'] != true) {
    final detalle = cuerpo is Map ? cuerpo['detalle']?.toString().trim() : null;
    throw FalloLugar(
      detalle != null && detalle.isNotEmpty
          ? detalle
          : 'No pude calcular las rutas.',
    );
  }
  final crudas = cuerpo['opciones'];
  if (crudas is! List || crudas.isEmpty) {
    throw FalloLugar('No hay caminos entre esos puntos.');
  }
  final opciones = <OpcionRuta>[];
  for (final item in crudas) {
    if (item is! Map) {
      continue;
    }
    final rol = item['rol']?.toString() ?? '';
    final tramos = <TramoColor>[];
    final crudosTramos = item['tramos'];
    if (crudosTramos is List) {
      for (final tramo in crudosTramos) {
        if (tramo is! Map) {
          continue;
        }
        final coords = _coordenadas(tramo['coordinates']);
        if (coords.length < 2) {
          continue;
        }
        tramos.add(
          TramoColor(
            nivel: tramo['nivel']?.toString() ?? 'bajo',
            coordenadas: coords,
            zona: tramo['zona']?.toString() ?? 'urbana',
            tipo: tramo['tipo']?.toString(),
            siniestros: _numero(tramo['siniestros'])?.round(),
          ),
        );
      }
    }
    if (rol.isEmpty || tramos.isEmpty) {
      continue;
    }
    opciones.add(
      OpcionRuta(
        rol: rol,
        etiqueta: item['etiqueta']?.toString() ?? rol,
        subtitulo: item['subtitulo']?.toString() ?? '',
        detalle: item['detalle']?.toString() ?? '',
        duracionSegundos: _numero(item['duracion_segundos']) ?? 0,
        distanciaMetros: _numero(item['distancia_metros']) ?? 0,
        riesgo: _numero(item['riesgo']) ?? 0,
        zonasAltas: (_numero(item['zonas_altas']) ?? 0).round(),
        zonasMedias: (_numero(item['zonas_medias']) ?? 0).round(),
        pasos: _pasos(item['pasos']),
        tramos: tramos,
      ),
    );
  }
  if (opciones.isEmpty) {
    throw FalloLugar('Las rutas llegaron sin trazo.');
  }
  return opciones;
}

String geojsonDeOpciones(
  List<OpcionRuta> opciones, {
  required String rolSeleccionado,
  bool soloSeleccionada = false,
}) {
  final features = <Map<String, Object?>>[];
  for (final opcion in opciones) {
    if (soloSeleccionada && opcion.rol != rolSeleccionado) {
      continue;
    }
    final seleccionada = opcion.rol == rolSeleccionado ? 1 : 0;
    for (final tramo in opcion.tramos) {
      features.add({
        'type': 'Feature',
        'geometry': {'type': 'LineString', 'coordinates': tramo.coordenadas},
        'properties': {
          'rol': 'tramo',
          'nivel': tramo.nivel,
          'opcion': opcion.rol,
          'seleccionada': seleccionada,
        },
      });
    }
  }
  OpcionRuta? elegida;
  for (final opcion in opciones) {
    if (opcion.rol == rolSeleccionado) {
      elegida = opcion;
    }
  }
  elegida ??= opciones.isEmpty ? null : opciones.first;
  if (elegida != null && elegida.tramos.isNotEmpty) {
    final inicio = elegida.tramos.first.coordenadas.first;
    final fin = elegida.tramos.last.coordenadas.last;
    features.add({
      'type': 'Feature',
      'geometry': {'type': 'Point', 'coordinates': inicio},
      'properties': {'rol': 'origen', 'seleccionada': 1, 'nivel': 'bajo'},
    });
    features.add({
      'type': 'Feature',
      'geometry': {'type': 'Point', 'coordinates': fin},
      'properties': {'rol': 'destino', 'seleccionada': 1, 'nivel': 'bajo'},
    });
  }
  return jsonEncode({'type': 'FeatureCollection', 'features': features});
}

double distanciaMetros(double lng1, double lat1, double lng2, double lat2) {
  const radio = 6371000.0;
  final latA = lat1 * math.pi / 180;
  final latB = lat2 * math.pi / 180;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLng = (lng2 - lng1) * math.pi / 180;
  final h =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(latA) * math.cos(latB) * math.pow(math.sin(dLng / 2), 2);
  return 2 * radio * math.asin(math.min(1, math.sqrt(h.toDouble())));
}

/// Distancia en metros de un punto al segmento más cercano de una polilínea.
double distanciaAPolilineaMetros(
  double lng,
  double lat,
  List<List<double>> coordenadas,
) {
  if (coordenadas.isEmpty) {
    return double.infinity;
  }
  if (coordenadas.length == 1) {
    return distanciaMetros(
      lng,
      lat,
      coordenadas.first[0],
      coordenadas.first[1],
    );
  }
  var minima = double.infinity;
  for (var i = 0; i < coordenadas.length - 1; i++) {
    final a = coordenadas[i];
    final b = coordenadas[i + 1];
    final d = distanciaASegmentoMetros(lng, lat, a[0], a[1], b[0], b[1]);
    if (d < minima) {
      minima = d;
    }
  }
  return minima;
}

double distanciaASegmentoMetros(
  double lng,
  double lat,
  double lng1,
  double lat1,
  double lng2,
  double lat2,
) {
  final midLat = ((lat1 + lat2) / 2) * math.pi / 180;
  final mPerDegLat = 111320.0;
  final mPerDegLng = 111320.0 * math.cos(midLat);
  final ax = lng1 * mPerDegLng;
  final ay = lat1 * mPerDegLat;
  final bx = lng2 * mPerDegLng;
  final by = lat2 * mPerDegLat;
  final px = lng * mPerDegLng;
  final py = lat * mPerDegLat;
  final dx = bx - ax;
  final dy = by - ay;
  if (dx == 0 && dy == 0) {
    return distanciaMetros(lng, lat, lng1, lat1);
  }
  var t = ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy);
  t = t.clamp(0.0, 1.0);
  final qlng = (ax + t * dx) / mPerDegLng;
  final qlat = (ay + t * dy) / mPerDegLat;
  return distanciaMetros(lng, lat, qlng, qlat);
}

double distanciaARutaMetros(double lng, double lat, List<TramoColor> tramos) {
  var minima = double.infinity;
  for (final tramo in tramos) {
    final d = distanciaAPolilineaMetros(lng, lat, tramo.coordenadas);
    if (d < minima) {
      minima = d;
    }
  }
  return minima;
}

class AlertaZonaRiesgo {
  const AlertaZonaRiesgo({
    required this.nivel,
    required this.indiceTramo,
    required this.distanciaMetros,
    this.tipo,
  });

  final String nivel;
  final int indiceTramo;
  final double distanciaMetros;

  /// Tipo de siniestro más frecuente en la zona, para una línea del banner.
  final String? tipo;
}

// Textos de la alerta de zona. Banner, notificación y voz dicen lo mismo, con
// tuteo y sin imperativos alarmistas: en el piloto, «Entrá… Circulá con máxima
// precaución» se leyó como peligro inminente.
String tituloAlertaRiesgo(String nivel) => nivel == 'alto'
    ? 'Tramo de alto riesgo histórico'
    : 'Tramo de riesgo medio histórico';

String mensajeAlertaRiesgo(String nivel) => nivel == 'alto'
    ? 'Te acercas a un tramo de alto riesgo histórico. Mantén la atención.'
    : 'Te acercas a un tramo de riesgo medio histórico. Mantén la atención.';

/// Explica qué significa el aviso, para que no se lea como un peligro de ahora.
/// El índice suma los siniestros 2022-2025 y el entorno de la vía (sql/012):
/// hay tramos de riesgo alto sin siniestros, así que no basta con decir que
/// «han ocurrido más siniestros».
const explicacionAlertaRiesgo =
    'Riesgo según los siniestros de 2022 a 2025 y cómo es la vía '
    '(velocidad, curvas, cruces, iluminación). No es un peligro de este momento.';

/// Cuánto falta para la zona, para el banner. Ahora el aviso llega hasta
/// 1,5 km antes (zona rural y autopista), así que hay que decirlo.
String distanciaZonaRiesgo(double metros) {
  if (metros < 30) {
    return 'Estás pasando por el tramo';
  }
  final redondeado = metros < 1000
      ? (metros / 50).round() * 50.0
      : (metros / 100).round() * 100.0;
  return 'A ${textoDistancia(redondeado)}';
}

/// Texto de la alerta de velocidad («Superaste» sonaba a reto en el piloto).
const tituloAlertaVelocidad = 'Vas sobre el límite';

String mensajeAlertaVelocidad(int kmh, String calle, int limiteKmh) =>
    'Vas a $kmh km/h y el límite en $calle es $limiteKmh km/h.';

/// Radio de aviso según el contexto (anteproyecto 4.2: 300–500 m en zona
/// urbana, 1–2 km en zona rural y autopista). Se usa el centro de cada rango.
const radioAvisoUrbanoMetros = 400.0;
const radioAvisoRuralMetros = 1500.0;

double radioAvisoMetros(String zona) => zona == 'rural' || zona == 'autopista'
    ? radioAvisoRuralMetros
    : radioAvisoUrbanoMetros;

/// Dos tramos de riesgo separados por menos que esto se avisan como una sola
/// zona, para no encadenar avisos cada pocos segundos.
const huecoMaximoZonaMetros = 100.0;

/// Más lejos que esto de la ruta no se calcula el avance: es un desvío.
const distanciaMaximaAvanceMetros = 75.0;

class _Proyeccion {
  const _Proyeccion(this.distancia, this.t);

  final double distancia;
  final double t;
}

_Proyeccion _proyectar(double lng, double lat, List<double> a, List<double> b) {
  final midLat = ((a[1] + b[1]) / 2) * math.pi / 180;
  const mPorGradoLat = 111320.0;
  final mPorGradoLng = 111320.0 * math.cos(midLat);
  final ax = a[0] * mPorGradoLng;
  final ay = a[1] * mPorGradoLat;
  final dx = b[0] * mPorGradoLng - ax;
  final dy = b[1] * mPorGradoLat - ay;
  final px = lng * mPorGradoLng;
  final py = lat * mPorGradoLat;
  var t = 0.0;
  if (dx != 0 || dy != 0) {
    t = (((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)).clamp(
      0.0,
      1.0,
    );
  }
  final qx = ax + t * dx;
  final qy = ay + t * dy;
  final distancia = math.sqrt((px - qx) * (px - qx) + (py - qy) * (py - qy));
  return _Proyeccion(distancia, t);
}

/// Metros recorridos sobre la ruta hasta el punto de la ruta más cercano al
/// usuario. Null si está a más de [distanciaMaximaAvanceMetros] de la ruta.
///
/// Los tramos vienen del servidor en orden de recorrido y cada uno empieza
/// donde termina el anterior.
double? avanceSobreRutaMetros(double lng, double lat, List<TramoColor> tramos) {
  var acumulado = 0.0;
  var mejorDistancia = double.infinity;
  double? mejorAvance;
  for (final tramo in tramos) {
    final coords = tramo.coordenadas;
    for (var i = 0; i < coords.length - 1; i++) {
      final a = coords[i];
      final b = coords[i + 1];
      final largo = distanciaMetros(a[0], a[1], b[0], b[1]);
      final p = _proyectar(lng, lat, a, b);
      if (p.distancia < mejorDistancia) {
        mejorDistancia = p.distancia;
        mejorAvance = acumulado + p.t * largo;
      }
      acumulado += largo;
    }
  }
  if (mejorDistancia > distanciaMaximaAvanceMetros) {
    return null;
  }
  return mejorAvance;
}

class _ZonaRuta {
  _ZonaRuta(
    this.indiceTramo,
    this.inicio,
    this.fin,
    this.nivel,
    this.zona,
    this.tipo,
  );

  final int indiceTramo;
  final double inicio;
  double fin;
  String nivel;
  final String zona;
  String? tipo;
}

/// Niveles que generan aviso (banner, notificación y voz). Solo alto: los
/// tramos de riesgo medio son tantos que el aviso se repetía cada poco más de
/// un kilómetro (Maipú → Las Condes: 23 avisos en 30 km; solo alto: 12). El
/// riesgo medio se sigue viendo en el color de la ruta.
const nivelesConAviso = {'alto'};

/// Junta los tramos con aviso en zonas, en orden de recorrido. Una zona toma
/// el nivel más alto de sus tramos y la zona (urbana, rural, autopista) del
/// tramo por donde se entra.
List<_ZonaRuta> _zonasDeRiesgo(List<TramoColor> tramos) {
  final zonas = <_ZonaRuta>[];
  var acumulado = 0.0;
  for (var i = 0; i < tramos.length; i++) {
    final tramo = tramos[i];
    var largo = 0.0;
    final coords = tramo.coordenadas;
    for (var j = 0; j < coords.length - 1; j++) {
      largo += distanciaMetros(
        coords[j][0],
        coords[j][1],
        coords[j + 1][0],
        coords[j + 1][1],
      );
    }
    final inicio = acumulado;
    acumulado += largo;
    if (!nivelesConAviso.contains(tramo.nivel)) {
      continue;
    }
    final ultima = zonas.isEmpty ? null : zonas.last;
    if (ultima != null && inicio - ultima.fin <= huecoMaximoZonaMetros) {
      ultima.fin = acumulado;
      // El tipo que se muestra es el del tramo de mayor nivel de la zona.
      if (_prioridadRiesgo(tramo.nivel) > _prioridadRiesgo(ultima.nivel)) {
        ultima.nivel = tramo.nivel;
        ultima.tipo = tramo.tipo ?? ultima.tipo;
      } else {
        ultima.tipo ??= tramo.tipo;
      }
      continue;
    }
    zonas.add(
      _ZonaRuta(i, inicio, acumulado, tramo.nivel, tramo.zona, tramo.tipo),
    );
  }
  return zonas;
}

/// Próxima zona de riesgo alto por delante en la ruta, si ya está
/// dentro de su radio de aviso. La distancia se mide por la ruta, no en línea
/// recta, y las zonas que ya quedaron atrás no cuentan. Si el usuario está
/// dentro de una zona, la distancia es 0.
///
/// [AlertaZonaRiesgo.indiceTramo] identifica la zona (su primer tramo): sirve
/// para avisar una sola vez por zona.
AlertaZonaRiesgo? zonaRiesgoAdelante(
  double lng,
  double lat,
  List<TramoColor> tramos,
) {
  final avance = avanceSobreRutaMetros(lng, lat, tramos);
  if (avance == null) {
    return null;
  }
  for (final zona in _zonasDeRiesgo(tramos)) {
    if (zona.fin < avance) {
      continue;
    }
    final falta = math.max(0.0, zona.inicio - avance);
    if (falta > radioAvisoMetros(zona.zona)) {
      // Las zonas vienen en orden: la siguiente queda aún más lejos.
      return null;
    }
    return AlertaZonaRiesgo(
      nivel: zona.nivel,
      indiceTramo: zona.indiceTramo,
      distanciaMetros: falta,
      tipo: zona.tipo,
    );
  }
  return null;
}

/// Niveles que actualizan el panel de zona al pasar por el tramo. El medio
/// también: no genera aviso (sería cada kilómetro), pero se puede leer abajo.
const nivelesPanelTramo = {'medio', 'alto'};

/// Tramo de la ruta por el que va pasando el usuario, para el panel de zona.
class TramoRecorrido {
  const TramoRecorrido({
    required this.indiceTramo,
    required this.nivel,
    this.tipo,
    this.siniestros,
  });

  final int indiceTramo;
  final String nivel;
  final String? tipo;
  final int? siniestros;
}

/// Tramo de riesgo medio o alto en el que está el usuario ahora mismo, o null
/// si va por un tramo bajo o fuera de la ruta.
TramoRecorrido? tramoRiesgoActual(
  double lng,
  double lat,
  List<TramoColor> tramos,
) {
  final avance = avanceSobreRutaMetros(lng, lat, tramos);
  if (avance == null) {
    return null;
  }
  var acumulado = 0.0;
  for (var i = 0; i < tramos.length; i++) {
    final tramo = tramos[i];
    final coords = tramo.coordenadas;
    for (var j = 0; j < coords.length - 1; j++) {
      acumulado += distanciaMetros(
        coords[j][0],
        coords[j][1],
        coords[j + 1][0],
        coords[j + 1][1],
      );
    }
    if (avance <= acumulado) {
      if (!nivelesPanelTramo.contains(tramo.nivel)) {
        return null;
      }
      return TramoRecorrido(
        indiceTramo: i,
        nivel: tramo.nivel,
        tipo: tramo.tipo,
        siniestros: tramo.siniestros,
      );
    }
  }
  return null;
}

/// El índice de riesgo suma los siniestros y el entorno de la vía (sql/012):
/// un tramo puede ser de riesgo medio o alto sin siniestros registrados.
const textoRiesgoPorEntorno =
    'Su nivel viene de cómo es la vía: velocidad, curvas, cruces o iluminación.';

/// Líneas del panel de zona para un tramo de la ruta. [dentro] es false
/// cuando el usuario ya salió del tramo: el panel lo sigue mostrando hasta el
/// próximo tramo o hasta que toque una cuadra.
List<String> lineasPanelTramo(TramoRecorrido tramo, {required bool dentro}) {
  final n = tramo.siniestros;
  final cual = dentro ? 'este' : 'ese';
  return [
    dentro
        ? 'Estás pasando por un tramo de riesgo ${tramo.nivel}'
        : 'Último tramo con riesgo: ${tramo.nivel}',
    if (n == 0) ...[
      'Sin siniestros registrados en $cual tramo (2022–2025)',
      textoRiesgoPorEntorno,
    ] else if (n != null)
      '${n == 1 ? '1 siniestro' : '${_conPuntos(n)} siniestros'} '
          'en $cual tramo (2022–2025)',
    if (tramo.tipo != null)
      'Tipo más frecuente: ${textoTipoSiniestro(tramo.tipo).toLowerCase()}',
  ];
}

int _prioridadRiesgo(String nivel) {
  if (nivel == 'alto') {
    return 2;
  }
  if (nivel == 'medio') {
    return 1;
  }
  return 0;
}

bool fueraDeRuta({required double distanciaMetros, double umbralMetros = 75}) {
  return distanciaMetros > umbralMetros;
}

class BarraBusqueda extends StatelessWidget {
  const BarraBusqueda({
    super.key,
    required this.controlador,
    required this.controladorOrigen,
    required this.perfil,
    required this.sugerencias,
    required this.onCambio,
    required this.onPerfil,
    required this.onLimpiar,
    required this.onElegir,
    this.onCambioOrigen,
    this.onLimpiarOrigen,
    this.onElegirOrigen,
    this.onEnviarOrigen,
    this.onFocoOrigen,
    this.onFocoDestino,
    this.editandoOrigen = false,
    this.origenEsUbicacion = true,
  });

  final TextEditingController controlador;
  final TextEditingController controladorOrigen;
  final String perfil;
  final List<Lugar> sugerencias;
  final ValueChanged<String> onCambio;
  final ValueChanged<String>? onCambioOrigen;
  final ValueChanged<String> onPerfil;
  final VoidCallback onLimpiar;
  final VoidCallback? onLimpiarOrigen;
  final ValueChanged<Lugar> onElegir;
  final ValueChanged<Lugar>? onElegirOrigen;
  final ValueChanged<String>? onEnviarOrigen;
  final VoidCallback? onFocoOrigen;
  final VoidCallback? onFocoDestino;
  final bool editandoOrigen;
  final bool origenEsUbicacion;

  @override
  Widget build(BuildContext context) {
    final limpiarOrigen =
        !origenEsUbicacion && controladorOrigen.text.isNotEmpty;
    return Material(
      elevation: 8,
      shadowColor: const Color(0x330E6B57),
      borderRadius: BorderRadius.circular(24),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const _Marca(),
                const Spacer(),
                _Perfil(activo: perfil, onElegir: onPerfil),
              ],
            ),
            const SizedBox(height: 10),
            DecoratedBox(
              decoration: BoxDecoration(
                color: colorPapel,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colorBorde),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: _ConectorPartida(),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        TextField(
                          controller: controladorOrigen,
                          onChanged: onCambioOrigen,
                          onTap: () {
                            onFocoOrigen?.call();
                            if (origenEsUbicacion &&
                                controladorOrigen.text.isNotEmpty) {
                              Future.microtask(() {
                                controladorOrigen.selection = TextSelection(
                                  baseOffset: 0,
                                  extentOffset: controladorOrigen.text.length,
                                );
                              });
                            }
                          },
                          onSubmitted: onEnviarOrigen,
                          textInputAction: TextInputAction.search,
                          decoration: _decoracionCampo(
                            hint: 'Tu ubicación',
                            suffix: limpiarOrigen
                                ? IconButton(
                                    tooltip: 'Volver a tu ubicación',
                                    onPressed: onLimpiarOrigen,
                                    icon: const Icon(
                                      Icons.close,
                                      color: colorSigis,
                                    ),
                                  )
                                : null,
                          ),
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: colorBorde,
                        ),
                        TextField(
                          controller: controlador,
                          onChanged: onCambio,
                          onTap: onFocoDestino,
                          textInputAction: TextInputAction.search,
                          decoration: _decoracionCampo(
                            hint: '¿A dónde vas?',
                            suffix: controlador.text.isEmpty
                                ? const Icon(Icons.search, color: colorSigis)
                                : IconButton(
                                    tooltip: 'Borrar destino',
                                    onPressed: onLimpiar,
                                    icon: const Icon(
                                      Icons.close,
                                      color: colorSigis,
                                    ),
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (sugerencias.isNotEmpty) ...[
              const SizedBox(height: 6),
              _ListaSugerencias(
                sugerencias: sugerencias,
                onElegir: (lugar) {
                  if (editandoOrigen) {
                    onElegirOrigen?.call(lugar);
                  } else {
                    onElegir(lugar);
                  }
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ListaSugerencias extends StatefulWidget {
  const _ListaSugerencias({required this.sugerencias, required this.onElegir});

  final List<Lugar> sugerencias;
  final ValueChanged<Lugar> onElegir;

  @override
  State<_ListaSugerencias> createState() => _ListaSugerenciasState();
}

class _ListaSugerenciasState extends State<_ListaSugerencias> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 196),
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: ListView.separated(
          controller: _scroll,
          shrinkWrap: true,
          padding: const EdgeInsets.only(right: 10),
          itemCount: widget.sugerencias.length,
          separatorBuilder: (_, _) =>
              const Divider(height: 1, color: colorBorde),
          itemBuilder: (context, indice) {
            final lugar = widget.sugerencias[indice];
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const CircleAvatar(
                radius: 14,
                backgroundColor: colorMenta,
                child: Icon(Icons.place, color: colorSigis, size: 16),
              ),
              title: Text(
                lugar.nombre,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                lugar.detalle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => widget.onElegir(lugar),
            );
          },
        ),
      ),
    );
  }
}

InputDecoration _decoracionCampo({required String hint, Widget? suffix}) {
  return InputDecoration(
    hintText: hint,
    suffixIcon: suffix,
    border: InputBorder.none,
    isDense: true,
    contentPadding: const EdgeInsets.fromLTRB(0, 12, 4, 12),
  );
}

class _ConectorPartida extends StatelessWidget {
  const _ConectorPartida();

  @override
  Widget build(BuildContext context) {
    return const Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _PuntoPartida(relleno: true),
        SizedBox(
          width: 2,
          height: 36,
          child: ColoredBox(color: Color(0xFFD5D0C8)),
        ),
        _PuntoPartida(relleno: false),
      ],
    );
  }
}

class _PuntoPartida extends StatelessWidget {
  const _PuntoPartida({required this.relleno});

  final bool relleno;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        color: relleno ? colorSigis : Colors.white,
        shape: BoxShape.circle,
        border: Border.all(
          color: relleno ? colorSigis : const Color(0xFF163A3A),
          width: 2,
        ),
      ),
    );
  }
}

class BannerManiobra extends StatelessWidget {
  const BannerManiobra({
    super.key,
    required this.paso,
    required this.distancia,
    this.alertaRiesgo,
    this.recalculando = false,
  });

  final PasoNav paso;
  final String distancia;
  final AlertaZonaRiesgo? alertaRiesgo;
  final bool recalculando;

  @override
  Widget build(BuildContext context) {
    final alto = alertaRiesgo?.nivel == 'alto';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: colorSigis,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Row(
              children: [
                Icon(_icono(paso.instruccion), color: Colors.white, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        distancia,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        recalculando
                            ? 'Calculando una ruta nueva…'
                            : paso.instruccion,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                        ),
                      ),
                      if (!recalculando && paso.calle.isNotEmpty)
                        Text(
                          paso.calle,
                          style: const TextStyle(color: Color(0xFFD7EFE6)),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (alertaRiesgo != null) ...[
          const SizedBox(height: 8),
          Material(
            color: alto ? colorAlto : colorMedio,
            borderRadius: BorderRadius.circular(14),
            elevation: alto ? 6 : 2,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                alto ? 12 : 10,
                14,
                alto ? 12 : 10,
              ),
              child: Row(
                children: [
                  Icon(
                    alto ? Icons.warning_amber_rounded : Icons.info_outline,
                    color: Colors.white,
                    size: alto ? 28 : 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tituloAlertaRiesgo(alertaRiesgo!.nivel),
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: alto ? 16 : 15,
                          ),
                        ),
                        Text(
                          distanciaZonaRiesgo(alertaRiesgo!.distanciaMetros),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                          ),
                        ),
                        // Un solo dato, sin voz: no es para leer mientras se
                        // maneja, solo para dar contexto de un vistazo.
                        if (alertaRiesgo!.tipo != null)
                          Text(
                            'Más frecuente: '
                            '${textoTipoSiniestro(alertaRiesgo!.tipo).toLowerCase()}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                            ),
                          ),
                        const Text(
                          explicacionAlertaRiesgo,
                          style: TextStyle(color: Colors.white, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class HojaRuta extends StatelessWidget {
  const HojaRuta({
    super.key,
    required this.opciones,
    required this.seleccion,
    required this.navegando,
    required this.cargando,
    required this.onElegir,
    required this.onIniciar,
    required this.onSalir,
    this.error,
    this.llegada,
    this.abierto = true,
    this.onAlternar,
    this.vozActiva = true,
    this.onAlternarVoz,
    this.recalculando = false,
    this.panelZona,
    this.ventana,
  });

  final List<OpcionRuta> opciones;
  final int seleccion;
  final bool navegando;
  final bool cargando;
  final String? error;
  final String? llegada;
  final bool abierto;
  final VoidCallback? onAlternar;
  final ValueChanged<int> onElegir;
  final VoidCallback onIniciar;
  final VoidCallback onSalir;
  final bool vozActiva;
  final VoidCallback? onAlternarVoz;
  final bool recalculando;

  /// Panel de zona (resumen de la cuadra tocada). Va dentro de la hoja para no
  /// tapar el mapa arriba; al cerrar la hoja se oculta y queda tiempo y km.
  final Widget? panelZona;

  /// Texto de [textoVentanaRiesgo], o null.
  final String? ventana;

  @override
  Widget build(BuildContext context) {
    final elegida = opciones.isEmpty
        ? null
        : opciones[seleccion.clamp(0, opciones.length - 1)];
    final contenido = navegando && elegida != null
        ? _enCurso(context, elegida)
        : _eleccion(context, elegida);
    return Material(
      elevation: 12,
      shadowColor: const Color(0x330E6B57),
      borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      color: Colors.white,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 6, 16, abierto ? 16 : 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AsaPanel(abierto: abierto, onAlternar: onAlternar),
            if (!abierto)
              _resumenCerrado(elegida)
            else
              // Con el panel de zona la hoja crece: se limita su alto para que
              // siempre quede mapa a la vista, y lo que sobra se desplaza.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.62,
                ),
                child: SingleChildScrollView(child: contenido),
              ),
          ],
        ),
      ),
    );
  }

  Widget _resumenCerrado(OpcionRuta? elegida) {
    return Text(
      textoHojaCerrada(
        elegida: elegida,
        navegando: navegando,
        llegada: llegada,
        error: error,
        cargando: cargando,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontWeight: FontWeight.w700,
        color: colorSigisOscuro,
      ),
    );
  }

  Widget _eleccion(BuildContext context, OpcionRuta? elegida) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          elegida?.rol == 'red' ? 'Recorrido en bus' : 'Elige cómo llegar',
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: colorSigisOscuro,
          ),
        ),
        if (ventana != null && elegida?.rol != 'red') ...[
          const SizedBox(height: 2),
          Text(ventana!, style: Theme.of(context).textTheme.bodySmall),
        ],
        const SizedBox(height: 8),
        if (elegida?.rol != 'red') ...[
          const LeyendaRiesgo(),
          const SizedBox(height: 10),
        ],
        if (cargando)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(child: CircularProgressIndicator(color: colorSigis)),
          )
        else if (error != null)
          Text(error!, style: const TextStyle(color: colorAlto))
        else
          SizedBox(
            height: 168,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: opciones.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, indice) {
                final opcion = opciones[indice];
                return _TarjetaOpcion(
                  opcion: opcion,
                  activa: indice == seleccion,
                  onTap: () => onElegir(indice),
                );
              },
            ),
          ),
        if (!cargando && error == null && elegida != null) ...[
          const SizedBox(height: 8),
          if (elegida.rol == 'red')
            _ItinerarioRed(pasos: elegida.pasos)
          else
            Text(elegida.detalle, style: Theme.of(context).textTheme.bodySmall),
          if (elegida.rol == 'red') ...[
            const SizedBox(height: 6),
            Text(elegida.detalle, style: Theme.of(context).textTheme.bodySmall),
          ],
          const SizedBox(height: 8),
          AvisoLimiteRiesgo(texto: avisoRiesgoDeRuta(elegida.rol)),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: colorSigis,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: onIniciar,
              icon: const Icon(Icons.navigation),
              label: Text(
                'Iniciar ruta · ${textoDuracion(elegida.duracionSegundos)}',
              ),
            ),
          ),
        ],
        if (panelZona != null) ...[const SizedBox(height: 10), panelZona!],
      ],
    );
  }

  Widget _enCurso(BuildContext context, OpcionRuta elegida) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              textoDuracion(elegida.duracionSegundos),
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 16),
            Text(textoDistancia(elegida.distanciaMetros)),
            const Spacer(),
            if (llegada != null)
              Text(
                '$llegada llegada',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          recalculando
              ? 'Te saliste de la ruta. Calculando una nueva…'
              : elegida.subtitulo,
          style: TextStyle(color: recalculando ? colorMedio : colorSigis),
        ),
        if (elegida.rol == 'red' && elegida.pasos.isNotEmpty) ...[
          const SizedBox(height: 8),
          _ItinerarioRed(pasos: elegida.pasos),
        ],
        if (elegida.zonasAltas > 0) ...[
          const SizedBox(height: 8),
          Text(
            'Tramos con mayor incidencia en el camino · ${elegida.zonasAltas} zona alta.',
            style: const TextStyle(color: colorAlto),
          ),
        ],
        if (panelZona != null) ...[const SizedBox(height: 10), panelZona!],
        const SizedBox(height: 12),
        Row(
          children: [
            if (onAlternarVoz != null) ...[
              IconButton(
                tooltip: vozActiva ? 'Silenciar voz' : 'Activar voz',
                onPressed: onAlternarVoz,
                icon: Icon(
                  vozActiva ? Icons.volume_up : Icons.volume_off,
                  color: colorSigis,
                ),
              ),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: OutlinedButton(
                onPressed: onSalir,
                child: const Text('Salir'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Lo que queda a la vista con la hoja de ruta cerrada: solo tiempo y km (y la
/// hora de llegada mientras se navega), para tapar lo menos posible del mapa.
String textoHojaCerrada({
  required OpcionRuta? elegida,
  required bool navegando,
  String? llegada,
  String? error,
  bool cargando = false,
}) {
  if (elegida == null) {
    return error ?? (cargando ? 'Calculando rutas…' : 'Sin ruta');
  }
  final partes = [
    textoDuracion(elegida.duracionSegundos),
    textoDistancia(elegida.distanciaMetros),
    if (navegando && llegada != null) 'llegada $llegada',
  ];
  return partes.join(' · ');
}

/// Primera línea del panel de zona. Con una cuadra, la frecuencia es la misma
/// cifra del título de esa cuadra; sin ella, los siniestros de un círculo.
String textoFrecuenciaZona({
  required int frecuencia,
  required String alcance,
  int? radioMetros,
  int? anioDesde,
  int? anioHasta,
}) {
  final cuantos = frecuencia == 1
      ? '1 siniestro'
      : '${_conPuntos(frecuencia)} siniestros';
  final donde = alcance == 'cuadra'
      ? 'en esta cuadra'
      : 'a menos de ${radioMetros ?? 500} m';
  final periodo = anioDesde == null || anioHasta == null
      ? ''
      : anioDesde == anioHasta
      ? ' ($anioDesde)'
      : ' ($anioDesde–$anioHasta)';
  return 'Frecuencia: $cuantos $donde$periodo';
}

/// Franja horaria del servidor (`12_17 (tarde)`) en palabras.
String textoHorarioZona(String franja) {
  final clave = franja.split(' ').first;
  return switch (clave) {
    '06_11' => 'mañana (6 a 12 h)',
    '12_17' => 'tarde (12 a 18 h)',
    '18_21' => 'noche (18 a 22 h)',
    '22_05' => 'madrugada (22 a 6 h)',
    _ => franja,
  };
}

String _conPuntos(int valor) {
  final texto = valor.abs().toString();
  final buffer = StringBuffer(valor < 0 ? '-' : '');
  for (var i = 0; i < texto.length; i++) {
    if (i > 0 && (texto.length - i) % 3 == 0) {
      buffer.write('.');
    }
    buffer.write(texto[i]);
  }
  return buffer.toString();
}

/// Panel de zona dentro de la hoja de ruta: resumen de la cuadra tocada.
class PanelZona extends StatelessWidget {
  const PanelZona({
    super.key,
    this.lineas = const [],
    this.cargando = false,
    this.error,
    this.onCerrar,
  });

  final List<String> lineas;
  final bool cargando;
  final String? error;
  final VoidCallback? onCerrar;

  static const ayuda =
      'Toca una cuadra del mapa para ver cuántos siniestros tuvo, '
      'el tipo y la causa más frecuentes.';

  @override
  Widget build(BuildContext context) {
    final chica = Theme.of(context).textTheme.bodySmall;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFF2F7F5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFD8E5DF)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.info_outline, size: 16, color: colorSigis),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Panel de zona',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              if (onCerrar != null)
                IconButton(
                  tooltip: 'Cerrar panel de zona',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  onPressed: onCerrar,
                  icon: const Icon(Icons.close, size: 18, color: colorSigis),
                ),
            ],
          ),
          if (cargando)
            Text('Consultando información de la zona…', style: chica)
          else if (error != null)
            Text(error!, style: chica)
          else if (lineas.isEmpty)
            Text(ayuda, style: chica)
          else
            for (final linea in lineas) Text(linea, style: chica),
        ],
      ),
    );
  }
}

/// Va pegada al botón «Iniciar ruta», con letra legible y contraste alto: en el
/// piloto, en letra chica y gris casi nadie la vio.
///
/// «Riesgo histórico» combina los siniestros 2022-2025 y cómo es la vía, no
/// solo los siniestros: hay tramos de riesgo alto sin ninguno registrado.
const avisoRiesgoRuta =
    'Esta ruta pasa por menos tramos de riesgo histórico (según los siniestros '
    'de 2022 a 2025 y cómo es la vía). No es una ruta sin riesgo: ninguna ruta '
    'elimina el riesgo.';

const avisoSinRiesgoBus =
    'El recorrido en bus no incluye riesgo: SIGIS solo calcula el riesgo '
    'histórico para auto y a pie. Que no aparezca no significa que sea más seguro.';

const avisoRiesgoRutaOptima =
    'Esta ruta es la más corta y también la que pasa por menos tramos de riesgo '
    'histórico (según los siniestros de 2022 a 2025 y cómo es la vía). No es '
    'una ruta sin riesgo: ninguna ruta elimina el riesgo.';

const avisoRiesgoRutaMixta =
    'Esta ruta equilibra el tiempo de viaje y el riesgo histórico de sus tramos '
    '(siniestros de 2022 a 2025 y cómo es la vía). Ninguna ruta elimina el '
    'riesgo.';

const avisoRiesgoRutaDirecta =
    'Esta ruta es la más directa, pero pasa por más tramos de riesgo histórico '
    '(siniestros de 2022 a 2025 y cómo es la vía) que la de menor riesgo. '
    'Ninguna ruta elimina el riesgo.';

/// Aviso bajo el botón «Iniciar ruta» según la opción elegida. Antes salía
/// siempre el de la recomendada, también al elegir la mixta o la directa.
String avisoRiesgoDeRuta(String rol) => switch (rol) {
  'red' => avisoSinRiesgoBus,
  'optima' => avisoRiesgoRutaOptima,
  'mixta' => avisoRiesgoRutaMixta,
  'rapida' => avisoRiesgoRutaDirecta,
  _ => avisoRiesgoRuta,
};

class AvisoLimiteRiesgo extends StatelessWidget {
  const AvisoLimiteRiesgo({super.key, required this.texto});

  final String texto;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4E0),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorMedio),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, size: 20, color: Color(0xFF8A5A00)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              texto,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF3D2A00),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Aviso de velocidad dentro de la app, además de la notificación del sistema.
class AvisoVelocidad extends StatelessWidget {
  const AvisoVelocidad({super.key, required this.mensaje, this.onCerrar});

  final String mensaje;
  final VoidCallback? onCerrar;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: colorMedio,
      borderRadius: BorderRadius.circular(14),
      elevation: 4,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
        child: Row(
          children: [
            const Icon(Icons.speed, color: Colors.white, size: 26),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    tituloAlertaVelocidad,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                  Text(
                    mensaje,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ],
              ),
            ),
            if (onCerrar != null)
              IconButton(
                tooltip: 'Cerrar aviso',
                onPressed: onCerrar,
                icon: const Icon(Icons.close, color: Colors.white),
              ),
          ],
        ),
      ),
    );
  }
}

class LeyendaRiesgo extends StatelessWidget {
  const LeyendaRiesgo({super.key});

  @override
  Widget build(BuildContext context) {
    return const Row(
      children: [
        _PuntoLeyenda(color: colorBajo, texto: 'Bajo'),
        SizedBox(width: 12),
        _PuntoLeyenda(color: colorMedio, texto: 'Medio'),
        SizedBox(width: 12),
        _PuntoLeyenda(color: colorAlto, texto: 'Alto'),
      ],
    );
  }
}

class _TarjetaOpcion extends StatelessWidget {
  const _TarjetaOpcion({
    required this.opcion,
    required this.activa,
    required this.onTap,
  });

  final OpcionRuta opcion;
  final bool activa;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: activa ? colorMenta : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: activa ? colorSigis : const Color(0xFFE4E0D8),
          width: activa ? 2 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          width: 210,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        opcion.etiqueta.toUpperCase(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: activa ? colorSigis : const Color(0xFF4A4740),
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          height: 1.2,
                        ),
                      ),
                    ),
                    Icon(
                      activa
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      size: 18,
                      color: activa ? colorSigis : const Color(0xFFB0AAA2),
                    ),
                  ],
                ),
                const Spacer(),
                Text(
                  textoDuracion(opcion.duracionSegundos),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(textoDistancia(opcion.distanciaMetros)),
                Text(
                  opcion.subtitulo,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PuntoLeyenda extends StatelessWidget {
  const _PuntoLeyenda({required this.color, required this.texto});

  final Color color;
  final String texto;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(texto, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

class AsaPanel extends StatelessWidget {
  const AsaPanel({super.key, required this.abierto, this.onAlternar});

  final bool abierto;
  final VoidCallback? onAlternar;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onAlternar,
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        height: 28,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: colorBorde,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const Align(
              alignment: Alignment.centerLeft,
              child: Icon(Icons.route, size: 16, color: colorSigis),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Icon(
                abierto ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up,
                color: colorSigis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Marca extends StatelessWidget {
  const _Marca();

  @override
  Widget build(BuildContext context) {
    return const Row(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: colorSigis,
            borderRadius: BorderRadius.all(Radius.circular(8)),
          ),
          child: SizedBox(
            width: 28,
            height: 28,
            child: Icon(Icons.route, color: Colors.white, size: 16),
          ),
        ),
        SizedBox(width: 8),
        Text(
          'SIGIS',
          style: TextStyle(
            color: colorSigisOscuro,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.4,
          ),
        ),
      ],
    );
  }
}

class _ModoViaje {
  const _ModoViaje(this.id, this.icono, this.etiqueta);

  final String id;
  final IconData icono;
  final String etiqueta;
}

class _Perfil extends StatelessWidget {
  const _Perfil({required this.activo, required this.onElegir});

  final String activo;
  final ValueChanged<String> onElegir;

  static const _modos = [
    _ModoViaje('pie', Icons.directions_walk, 'A pie'),
    _ModoViaje('auto', Icons.directions_car, 'En auto'),
    _ModoViaje('red', Icons.directions_bus, 'Bus (Red)'),
  ];

  @override
  Widget build(BuildContext context) {
    final actual = _modos.firstWhere(
      (modo) => modo.id == activo,
      orElse: () => _modos[1],
    );
    return PopupMenuButton<String>(
      tooltip: 'Cómo vas',
      onSelected: onElegir,
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      itemBuilder: (context) {
        return [
          for (final modo in _modos)
            PopupMenuItem(
              value: modo.id,
              child: Row(
                children: [
                  Icon(
                    modo.icono,
                    size: 18,
                    color: modo.id == activo
                        ? colorSigis
                        : const Color(0xFF5C5852),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    modo.etiqueta,
                    style: TextStyle(
                      color: modo.id == activo
                          ? colorSigis
                          : const Color(0xFF1C1A17),
                      fontWeight: modo.id == activo
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
        ];
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colorMenta,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: colorBorde),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(actual.icono, size: 18, color: colorSigis),
            const SizedBox(width: 6),
            Text(
              actual.etiqueta,
              style: const TextStyle(
                color: colorSigisOscuro,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
            const Icon(Icons.keyboard_arrow_down, size: 18, color: colorSigis),
          ],
        ),
      ),
    );
  }
}

IconData _icono(String instruccion) {
  final texto = instruccion.toLowerCase();
  if (texto.contains('transbordo')) {
    return Icons.transfer_within_a_station;
  }
  if (texto.contains('metro')) {
    return Icons.subway;
  }
  if (texto.contains('tren')) {
    return Icons.train;
  }
  if (texto.contains('bus') || texto.contains('micro')) {
    return Icons.directions_bus;
  }
  if (texto.contains('camin')) {
    return Icons.directions_walk;
  }
  if (texto.contains('derecha')) {
    return Icons.turn_right;
  }
  if (texto.contains('izquierda')) {
    return Icons.turn_left;
  }
  if (texto.contains('recto') || texto.contains('contin')) {
    return Icons.straight;
  }
  return Icons.navigation;
}

class _ItinerarioRed extends StatelessWidget {
  const _ItinerarioRed({required this.pasos});

  final List<PasoNav> pasos;

  @override
  Widget build(BuildContext context) {
    if (pasos.isEmpty) {
      return const Text('No hay paraderos entre esos puntos.');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < pasos.length; i++) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(_icono(pasos[i].instruccion), size: 18, color: colorSigis),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  pasos[i].instruccion,
                  style: const TextStyle(height: 1.25),
                ),
              ),
            ],
          ),
          if (i + 1 < pasos.length) const SizedBox(height: 6),
        ],
      ],
    );
  }
}

List<List<double>> _coordenadas(Object? crudas) {
  if (crudas is! List) {
    return const [];
  }
  final coordenadas = <List<double>>[];
  for (final par in crudas) {
    if (par is! List || par.length < 2) {
      continue;
    }
    final coordenada = coordenadaDeNumeros(par[0], par[1]);
    if (coordenada != null) {
      coordenadas.add([coordenada.lng, coordenada.lat]);
    }
  }
  return coordenadas;
}

List<PasoNav> _pasos(Object? crudos) {
  if (crudos is! List) {
    return const [];
  }
  final pasos = <PasoNav>[];
  for (final item in crudos) {
    if (item is! Map) {
      continue;
    }
    final instruccion = item['instruccion']?.toString().trim() ?? '';
    if (instruccion.isEmpty) {
      continue;
    }
    pasos.add(
      PasoNav(
        instruccion: instruccion,
        calle: item['calle']?.toString() ?? '',
        distanciaMetros: _numero(item['distancia_metros']) ?? 0,
        duracionSegundos: _numero(item['duracion_segundos']) ?? 0,
        lng: _numero(item['lng']),
        lat: _numero(item['lat']),
      ),
    );
  }
  return pasos;
}

double? _numero(Object? valor) {
  if (valor is num) {
    return valor.toDouble();
  }
  if (valor is String) {
    return double.tryParse(valor);
  }
  return null;
}
