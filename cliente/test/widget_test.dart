import 'package:flutter_test/flutter_test.dart';
import 'package:sigis/main.dart';

void main() {
  testWidgets('muestra la pantalla de conexión sin consultar la red', (
    tester,
  ) async {
    await tester.pumpWidget(const SigisApp(autocomprobar: false));

    expect(find.text('SIGIS'), findsOneWidget);
    expect(find.text('Conexión sin probar'), findsOneWidget);
    expect(find.text('Token de Mapbox no válido'), findsOneWidget);
  });
}
