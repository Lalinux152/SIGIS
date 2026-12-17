import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sigis/main.dart';
import 'package:sigis/navegacion.dart';

void main() {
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
