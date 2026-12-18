import 'dart:convert';

import 'package:http/http.dart' as http;

/// Un lugar reconocido: la ubicación de la persona o una dirección buscada.
class Lugar {
  const Lugar({
    required this.nombre,
    required this.detalle,
    required this.lng,
    required this.lat,
    this.esAqui = false,
  });

  final String nombre;
  final String detalle;
  final double lng;
  final double lat;

  /// True cuando el punto sale del GPS y no de una búsqueda.
  final bool esAqui;
}

class Coordenada {
  const Coordenada(this.lng, this.lat);

  final double lng;
  final double lat;
}

/// Cómo se recorre el camino. En auto usa tráfico y, si Mapbox no lo tiene,
/// el cálculo vuelve a pedir el perfil de manejo común.
enum PerfilRuta {
  auto('driving-traffic', 'En auto'),
  aPie('walking', 'A pie'),
  bus('red', 'En bus');

  const PerfilRuta(this.codigo, this.etiqueta);

  final String codigo;
  final String etiqueta;
}

class Paso {
  const Paso({
    required this.instruccion,
    required this.distanciaMetros,
    required this.duracionSegundos,
  });

  final String instruccion;
  final double distanciaMetros;
  final double duracionSegundos;
}

class Ruta {
  const Ruta({
    required this.distanciaMetros,
    required this.duracionSegundos,
    required this.coordenadas,
    required this.pasos,
    this.nota,
    this.modo = 'calle',
  });

  final double distanciaMetros;
  final double duracionSegundos;

  /// Pares `[longitud, latitud]` del trazo.
  final List<List<double>> coordenadas;
  final List<Paso> pasos;
  final String? nota;

  /// `red` pinta el trazo con el color de los buses de Santiago.
  final String modo;
}

class FalloLugar implements Exception {
  FalloLugar(this.mensaje, {this.reintentar = false});

  final String mensaje;

  /// El perfil con tráfico no sirvió y conviene probar el de manejo.
  final bool reintentar;

  @override
  String toString() => mensaje;
}

Coordenada? coordenadaDeNumeros(Object? lng, Object? lat) {
  final oeste = _numero(lng);
  final norte = _numero(lat);
  if (oeste == null || norte == null) {
    return null;
  }
  if (oeste < -180 || oeste > 180 || norte < -90 || norte > 90) {
    return null;
  }
  return Coordenada(oeste, norte);
}

String textoDistancia(double metros) {
  if (metros < 1000) {
    final redondeado = metros.round();
    return '${redondeado < 1 ? 1 : redondeado} m';
  }
  final kilometros = metros / 1000;
  if (kilometros >= 100) {
    return '${kilometros.round()} km';
  }
  return '${kilometros.toStringAsFixed(1).replaceAll('.', ',')} km';
}

String textoDuracion(double segundos) {
  final minutos = (segundos / 60).round();
  final total = minutos < 1 ? 1 : minutos;
  if (total < 60) {
    return '$total min';
  }
  final horas = total ~/ 60;
  final resto = total % 60;
  if (resto == 0) {
    return '$horas h';
  }
  return '$horas h $resto min';
}

Uri uriBusqueda({
  required String consulta,
  required String token,
  double? cercaLng,
  double? cercaLat,
  bool inverso = false,
}) {
  final parametros = <String, String>{
    'access_token': token,
    'language': 'es',
    'limit': inverso ? '1' : '6',
  };
  if (!inverso) {
    parametros['autocomplete'] = 'true';
    parametros['country'] = 'cl';
    parametros['limit'] = '8';
    parametros['types'] = 'address,poi,place,locality,neighborhood,postcode';
    if (cercaLng != null && cercaLat != null) {
      parametros['proximity'] = '${_coord(cercaLng)},${_coord(cercaLat)}';
    }
  }
  return Uri.https(
    'api.mapbox.com',
    '/geocoding/v5/mapbox.places/${consulta.trim()}.json',
    parametros,
  );
}

