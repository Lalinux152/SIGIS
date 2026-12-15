import 'package:flutter_test/flutter_test.dart';
import 'package:sigis/navegacion.dart';
import 'package:sigis/velocidad.dart';

void main() {
  test('un minuto de viaje devuelve la velocidad y el rumbo', () {
    final inicio = DateTime.utc(2026, 12, 15, 12);
    const lat = -33.45;
    const lng = -70.65;
    final metros = distanciaMetros(lng, lat, lng, lat + 0.009);
    final calculo = calcularVelocidadMinuto(
      MuestraGps(
        momento: inicio,
        lng: lng,
        lat: lat,
        precisionMetros: 8,
      ),
      MuestraGps(
        momento: inicio.add(const Duration(seconds: 60)),
        lng: lng,
        lat: lat + 0.009,
        precisionMetros: 8,
      ),
    );

    expect(calculo, isNotNull);
    expect(calculo!.kmh, closeTo(metros / 60 * 3.6, 0.01));
    expect(calculo.rumbo, closeTo(0, 1));
  });

  test('antes del minuto no calcula y una lectura vieja se descarta', () {
    final inicio = DateTime.utc(2026, 12, 15, 12);
    final base = MuestraGps(
      momento: inicio,
      lng: -70.65,
      lat: -33.45,
      precisionMetros: 8,
    );
    expect(
      calcularVelocidadMinuto(
        base,
        MuestraGps(
          momento: inicio.add(const Duration(seconds: 20)),
          lng: -70.65,
          lat: -33.449,
          precisionMetros: 8,
        ),
      ),
      isNull,
    );

    final vieja = calcularVelocidadMinuto(
      base,
      MuestraGps(
        momento: inicio.add(const Duration(seconds: 120)),
        lng: -70.64,
        lat: -33.44,
        precisionMetros: 8,
      ),
    );
    expect(vieja!.valida, isFalse);
    expect(vieja.omision, isNotNull);
  });

  test('la alerta solo salta conduciendo, dentro de la RM y sobre el límite', () {
    expect(superaLimite(kmh: 62.4, limiteKmh: 50, enRm: true), isTrue);
    expect(superaLimite(kmh: 50.4, limiteKmh: 50, enRm: true), isFalse);
    expect(superaLimite(kmh: 80, limiteKmh: 50, enRm: false), isFalse);
    expect(superaLimite(kmh: 12, limiteKmh: 10, enRm: true), isFalse);
    expect(superaLimite(kmh: 18, limiteKmh: 10, enRm: true), isTrue);
  });
}
