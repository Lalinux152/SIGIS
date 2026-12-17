import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sigis/navegacion.dart';
import 'package:sigis/rutas.dart';
import 'package:sigis/voz_navegacion.dart';

void main() {
  _pruebasDelPiloto();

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

    final lejos = zonaRiesgoCercana(-70.60, -33.40, tramos);
    expect(lejos, isNull);

    final soloMedio = [
      tramos[0],
      tramos[1],
    ];
    final media = zonaRiesgoCercana(-70.6484, -33.4502, soloMedio);
    expect(media, isNotNull);
    expect(media!.nivel, 'medio');
  });

  test('la frase de voz nombra la calle una sola vez', () {
    const paso = PasoNav(
      instruccion: 'Gira a la derecha.',
      calle: 'Av. Álvaro Obregón',
      distanciaMetros: 200,
      duracionSegundos: 40,
    );
    expect(
      frasePaso(paso),
      'Gira a la derecha por Av. Álvaro Obregón.',
    );
    expect(
      frasePaso(
        const PasoNav(
          instruccion: 'Continúa por Av. Álvaro Obregón.',
          calle: 'Av. Álvaro Obregón',
          distanciaMetros: 80,
          duracionSegundos: 15,
        ),
      ),
      'Continúa por Av. Álvaro Obregón.',
    );
    expect(
      frasePaso(
        const PasoNav(
          instruccion: 'Has llegado.',
          calle: '  ',
          distanciaMetros: 0,
          duracionSegundos: 0,
        ),
      ),
      'Has llegado.',
    );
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
    expect(find.text(avisoRiesgoRuta), findsOneWidget);
  });

  testWidgets('el banner avisa la zona de alto riesgo al recalcular', (
    tester,
  ) async {
    const paso = PasoNav(
      instruccion: 'Sigue derecho.',
      calle: 'Calle 1',
      distanciaMetros: 80,
      duracionSegundos: 20,
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: BannerManiobra(
            paso: paso,
            distancia: '80 m',
            alertaRiesgo: AlertaZonaRiesgo(
              nivel: 'alto',
              indiceTramo: 2,
              distanciaMetros: 12,
            ),
            recalculando: true,
          ),
        ),
      ),
    );

    expect(find.text('80 m'), findsOneWidget);
    expect(find.text('Calculando una ruta nueva…'), findsOneWidget);
    expect(find.text('Tramo de alto riesgo histórico'), findsOneWidget);
    expect(find.text(explicacionAlertaRiesgo), findsOneWidget);
    expect(find.text('Calle 1'), findsNothing);
  });

  testWidgets('en ruta la hoja ofrece silenciar la voz', (tester) async {
    final opciones = opcionesDesdeJson({
      'ok': true,
      'opciones': [
        _opcion('segura', 'Recomendada', 'Menor exposición', 1080, 'bajo'),
      ],
    });
    var silenciada = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HojaRuta(
            opciones: opciones,
            seleccion: 0,
            navegando: true,
            cargando: false,
            onElegir: (_) {},
            onIniciar: () {},
            onSalir: () {},
            vozActiva: true,
            onAlternarVoz: () => silenciada = true,
            recalculando: true,
          ),
        ),
      ),
    );

    expect(
      find.text('Te saliste de la ruta. Calculando una nueva…'),
      findsOneWidget,
    );
    expect(find.byTooltip('Silenciar voz'), findsOneWidget);
    await tester.tap(find.byTooltip('Silenciar voz'));
    expect(silenciada, isTrue);
  });
}

void _pruebasDelPiloto() {
  test('las alertas de zona usan tuteo y no dicen «máxima precaución»', () {
    for (final nivel in ['alto', 'medio']) {
      final texto = '${tituloAlertaRiesgo(nivel)} ${mensajeAlertaRiesgo(nivel)}';
      expect(texto, isNot(contains('Entrá')));
      expect(texto, isNot(contains('Circulá')));
      expect(texto, isNot(contains('acercás')));
      expect(texto, isNot(contains('máxima precaución')));
      expect(mensajeAlertaRiesgo(nivel), startsWith('Te acercas'));
    }
    expect(mensajeAlertaRiesgo('alto'), contains('alto riesgo histórico'));
    expect(mensajeAlertaRiesgo('medio'), contains('riesgo medio histórico'));
  });

  test('la alerta de velocidad dice «Vas sobre el límite»', () {
    expect(tituloAlertaVelocidad, 'Vas sobre el límite');
    expect(
      mensajeAlertaVelocidad(62, 'Av. Grecia', 50),
      'Vas a 62 km/h y el límite en Av. Grecia es 50 km/h.',
    );
  });

  test('las franjas se muestran con horas, no con el código', () {
    expect(textoFranja('06_11'), 'Mañana · 06:00 a 11:59');
    expect(textoFranja('22_05'), 'Madrugada · 22:00 a 05:59');
    expect(franjasHorarias.keys, ['06_11', '12_17', '18_21', '22_05']);
    for (final texto in franjasHorarias.values) {
      expect(texto, isNot(contains('_')));
    }
    expect(textoFranja('otra'), 'otra');
  });

  test('un aviso de voz espera a que termine la maniobra', () {
    final ahora = DateTime(2026, 12, 17, 10);
    expect(esperaParaAviso(null, ahora), Duration.zero);
    expect(
      esperaParaAviso(ahora.subtract(const Duration(seconds: 1)), ahora),
      Duration.zero,
    );
    expect(
      esperaParaAviso(ahora.add(const Duration(seconds: 3)), ahora),
      const Duration(seconds: 3),
    );
    expect(
      duracionEstimada('Gira a la derecha en doscientos metros.') >
          const Duration(seconds: 2),
      isTrue,
    );
  });

  test('la duración se lee en palabras completas', () {
    expect(duracionHablada(60), '1 minuto');
    expect(duracionHablada(24 * 60), '24 minutos');
    expect(duracionHablada(60 * 60), '1 hora');
    expect(duracionHablada(125 * 60), '2 horas y 5 minutos');
  });

  testWidgets('en bus la hoja avisa que no se calcula el riesgo', (
    tester,
  ) async {
    final opciones = opcionesDesdeJson({
      'ok': true,
      'opciones': [_opcion('red', 'Bus', 'Recorrido RED', 1500, 'bajo')],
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
    expect(find.text(avisoSinRiesgoBus), findsOneWidget);
    expect(find.text(avisoRiesgoRuta), findsNothing);
  });

  testWidgets('el aviso de velocidad se ve dentro de la app', (tester) async {
    var cerrado = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AvisoVelocidad(
            mensaje: mensajeAlertaVelocidad(62, 'esta calle', 50),
            onCerrar: () => cerrado = true,
          ),
        ),
      ),
    );
    expect(find.text('Vas sobre el límite'), findsOneWidget);
    await tester.tap(find.byTooltip('Cerrar aviso'));
    expect(cerrado, isTrue);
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
