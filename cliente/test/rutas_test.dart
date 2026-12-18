import 'package:flutter_test/flutter_test.dart';
import 'package:sigis/rutas.dart';

void main() {
  test('la búsqueda codifica el texto una sola vez', () {
    final uri = uriBusqueda(consulta: '18 de julio', token: 'pk.test');

    expect(uri.toString(), contains('18%20de%20julio.json'));
    expect(uri.toString(), isNot(contains('%2520')));
    expect(uri.queryParameters['access_token'], 'pk.test');
    expect(uri.queryParameters['language'], 'es');
    expect(uri.queryParameters['country'], 'cl');
    expect(uri.queryParameters['proximity'], isNull);
  });

  test('la búsqueda acerca los resultados a la ubicación conocida', () {
    final uri = uriBusqueda(
      consulta: 'hospital',
      token: 'pk.test',
      cercaLng: -70.6,
      cercaLat: -33.45,
    );

    expect(uri.queryParameters['proximity'], '-70.600000,-33.450000');
  });

  test('la ruta arma el perfil y los dos puntos', () {
    const origen = Lugar(nombre: 'Aquí', detalle: '', lng: -70.6, lat: -33.45);
    const destino = Lugar(nombre: 'Allá', detalle: '', lng: -70.55, lat: -33.4);
    final uri = uriRuta(
      token: 'pk.test',
      origen: origen,
      destino: destino,
      perfil: 'driving-traffic',
    );

    expect(
      uri.path,
      '/directions/v5/mapbox/driving-traffic/-70.600000,-33.450000;-70.550000,-33.400000',
    );
    expect(uri.queryParameters['geometries'], 'geojson');
    expect(uri.queryParameters['steps'], 'true');
    expect(uri.queryParameters['language'], 'es');
  });

  test('lee las direcciones de Mapbox', () {
    final lugares = lugaresDesdeJson({
      'features': [
        {
          'text': 'Avenida 18 de Julio',
          'place_name': 'Avenida 18 de Julio, Montevideo, Uruguay',
          'center': [-56.1913, -34.9055],
        },
        {'text': 'sin centro'},
      ],
    });

    expect(lugares, hasLength(1));
    expect(lugares.single.nombre, 'Avenida 18 de Julio');
    expect(lugares.single.detalle, 'Avenida 18 de Julio, Montevideo, Uruguay');
    expect(lugares.single.lng, -56.1913);
    expect(lugares.single.lat, -34.9055);
  });

  test('solo Chile deja Santiago y descarta Montevideo', () {
    final lugares = lugaresDesdeJson({
      'features': [
        {
          'text': 'Plaza de Armas',
          'place_name': 'Plaza de Armas, Santiago, Chile',
          'center': [-70.65, -33.44],
          'context': [
            {'id': 'country.1', 'short_code': 'cl', 'text': 'Chile'},
          ],
        },
        {
          'text': '18 de Julio',
          'place_name': 'Avenida 18 de Julio, Montevideo, Uruguay',
          'center': [-56.19, -34.9],
          'context': [
            {'id': 'country.2', 'short_code': 'uy', 'text': 'Uruguay'},
          ],
        },
      ],
    }, soloChile: true);

    expect(lugares, hasLength(1));
    expect(lugares.single.nombre, 'Plaza de Armas');
    expect(coordenadaEnChile(-70.65, -33.45), isTrue);
    expect(coordenadaEnChile(-109.35, -27.12), isTrue);
    expect(coordenadaEnChile(-56.19, -34.9), isFalse);
  });

  test('lee distancia, duración e indicaciones', () {
    final ruta = rutaDesdeJson({
      'code': 'Ok',
      'routes': [
        {
          'distance': 1540,
          'duration': 420,
          'geometry': {
            'type': 'LineString',
            'coordinates': [
              [-70.6, -33.45],
              [-70.58, -33.44],
            ],
          },
          'legs': [
            {
              'steps': [
                {
                  'distance': 200,
                  'duration': 40,
                  'maneuver': {'instruction': 'Gira a la derecha.'},
                },
                {
                  'distance': 10,
                  'duration': 2,
                  'maneuver': {'instruction': ''},
                },
              ],
            },
          ],
        },
      ],
    });

    expect(ruta.distanciaMetros, 1540);
    expect(ruta.duracionSegundos, 420);
    expect(ruta.coordenadas, [
      [-70.6, -33.45],
      [-70.58, -33.44],
    ]);
    expect(ruta.pasos, hasLength(1));
    expect(ruta.pasos.single.instruccion, 'Gira a la derecha.');
    expect(textoDistancia(1540), '1,5 km');
    expect(textoDuracion(420), '7 min');
    expect(textoDistancia(350), '350 m');
    expect(textoDuracion(5400), '1 h 30 min');
  });

  test('avisa cuando no hay camino', () {
    expect(
      () => rutaDesdeJson({'code': 'NoRoute', 'routes': []}),
      throwsA(
        isA<FalloLugar>().having(
          (error) => error.mensaje,
          'mensaje',
          contains('No hay un camino'),
        ),
      ),
    );
  });

  test('el geojson de la ruta tiene el trazo y los dos extremos', () {
    const origen = Lugar(nombre: 'Aquí', detalle: '', lng: 1, lat: 2);
    const destino = Lugar(nombre: 'Allá', detalle: '', lng: 3, lat: 4);
    const ruta = Ruta(
      distanciaMetros: 10,
      duracionSegundos: 20,
      coordenadas: [
        [1, 2],
        [3, 4],
      ],
      pasos: [],
    );

    final geojson = geojsonDeRuta(ruta: ruta, origen: origen, destino: destino);

    expect(geojson, contains('LineString'));
    expect(geojson, contains('"rol":"origen"'));
    expect(geojson, contains('"rol":"destino"'));
  });

  test('lee un recorrido RED con el bus y el metro', () {
    final ruta = rutaDesdeRed({
      'ok': true,
      'distancia_metros': 3200,
      'duracion_segundos': 900,
      'nota': 'Recorrido con los servicios programados de RED.',
      'coordenadas': [
        [-70.66, -33.45],
        [-70.62, -33.43],
      ],
      'pasos': [
        {
          'instruccion': 'Toma el bus 210 hacia Maipú y baja en Centro.',
          'distancia_metros': 800,
          'duracion_segundos': 400,
        },
      ],
    });

    expect(ruta.modo, 'red');
    expect(ruta.pasos.single.instruccion, contains('210'));
    expect(ruta.nota, contains('RED'));
  });
}
