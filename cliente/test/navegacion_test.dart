import 'dart:math' as math;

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

  test('detecta cuando el usuario se sale de la ruta', () {
    final tramos = [
      const TramoColor(
        nivel: 'bajo',
        coordenadas: [
          [-70.6500, -33.4500],
          [-70.6490, -33.4500],
        ],
      ),
    ];
    final sobreRuta = distanciaARutaMetros(-70.6495, -33.4500, tramos);
    expect(sobreRuta, lessThan(40));
    expect(fueraDeRuta(distanciaMetros: sobreRuta), isFalse);
    expect(fueraDeRuta(distanciaMetros: 90), isTrue);
  });

  group('alerta de zona según el tipo de vía', () {
    // Ruta recta hacia el este sobre la latitud -33.45. x(m) da la longitud a
    // m metros del inicio.
    const lat = -33.45;
    double x(double metros) =>
        -70.70 + metros / (111320 * math.cos(lat * math.pi / 180));
    TramoColor tramo(
      String nivel,
      double desde,
      double hasta, [
      String zona = 'urbana',
      String? tipo,
    ]) => TramoColor(
      nivel: nivel,
      zona: zona,
      tipo: tipo,
      coordenadas: [
        [x(desde), lat],
        [x(hasta), lat],
      ],
    );
    final ruta = [
      tramo('bajo', 0, 600),
      tramo('alto', 600, 700, 'urbana', 'ATROPELLO'),
      tramo('bajo', 700, 760),
      tramo('alto', 760, 900, 'urbana', 'COLISION'),
      tramo('bajo', 900, 1000),
      tramo('medio', 1000, 1200),
      tramo('bajo', 1200, 2500),
      tramo('alto', 2500, 2700, 'rural'),
      tramo('bajo', 2700, 3000),
    ];

    test('en ciudad avisa a 400 m, no antes', () {
      expect(zonaRiesgoAdelante(x(0), lat, ruta), isNull);
      final zona = zonaRiesgoAdelante(x(250), lat, ruta);
      expect(zona, isNotNull);
      expect(zona!.nivel, 'alto');
      expect(zona.indiceTramo, 1);
      expect(zona.distanciaMetros, closeTo(350, 5));
    });

    test('tramos de riesgo seguidos son una sola zona', () {
      final dentro = zonaRiesgoAdelante(x(650), lat, ruta)!;
      expect(dentro.distanciaMetros, 0);
      expect(dentro.indiceTramo, 1);
      final enLaParteMedia = zonaRiesgoAdelante(x(800), lat, ruta)!;
      expect(enLaParteMedia.indiceTramo, 1);
      expect(enLaParteMedia.nivel, 'alto');
      // El tipo es el del primer tramo de la zona.
      expect(enLaParteMedia.tipo, 'ATROPELLO');
    });

    test('el riesgo medio no genera aviso', () {
      // A 950 m: la zona alta ya pasó y el tramo medio (1000-1200) está a
      // 50 m, pero no avisa. La zona rural alta (2500) está a 1550 m: tampoco.
      expect(zonaRiesgoAdelante(x(950), lat, ruta), isNull);
    });

    test('en zona rural avisa a 1,5 km y no repite lo que quedó atrás', () {
      final zona = zonaRiesgoAdelante(x(1100), lat, ruta);
      expect(zona, isNotNull);
      expect(zona!.indiceTramo, 7);
      expect(zona.nivel, 'alto');
      expect(zona.distanciaMetros, closeTo(1400, 5));
    });

    test('la misma zona en ciudad todavía no se avisa a 1,4 km', () {
      final urbana = [
        for (final t in ruta)
          TramoColor(nivel: t.nivel, coordenadas: t.coordenadas),
      ];
      expect(zonaRiesgoAdelante(x(1100), lat, urbana), isNull);
    });

    test('fuera de la ruta no avisa', () {
      expect(zonaRiesgoAdelante(x(650), lat + 0.01, ruta), isNull);
    });

    test('radios del anteproyecto', () {
      expect(radioAvisoMetros('urbana'), inInclusiveRange(300, 500));
      expect(radioAvisoMetros('rural'), inInclusiveRange(1000, 2000));
      expect(radioAvisoMetros('autopista'), inInclusiveRange(1000, 2000));
    });

    test('el panel se actualiza al pasar por tramos medios y altos', () {
      // En un tramo bajo no hay nada que mostrar.
      expect(tramoRiesgoActual(x(300), lat, ruta), isNull);
      // El medio no avisa, pero sí aparece en el panel al pasar.
      final medio = tramoRiesgoActual(x(1100), lat, ruta)!;
      expect(medio.nivel, 'medio');
      expect(medio.indiceTramo, 5);
      final alto = tramoRiesgoActual(x(650), lat, ruta)!;
      expect(alto.nivel, 'alto');
      expect(alto.tipo, 'ATROPELLO');
      // Fuera de la ruta no se actualiza.
      expect(tramoRiesgoActual(x(650), lat + 0.01, ruta), isNull);
    });

    test('las líneas del panel del tramo', () {
      const tramo = TramoRecorrido(
        indiceTramo: 1,
        nivel: 'alto',
        tipo: 'ATROPELLO',
        siniestros: 12,
      );
      expect(lineasPanelTramo(tramo, dentro: true), [
        'Estás pasando por un tramo de riesgo alto',
        '12 siniestros en este tramo (2022–2025)',
        'Tipo más frecuente: atropello',
      ]);
      expect(
        lineasPanelTramo(tramo, dentro: false).first,
        'Último tramo con riesgo: alto',
      );
      expect(
        lineasPanelTramo(
          const TramoRecorrido(indiceTramo: 5, nivel: 'medio'),
          dentro: true,
        ),
        ['Estás pasando por un tramo de riesgo medio'],
      );
      // Riesgo alto sin siniestros: viene del entorno de la vía.
      expect(
        lineasPanelTramo(
          const TramoRecorrido(indiceTramo: 3, nivel: 'alto', siniestros: 0),
          dentro: true,
        ),
        [
          'Estás pasando por un tramo de riesgo alto',
          'Sin siniestros registrados en este tramo (2022–2025)',
          textoRiesgoPorEntorno,
        ],
      );
    });

    test('el banner dice cuánto falta', () {
      expect(distanciaZonaRiesgo(10), 'Estás pasando por el tramo');
      expect(distanciaZonaRiesgo(372), 'A 350 m');
      expect(distanciaZonaRiesgo(1420), 'A 1,4 km');
    });
  });

  test('el panel del tramo dice el tipo de siniestro más frecuente', () {
    expect(
      lineaTipoPredominante({
        'tipo_predominante': 'ATROPELLO',
        'tipo_predominante_n': 8,
        'siniestros_total_tramo': 12,
      }),
      'Más frecuente: Atropello (8 de 12 siniestros)',
    );
    expect(
      lineaTipoPredominante({'tipo_predominante': null}),
      'Sin siniestros registrados en este tramo (2022-2025)',
    );
    expect(textoTipoSiniestro('OTRO TIPO'), 'Otro tipo');
    expect(textoTipoSiniestro('CAIDA'), 'Caída');
    // Cada filtro de la app es un tipo que la API acepta.
    expect(
      tiposSiniestro.keys,
      containsAll([
        'colision',
        'choque',
        'atropello',
        'volcadura',
        'caida',
        'otro',
      ]),
    );
  });

  test('lee la zona de cada tramo de la ruta', () {
    final opciones = opcionesDesdeJson({
      'ok': true,
      'opciones': [
        {
          'rol': 'segura',
          'etiqueta': 'Recomendada',
          'subtitulo': '',
          'detalle': '',
          'duracion_segundos': 600,
          'distancia_metros': 3000,
          'riesgo': 0.2,
          'zonas_altas': 0,
          'zonas_medias': 1,
          'pasos': [],
          'tramos': [
            {
              'nivel': 'medio',
              'zona': 'autopista',
              'tipo': 'VOLCADURA',
              'siniestros': 9,
              'coordinates': [
                [-70.65, -33.45],
                [-70.64, -33.45],
              ],
            },
            {
              'nivel': 'bajo',
              'coordinates': [
                [-70.64, -33.45],
                [-70.63, -33.45],
              ],
            },
          ],
        },
      ],
    });
    expect(opciones.single.tramos.first.zona, 'autopista');
    expect(opciones.single.tramos.first.tipo, 'VOLCADURA');
    expect(opciones.single.tramos.first.siniestros, 9);
    expect(opciones.single.tramos.last.siniestros, isNull);
    expect(opciones.single.tramos.last.tipo, isNull);
    expect(opciones.single.tramos.last.zona, 'urbana');
  });

  test('en la web la voz va a la misma velocidad que en Android', () {
    // Android multiplica por 2 dentro del plugin; la web no.
    expect(velocidadParaPlataforma(web: true), closeTo(0.88, 0.001));
    expect(velocidadParaPlataforma(web: false), velocidadLectura);
  });

  test('en la web prefiere una voz instalada en el equipo', () {
    final voces = [
      {'name': 'Google español de Estados Unidos', 'locale': 'es-US'},
      {'name': 'Microsoft Helena - Spanish (Spain)', 'locale': 'es-ES'},
      {'name': 'Microsoft Sabina - Spanish (Mexico)', 'locale': 'es-MX'},
      {'name': 'Microsoft David - English (United States)', 'locale': 'en-US'},
    ];
    // es-MX va antes que es-ES en idiomasPreferidos.
    expect(elegirVozWeb(voces)!['name'], startsWith('Microsoft Sabina'));
    // Sin voces instaladas en español, usa la de Google.
    expect(
      elegirVozWeb([voces[0], voces[3]])!['name'],
      'Google español de Estados Unidos',
    );
    expect(elegirVozWeb([voces[3]]), isNull);
  });

  test('la frase de voz nombra la calle una sola vez', () {
    const paso = PasoNav(
      instruccion: 'Gira a la derecha.',
      calle: 'Av. Álvaro Obregón',
      distanciaMetros: 200,
      duracionSegundos: 40,
    );
    expect(frasePaso(paso), 'Gira a la derecha por Av. Álvaro Obregón.');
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

  testWidgets('el aviso de riesgo cambia con la ruta elegida', (tester) async {
    final opciones = opcionesDesdeJson({
      'ok': true,
      'opciones': [
        _opcion('segura', 'Recomendada', 'Menor exposición', 1080, 'bajo'),
        _opcion('mixta', 'Mixta', 'Equilibrio', 900, 'medio'),
        _opcion('rapida', 'Más directa', 'Mayor exposición', 780, 'alto'),
      ],
    });
    Future<void> mostrar(int seleccion) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HojaRuta(
            opciones: opciones,
            seleccion: seleccion,
            navegando: false,
            cargando: false,
            onElegir: (_) {},
            onIniciar: () {},
            onSalir: () {},
          ),
        ),
      ),
    );

    await mostrar(1);
    expect(find.text(avisoRiesgoRutaMixta), findsOneWidget);
    expect(find.text(avisoRiesgoRuta), findsNothing);

    await mostrar(2);
    expect(find.text(avisoRiesgoRutaDirecta), findsOneWidget);
    expect(find.text(avisoRiesgoRuta), findsNothing);
  });

  test('la ruta única óptima tiene su propio aviso', () {
    expect(avisoRiesgoDeRuta('optima'), avisoRiesgoRutaOptima);
    expect(avisoRiesgoDeRuta('red'), avisoSinRiesgoBus);
    expect(avisoRiesgoDeRuta('segura'), avisoRiesgoRuta);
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
              tipo: 'ATROPELLO',
            ),
            recalculando: true,
          ),
        ),
      ),
    );

    expect(find.text('80 m'), findsOneWidget);
    expect(find.text('Calculando una ruta nueva…'), findsOneWidget);
    expect(find.text('Tramo de alto riesgo histórico'), findsOneWidget);
    expect(find.text('Estás pasando por el tramo'), findsOneWidget);
    expect(find.text('Más frecuente: atropello'), findsOneWidget);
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
      final texto =
          '${tituloAlertaRiesgo(nivel)} ${mensajeAlertaRiesgo(nivel)}';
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
    expect(find.text('Recorrido en bus'), findsOneWidget);
  });

  testWidgets('en bus la hoja lista la micro, el paradero y el metro', (
    tester,
  ) async {
    final opciones = opcionesDesdeJson({
      'ok': true,
      'perfil': 'red',
      'opciones': [
        {
          'rol': 'red',
          'etiqueta': '210 · L1',
          'subtitulo': 'Con transbordo',
          'detalle': 'Recorrido con los servicios programados de RED.',
          'duracion_segundos': 900,
          'distancia_metros': 3200,
          'riesgo': 0,
          'zonas_altas': 0,
          'zonas_medias': 0,
          'pasos': [
            {
              'instruccion': 'Camina 80 m hasta paradero Las Rejas.',
              'distancia_metros': 80,
              'duracion_segundos': 60,
            },
            {
              'instruccion':
                  'Toma el bus 210 hacia Maipú y baja en Escuela Militar.',
              'distancia_metros': 2400,
              'duracion_segundos': 500,
            },
            {
              'instruccion': 'Camina al transbordo en Escuela Militar.',
              'distancia_metros': 40,
              'duracion_segundos': 90,
            },
            {
              'instruccion':
                  'Toma el metro L1 hacia Los Dominicos y baja en Tobalaba.',
              'distancia_metros': 700,
              'duracion_segundos': 250,
            },
          ],
          'tramos': [
            {
              'nivel': 'red',
              'coordinates': [
                [-70.66, -33.45],
                [-70.62, -33.43],
              ],
            },
          ],
        },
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

    expect(find.text('210 · L1'), findsOneWidget);
    expect(find.text('Con transbordo'), findsOneWidget);
    expect(find.text('Camina 80 m hasta paradero Las Rejas.'), findsOneWidget);
    expect(
      find.text('Toma el bus 210 hacia Maipú y baja en Escuela Militar.'),
      findsOneWidget,
    );
    expect(
      find.text('Toma el metro L1 hacia Los Dominicos y baja en Tobalaba.'),
      findsOneWidget,
    );
    expect(find.text('Bajo'), findsNothing);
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