Uri uriRuta({
  required String token,
  required Lugar origen,
  required Lugar destino,
  required String perfil,
}) {
  final puntos =
      '${_coord(origen.lng)},${_coord(origen.lat)};${_coord(destino.lng)},${_coord(destino.lat)}';
  return Uri.https('api.mapbox.com', '/directions/v5/mapbox/$perfil/$puntos', {
    'alternatives': 'false',
    'geometries': 'geojson',
    'language': 'es',
    'overview': 'full',
    'steps': 'true',
    'access_token': token,
  });
}

/// Chile continental, Juan Fernández y Rapa Nui.
bool coordenadaEnChile(double lng, double lat) {
  final continental =
      lng >= -76.2 && lng <= -66.0 && lat >= -56.2 && lat <= -17.4;
  final juanFernandez =
      lng >= -81.2 && lng <= -77.5 && lat >= -34.0 && lat <= -33.4;
  final rapaNui =
      lng >= -109.6 && lng <= -109.0 && lat >= -27.3 && lat <= -26.9;
  return continental || juanFernandez || rapaNui;
}

bool _featureEnChile(Map item, double lng, double lat) {
  final contexto = item['context'];
  if (contexto is List) {
    for (final parte in contexto) {
      if (parte is! Map) {
        continue;
      }
      final id = parte['id']?.toString() ?? '';
      if (!id.startsWith('country')) {
        continue;
      }
      return parte['short_code']?.toString().toLowerCase() == 'cl';
    }
  }
  final nombre = (item['place_name'] as String?)?.toLowerCase() ?? '';
  if (nombre.contains('chile')) {
    return true;
  }
  return coordenadaEnChile(lng, lat);
}

List<Lugar> lugaresDesdeJson(Object? cuerpo, {bool soloChile = false}) {
  if (cuerpo is! Map) {
    throw FalloLugar('Mapbox no devolvió direcciones.');
  }
  final features = cuerpo['features'];
  if (features is! List) {
    return const [];
  }
  final lugares = <Lugar>[];
  for (final item in features) {
    if (item is! Map) {
      continue;
    }
    final center = item['center'];
    if (center is! List || center.length < 2) {
      continue;
    }
    final coordenada = coordenadaDeNumeros(center[0], center[1]);
    if (coordenada == null) {
      continue;
    }
    final texto = (item['text'] as String?)?.trim() ?? '';
    final completo = (item['place_name'] as String?)?.trim() ?? '';
    final nombre = texto.isNotEmpty ? texto : completo;
    if (nombre.isEmpty) {
      continue;
    }
    if (soloChile && !_featureEnChile(item, coordenada.lng, coordenada.lat)) {
      continue;
    }
    lugares.add(
      Lugar(
        nombre: nombre,
        detalle: completo,
        lng: coordenada.lng,
        lat: coordenada.lat,
      ),
    );
  }
  return lugares;
}

Ruta rutaDesdeJson(Object? cuerpo) {
  if (cuerpo is! Map) {
    throw FalloLugar('Mapbox no devolvió la ruta.');
  }
  final code = cuerpo['code']?.toString();
  if (code != null && code != 'Ok') {
    if (code == 'NoRoute') {
      throw FalloLugar('No hay un camino entre esos dos puntos.');
    }
    final message = cuerpo['message']?.toString().trim() ?? '';
    throw FalloLugar(
      message.isEmpty ? 'Mapbox no pudo trazar la ruta ($code).' : message,
      reintentar: true,
    );
  }
  final routes = cuerpo['routes'];
  if (routes is! List || routes.isEmpty || routes.first is! Map) {
    throw FalloLugar('Mapbox no devolvió un camino.', reintentar: true);
  }
  final route = routes.first as Map;
  final distancia = _numero(route['distance']);
  final duracion = _numero(route['duration']);
  final geometry = route['geometry'];
  if (distancia == null || duracion == null || geometry is! Map) {
    throw FalloLugar('La ruta llegó incompleta.', reintentar: true);
  }
  final crudas = geometry['coordinates'];
  if (crudas is! List) {
    throw FalloLugar('La ruta no tiene trazo.', reintentar: true);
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
  if (coordenadas.length < 2) {
    throw FalloLugar('La ruta no tiene trazo.', reintentar: true);
  }
  return Ruta(
    distanciaMetros: distancia,
    duracionSegundos: duracion,
    coordenadas: coordenadas,
    pasos: _pasos(route['legs']),
  );
}

String geojsonDeRuta({
  required Ruta ruta,
  required Lugar origen,
  required Lugar destino,
}) {
  return jsonEncode({
    'type': 'FeatureCollection',
    'features': [
      {
        'type': 'Feature',
        'geometry': {'type': 'LineString', 'coordinates': ruta.coordenadas},
        'properties': {'rol': 'trazo', 'modo': ruta.modo},
      },
      {
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [origen.lng, origen.lat],
        },
        'properties': {'rol': 'origen'},
      },
      {
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [destino.lng, destino.lat],
        },
        'properties': {'rol': 'destino'},
      },
    ],
  });
}

