import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:sigis/main.dart';
import 'package:sigis/navegacion.dart';
import 'package:sigis/rutas.dart';

void main() {
  group('si el GPS no responde a tiempo', () {
    geo.Position posicion(double lng, double lat) => geo.Position(
      longitude: lng,
      latitude: lat,
      timestamp: DateTime(2026, 12, 17),
      accuracy: 10,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );
    const origenGps = Lugar(
      nombre: 'Tu ubicación',
      detalle: 'Posición actual',
      lng: -70.66,
      lat: -33.44,
      esAqui: true,
    );

    test('la espera tiene un límite corto', () {
      expect(esperaMaximaUbicacion, lessThanOrEqualTo(const Duration(seconds: 15)));
    });

    test('prefiere la posición de la navegación', () {
      final lugar = ultimaUbicacionConocida(
        viva: posicion(-70.60, -33.42),
        origenGps: origenGps,
      )!;
      expect(lugar.lng, -70.60);
      expect(lugar.esAqui, isTrue);
    });

    test('si no, usa el último origen tomado del GPS', () {
      expect(ultimaUbicacionConocida(origenGps: origenGps), same(origenGps));
    });

    test('un origen escrito a mano no cuenta como ubicación', () {
      const escrito = Lugar(
        nombre: 'Plaza de Armas',
        detalle: 'Santiago',
        lng: -70.65,
        lat: -33.437,
      );
      expect(ultimaUbicacionConocida(origenGps: escrito), isNull);
      expect(ultimaUbicacionConocida(), isNull);
    });
  });

  testWidgets('muestra la pantalla de conexión sin consultar la red', (
    tester,
  ) async {
    await tester.pumpWidget(const SigisApp(autocomprobar: false));

    expect(find.text('Conexión sin probar'), findsOneWidget);
    expect(find.text('Token de Mapbox no válido'), findsOneWidget);
  });

  testWidgets('el modo de viaje se elige en la pastilla y el bus pide RED', (
    tester,
  ) async {
    String? elegido;
    final controlador = TextEditingController();
    final origen = TextEditingController();
    addTearDown(controlador.dispose);
    addTearDown(origen.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BarraBusqueda(
            controlador: controlador,
            controladorOrigen: origen,
            perfil: 'auto',
            sugerencias: const [],
            onCambio: (_) {},
            onPerfil: (perfil) => elegido = perfil,
            onLimpiar: () {},
            onElegir: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Tu ubicación'), findsOneWidget);
    expect(find.text('¿A dónde vas?'), findsOneWidget);
    expect(find.text('En auto'), findsOneWidget);
    expect(find.byIcon(Icons.directions_car), findsOneWidget);

    await tester.tap(find.text('En auto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bus (Red)'));
    await tester.pumpAndSettle();
    expect(elegido, 'red');
  });
}
