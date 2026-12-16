import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sigis/navegacion.dart';
import 'package:sigis/rutas.dart';

void main() {
  test('lee las tres opciones y arma el geojson con el color de riesgo', () {
    final opciones = opcionesDesdeJson({
      'ok': true,
      'opciones': [
        {
          'rol': 'segura',
          'etiqueta': 'Recomendada',
          'subtitulo': 'Menor exposición',
          'detalle': '0 zonas saltadas en el trayecto',
          'duracion_segundos': 1080,
          'distancia_metros': 1400,
          'riesgo': 0.12,
          'zonas_altas': 0,
          'zonas_medias': 0,
          'pasos': [
            {
              'instruccion': 'Gira a la derecha.',
              'calle': 'Av. Álvaro Obregón',
              'distancia_metros': 200,
              'duracion_segundos': 40,
              'lng': -70.6,
              'lat': -33.45,
            },
          ],
          'tramos': [
            {
              'nivel': 'bajo',
              'coordinates': [
                [-70.66, -33.45],
                [-70.65, -33.45],
              ],
            },
          ],
        },
        {
          'rol': 'mixta',
          'etiqueta': 'Mixta',
          'subtitulo': 'Equilibrio',
          'detalle': 'Mezcla tiempo y exposición',
          'duracion_segundos': 900,
          'distancia_metros': 1200,
          'riesgo': 0.4,
          'zonas_altas': 1,
          'zonas_medias': 1,
          'pasos': [],
          'tramos': [
            {
              'nivel': 'medio',
              'coordinates': [
                [-70.66, -33.45],
                [-70.64, -33.44],
              ],
            },
          ],
        },
        {
          'rol': 'rapida',
          'etiqueta': 'Más directa',
          'subtitulo': 'Mayor exposición',
          'detalle': 'Cruza 2 zonas alta y 1 media',
          'duracion_segundos': 780,
          'distancia_metros': 1100,
          'riesgo': 0.7,
          'zonas_altas': 2,
          'zonas_medias': 1,
          'pasos': [],
          'tramos': [
            {
              'nivel': 'alto',
              'coordinates': [
                [-70.66, -33.45],
                [-70.63, -33.44],
              ],
            },
          ],
        },
      ],
    });

    expect(opciones.map((opcion) => opcion.rol), ['segura', 'mixta', 'rapida']);
    expect(opciones.first.pasos.single.calle, 'Av. Álvaro Obregón');

    final geojson = geojsonDeOpciones(opciones, rolSeleccionado: 'segura');
    expect(geojson, contains('"nivel":"bajo"'));
    expect(geojson, contains('"nivel":"alto"'));
    expect(geojson, contains('"seleccionada":1'));
    expect(geojson, contains('"rol":"origen"'));
  });

  test('avisa cuando la API no puede puntuar', () {
    expect(
      () => opcionesDesdeJson({
        'ok': false,
        'detalle': 'No hay predicción del índice dinámico para esta ventana.',
      }),
      throwsA(isA<FalloLugar>()),
    );
  });

  test('la distancia entre dos puntos cercanos queda en metros', () {
    final metros = distanciaMetros(-70.65, -33.45, -70.649, -33.45);
    expect(metros, greaterThan(50));
    expect(metros, lessThan(150));
  });

  test('detecta desvío y prioriza zona de alto riesgo sobre media', () {
    final tramos = [
      const TramoColor(
        nivel: 'bajo',
        coordenadas: [
          [-70.6500, -33.4500],
          [-70.6490, -33.4500],
        ],
      ),
      const TramoColor(
        nivel: 'medio',
        coordenadas: [
          [-70.6488, -33.4502],
          [-70.6480, -33.4502],
        ],
      ),
      const TramoColor(
        nivel: 'alto',
        coordenadas: [
          [-70.6495, -33.4501],
          [-70.6485, -33.4501],
        ],
      ),
    ];

    final sobreRuta = distanciaARutaMetros(-70.6495, -33.4500, tramos);
    expect(sobreRuta, lessThan(40));
    expect(fueraDeRuta(distanciaMetros: sobreRuta), isFalse);
    expect(fueraDeRuta(distanciaMetros: 90), isTrue);

    final zona = zonaRiesgoCercana(-70.6495, -33.45005, tramos);
    expect(zona, isNotNull);
    expect(zona!.nivel, 'alto');
  });

  testWidgets('la hoja muestra las tres formas de llegar', (tester) async {
    final opciones = opcionesDesdeJson({
      'ok': true,
      'opciones': [
        _opcion('segura', 'Recomendada', 'Menor exposición', 1080, 'bajo'),
        _opcion('mixta', 'Mixta', 'Equilibrio', 900, 'medio'),
        _opcion('rapida', 'Más directa', 'Mayor exposición', 780, 'alto'),
      ],
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HojaRuta(
            opciones: opciones,
            seleccion: 0,
            navegando: false,
            cargando: false,
            onElegir: (_) {},
            onIniciar: () {},
            onSalir: () {},
          ),
        ),
      ),
    );

    expect(find.text('Elige cómo llegar'), findsOneWidget);
    expect(find.text('RECOMENDADA'), findsOneWidget);
    expect(find.text('MIXTA'), findsOneWidget);
    expect(find.text('MÁS DIRECTA'), findsOneWidget);
    expect(find.text('Bajo'), findsOneWidget);
    expect(find.text('Alto'), findsOneWidget);
    expect(find.text('Iniciar ruta · 18 min'), findsOneWidget);
  });
}

Map<String, Object> _opcion(
  String rol,
  String etiqueta,
  String subtitulo,
  int segundos,
  String nivel,
) {
  return {
    'rol': rol,
    'etiqueta': etiqueta,
    'subtitulo': subtitulo,
    'detalle': 'detalle',
    'duracion_segundos': segundos,
    'distancia_metros': 1000,
    'riesgo': 0.2,
    'zonas_altas': 0,
    'zonas_medias': 0,
    'pasos': [
      {
        'instruccion': 'Sigue derecho.',
        'calle': 'Calle 1',
        'distancia_metros': 100,
        'duracion_segundos': 20,
      },
    ],
    'tramos': [
      {
        'nivel': nivel,
        'coordinates': [
          [-70.66, -33.45],
          [-70.65, -33.44],
        ],
      },
    ],
  };
}