Future<List<Lugar>> buscarLugares({
  required String token,
  required String consulta,
  double? cercaLng,
  double? cercaLat,
  bool inverso = false,
}) async {
  _exigirToken(token, ruta: false);
  final texto = consulta.trim();
  if (texto.isEmpty) {
    return const [];
  }
  final uri = uriBusqueda(
    consulta: texto,
    token: token,
    cercaLng: cercaLng,
    cercaLat: cercaLat,
    inverso: inverso,
  );
  final cuerpo = await _consultar(uri, ruta: false);
  return lugaresDesdeJson(cuerpo, soloChile: !inverso);
}

Future<Ruta> calcularRuta({
  required String token,
  required Lugar origen,
  required Lugar destino,
  PerfilRuta perfil = PerfilRuta.auto,
  String? apiBase,
}) async {
  if (perfil == PerfilRuta.bus) {
    return _pedirRed(apiBase: apiBase, origen: origen, destino: destino);
  }
  try {
    return await _pedirRuta(
      token: token,
      origen: origen,
      destino: destino,
      perfil: perfil.codigo,
    );
  } on FalloLugar catch (error) {
    if (perfil == PerfilRuta.auto && error.reintentar) {
      return _pedirRuta(
        token: token,
        origen: origen,
        destino: destino,
        perfil: 'driving',
      );
    }
    rethrow;
  }
}

Future<Ruta> _pedirRuta({
  required String token,
  required Lugar origen,
  required Lugar destino,
  required String perfil,
}) async {
  _exigirToken(token, ruta: true);
  _validar(origen);
  _validar(destino);
  final uri = uriRuta(
    token: token,
    origen: origen,
    destino: destino,
    perfil: perfil,
  );
  final cuerpo = await _consultar(uri, ruta: true);
  return rutaDesdeJson(cuerpo);
}

