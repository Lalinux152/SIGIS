import 'package:flutter_test/flutter_test.dart';
import 'package:sigis/main.dart';

void main() {
  test('un corrimiento mínimo no vuelve a pedir las cuadras', () {
    expect(
      mismaVistaMapa(
        oeste: -70.65,
        sur: -33.45,
        este: -70.64,
        norte: -33.44,
        zoom: 15.5,
        oestePrevio: -70.65005,
        surPrevio: -33.45002,
        estePrevio: -70.64004,
        nortePrevio: -33.44001,
        zoomPrevio: 15.52,
      ),
      isTrue,
    );
  });

  test('mover el mapa una cuadra pide las cuadras de la nueva vista', () {
    expect(
      mismaVistaMapa(
        oeste: -70.652,
        sur: -33.452,
        este: -70.642,
        norte: -33.442,
        zoom: 15.5,
        oestePrevio: -70.65,
        surPrevio: -33.45,
        estePrevio: -70.64,
        nortePrevio: -33.44,
        zoomPrevio: 15.5,
      ),
      isFalse,
    );
  });

  test('sin vista previa hay que pintar', () {
    expect(
      mismaVistaMapa(
        oeste: -70.65,
        sur: -33.45,
        este: -70.64,
        norte: -33.44,
        zoom: 15.5,
      ),
      isFalse,
    );
  });
}
