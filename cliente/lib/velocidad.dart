import 'dart:math' as math;

import 'package:sigis/navegacion.dart';

/// Una lectura de GPS. La velocidad sale de dos lecturas separadas un minuto.
class MuestraGps {
  const MuestraGps({
    required this.momento,
    required this.lng,
    required this.lat,
    required this.precisionMetros,
  });

  final DateTime momento;
  final double lng;
  final double lat;
  final double precisionMetros;
}

/// Resultado de comparar dos lecturas. [kmh] es nulo si la muestra no sirve.
class CalculoVelocidad {
  const CalculoVelocidad({this.kmh, this.rumbo, this.omision});

  final double? kmh;
  final double? rumbo;
  final String? omision;

  bool get valida => kmh != null;
}

class LimiteCalle {
  const LimiteCalle({
    required this.enRm,
    this.limiteKmh,
    this.calle,
    this.fuente,
    this.detalle = '',
  });

  final bool enRm;
  final int? limiteKmh;
  final String? calle;
  final String? fuente;
  final String detalle;

  factory LimiteCalle.fromJson(Map<String, dynamic> json) {
    final limite = json['limite_kmh'];
    int? kilometros;
    if (limite is num) {
      kilometros = limite.round();
    } else {
      kilometros = int.tryParse(limite?.toString() ?? '');
    }
    return LimiteCalle(
      enRm: json['en_rm'] == true,
      limiteKmh: kilometros,
      calle: json['calle']?.toString(),
      fuente: json['fuente']?.toString(),
      detalle: json['detalle']?.toString() ?? '',
    );
  }
}

const ventanaMinSegundos = 55;
const ventanaMaxSegundos = 90;
const precisionMaxMetros = 50.0;

/// Por debajo de esto no se considera que la persona va conduciendo.
const kmhMinimoConduciendo = 15;

/// Devuelve null si todavía no pasó un minuto: hay que conservar la lectura anterior.
CalculoVelocidad? calcularVelocidadMinuto(
  MuestraGps anterior,
  MuestraGps actual,
) {
  final segundos =
      actual.momento.difference(anterior.momento).inMilliseconds / 1000.0;
  if (segundos < ventanaMinSegundos) {
    return null;
  }
  if (segundos > ventanaMaxSegundos) {
    return const CalculoVelocidad(
      omision: 'Pasó más de un minuto entre lecturas. Empiezo de nuevo.',
    );
  }
  if (anterior.precisionMetros > precisionMaxMetros ||
      actual.precisionMetros > precisionMaxMetros ||
      anterior.precisionMetros < 0 ||
      actual.precisionMetros < 0) {
    return const CalculoVelocidad(
      omision: 'La precisión del GPS no alcanza para calcular la velocidad.',
    );
  }
  final metros = distanciaMetros(
    anterior.lng,
    anterior.lat,
    actual.lng,
    actual.lat,
  );
  final kmh = metros / segundos * 3.6;
  return CalculoVelocidad(
    kmh: kmh,
    rumbo: kmh >= 8
        ? rumboGrados(anterior.lng, anterior.lat, actual.lng, actual.lat)
        : null,
  );
}

double rumboGrados(double lng1, double lat1, double lng2, double lat2) {
  final latA = lat1 * math.pi / 180;
  final latB = lat2 * math.pi / 180;
  final dLng = (lng2 - lng1) * math.pi / 180;
  final y = math.sin(dLng) * math.cos(latB);
  final x =
      math.cos(latA) * math.sin(latB) -
      math.sin(latA) * math.cos(latB) * math.cos(dLng);
  final rumbo = math.atan2(y, x) * 180 / math.pi;
  return (rumbo + 360) % 360;
}

bool superaLimite({
  required double kmh,
  required int? limiteKmh,
  required bool enRm,
}) {
  if (!enRm || limiteKmh == null) {
    return false;
  }
  final velocidad = kmh.round();
  if (velocidad < kmhMinimoConduciendo) {
    return false;
  }
  return velocidad > limiteKmh;
}