Ruta rutaDesdeRed(Object? cuerpo) {
  if (cuerpo is! Map || cuerpo['ok'] != true) {
    final detalle = cuerpo is Map ? cuerpo['detalle']?.toString().trim() : null;
    throw FalloLugar(
      detalle != null && detalle.isNotEmpty
          ? detalle
          : 'No pude armar el recorrido en bus.',
    );
  }
  final distancia = _numero(cuerpo['distancia_metros']);
  final duracion = _numero(cuerpo['duracion_segundos']);
  final crudas = cuerpo['coordenadas'];
  if (distancia == null || duracion == null || crudas is! List) {
    throw FalloLugar('La ruta RED llegó incompleta.');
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
  if (coordenadas.length < 2) {
    throw FalloLugar('La ruta RED no tiene trazo.');
  }
  final nota = cuerpo['nota']?.toString().trim();
  return Ruta(
    distanciaMetros: distancia,
    duracionSegundos: duracion,
    coordenadas: coordenadas,
    pasos: _pasosRed(cuerpo['pasos']),
    nota: nota != null && nota.isNotEmpty ? nota : null,
    modo: 'red',
  );
}

List<Paso> _pasosRed(Object? crudos) {
  if (crudos is! List) {
    return const [];
  }
  final pasos = <Paso>[];
  for (final item in crudos) {
    if (item is! Map) {
      continue;
    }
    final instruccion = item['instruccion']?.toString().trim() ?? '';
    if (instruccion.isEmpty) {
      continue;
    }
    pasos.add(
      Paso(
        instruccion: instruccion,
        distanciaMetros: _numero(item['distancia_metros']) ?? 0,
        duracionSegundos: _numero(item['duracion_segundos']) ?? 0,
      ),
    );
  }
  return pasos;
}

Future<Ruta> _pedirRed({
  required String? apiBase,
  required Lugar origen,
  required Lugar destino,
}) async {
  final base = apiBase?.replaceAll(RegExp(r'/+$'), '');
  if (base == null || base.isEmpty) {
    throw FalloLugar('Falta la dirección de la API para calcular el bus.');
  }
  _validar(origen);
  _validar(destino);
  final uri = Uri.parse('$base/red/ruta').replace(
    queryParameters: {
      'origen_lng': _coord(origen.lng),
      'origen_lat': _coord(origen.lat),
      'destino_lng': _coord(destino.lng),
      'destino_lat': _coord(destino.lat),
    },
  );
  try {
    final respuesta = await http.get(uri).timeout(const Duration(seconds: 45));
    final cuerpo = _decodificar(respuesta.body);
    if (respuesta.statusCode == 404) {
      throw FalloLugar(
        'La API todavía no calcula buses RED. Reinicia el servidor.',
      );
    }
    if (respuesta.statusCode != 200 && cuerpo is! Map) {
      throw FalloLugar('La API no calculó el bus (${respuesta.statusCode}).');
    }
    return rutaDesdeRed(cuerpo);
  } on FalloLugar {
    rethrow;
  } catch (error) {
    throw FalloLugar('No llegué a la API para calcular el bus. $error');
  }
}

Future<Object?> _consultar(Uri uri, {required bool ruta}) async {
  try {
    final respuesta = await http.get(uri).timeout(const Duration(seconds: 15));
    final cuerpo = _decodificar(respuesta.body);
    if (respuesta.statusCode == 401 || respuesta.statusCode == 403) {
      throw FalloLugar(
        ruta
            ? 'El token de Mapbox no puede calcular rutas. Activa Directions API en el token público.'
            : 'El token de Mapbox no puede buscar direcciones. Activa Geocoding API en el token público.',
      );
    }
    if (respuesta.statusCode != 200) {
      final message = cuerpo is Map
          ? cuerpo['message']?.toString().trim()
          : null;
      throw FalloLugar(
        message != null && message.isNotEmpty
            ? message
            : ruta
            ? 'Mapbox no calculó la ruta (${respuesta.statusCode}).'
            : 'Mapbox no buscó la dirección (${respuesta.statusCode}).',
        reintentar: ruta,
      );
    }
    return cuerpo;
  } on FalloLugar {
    rethrow;
  } catch (error) {
    throw FalloLugar(
      ruta
          ? 'No llegué a Mapbox para calcular la ruta. $error'
          : 'No llegué a Mapbox para buscar la dirección. $error',
    );
  }
}

void _exigirToken(String token, {required bool ruta}) {
  if (token.isEmpty) {
    throw FalloLugar(
      ruta
          ? 'Falta el token de Mapbox para calcular la ruta.'
          : 'Falta el token de Mapbox para buscar direcciones.',
    );
  }
}

void _validar(Lugar lugar) {
  if (lugar.lng < -180 ||
      lugar.lng > 180 ||
      lugar.lat < -90 ||
      lugar.lat > 90) {
    throw FalloLugar('La coordenada de "${lugar.nombre}" no es válida.');
  }
}

Object? _decodificar(String body) {
  try {
    return jsonDecode(body);
  } catch (_) {
    return null;
  }
}

List<Paso> _pasos(Object? legs) {
  if (legs is! List) {
    return const [];
  }
  final pasos = <Paso>[];
  for (final leg in legs) {
    if (leg is! Map) {
      continue;
    }
    final steps = leg['steps'];
    if (steps is! List) {
      continue;
    }
    for (final step in steps) {
      if (step is! Map) {
        continue;
      }
      final maneuver = step['maneuver'];
      final instruccion = maneuver is Map
          ? (maneuver['instruction'] as String? ?? '').trim()
          : '';
      if (instruccion.isEmpty) {
        continue;
      }
      pasos.add(
        Paso(
          instruccion: instruccion,
          distanciaMetros: _numero(step['distance']) ?? 0,
          duracionSegundos: _numero(step['duration']) ?? 0,
        ),
      );
    }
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

String _coord(double valor) => valor.toStringAsFixed(6);
