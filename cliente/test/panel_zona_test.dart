import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sigis/main.dart';
import 'package:sigis/navegacion.dart';

void main() {
  group('frecuencia del panel de zona', () {
    test('con una cuadra dice que son los siniestros de esa cuadra', () {
      expect(
        textoFrecuenciaZona(
          frecuencia: 472,
          alcance: 'cuadra',
          anioDesde: 2020,
          anioHasta: 2025,
        ),
        'Frecuencia: 472 siniestros en esta cuadra (2020–2025)',
      );
    });

    test('sin cuadra dice el radio que se contó', () {
      expect(
        textoFrecuenciaZona(frecuencia: 1, alcance: 'radio', radioMetros: 350),
        'Frecuencia: 1 siniestro a menos de 350 m',
      );
      expect(
        textoFrecuenciaZona(
          frecuencia: 1234,
          alcance: 'radio',
          radioMetros: 700,
        ),
        'Frecuencia: 1.234 siniestros a menos de 700 m',
      );
    });

    test('las franjas horarias quedan en palabras', () {
      expect(textoHorarioZona('12_17 (tarde)'), 'tarde (12 a 18 h)');
      expect(textoHorarioZona('22_05 (madrugada)'), 'madrugada (22 a 6 h)');
      expect(textoHorarioZona('otra'), 'otra');
    });

    test('el resumen del servidor arma las líneas cortas', () {
      final resumen = ResumenZona.fromJson({
        'ok': true,
        'alcance': 'cuadra',
        'filtros': {'radio_m': 350, 'cuadra_id': 4471},
        'anio_desde': 2020,
        'anio_hasta': 2025,
        'frecuencia': 5,
        'tipo_predominante': 'ATROPELLO',
        'causa_principal': 'IMPRUDENCIA DEL PEATON',
        'horarios_mayor_riesgo': [
          {'franja': '18_21 (noche)', 'n': 3},
          {'franja': '12_17 (tarde)', 'n': 2},
        ],
      });
      expect(resumen.lineasCortas, [
        'Frecuencia: 5 siniestros en esta cuadra (2020–2025)',
        'Tipo más frecuente: ATROPELLO',
        'Causa principal: IMPRUDENCIA DEL PEATON',
        'Horario con más siniestros: noche (18 a 22 h)',
      ]);
    });

    test('una cuadra sin siniestros muestra solo la frecuencia', () {
      final resumen = ResumenZona.fromJson({
        'ok': true,
        'alcance': 'cuadra',
        'frecuencia': 0,
        'tipo_predominante': 'Sin datos',
        'causa_principal': 'Sin datos',
        'horarios_mayor_riesgo': [],
      });
      expect(resumen.lineasCortas, ['Frecuencia: 0 siniestros en esta cuadra']);
    });
  });

  test('la hoja dice para qué horario se calculó el riesgo', () {
    expect(
      textoVentanaRiesgo({'tipo_dia': 'laboral', 'franja_horaria': '22_05'}),
      'Riesgo calculado para la hora de salida: día laboral, '
      'madrugada (22:00 a 05:59).',
    );
    expect(
      textoVentanaRiesgo({'tipo_dia': 'fin_semana', 'franja_horaria': '12_17'}),
      'Riesgo calculado para la hora de salida: fin de semana, '
      'tarde (12:00 a 17:59).',
    );
    expect(textoVentanaRiesgo(null), isNull);
    expect(textoVentanaRiesgo({'tipo_dia': 'laboral'}), isNull);
  });

  group('panel de zona en la hoja de ruta', () {
    final opciones = opcionesDesdeJson({
      'ok': true,
      'opciones': [
        {
          'rol': 'segura',
          'etiqueta': 'Recomendada',
          'subtitulo': 'Menor exposición',
          'detalle': 'detalle',
          'duracion_segundos': 1080,
          'distancia_metros': 7200,
          'riesgo': 0.2,
          'zonas_altas': 0,
          'zonas_medias': 0,
          'pasos': [
            {
              'instruccion': 'Sigue derecho.',
              'calle': 'Calle 1',
              'distancia_metros': 7200,
              'duracion_segundos': 1080,
              'lng': -70.6,
              'lat': -33.4,
            },
          ],
          'tramos': [
            {
              'nivel': 'bajo',
              'coordinates': [
                [-70.6, -33.4],
                [-70.59, -33.39],
              ],
            },
          ],
        },
      ],
    });

    Future<void> mostrar(
      WidgetTester tester, {
      required bool abierto,
      bool navegando = false,
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: HojaRuta(
              opciones: opciones,
              seleccion: 0,
              navegando: navegando,
              cargando: false,
              llegada: '14:32',
              ventana:
                  'Riesgo calculado para la hora de salida: día laboral, '
                  'tarde (12:00 a 17:59).',
              abierto: abierto,
              onElegir: (_) {},
              onIniciar: () {},
              onSalir: () {},
              panelZona: const PanelZona(
                lineas: ['Frecuencia: 5 siniestros en esta cuadra'],
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('con la hoja abierta el panel va abajo con la ruta', (
      tester,
    ) async {
      await mostrar(tester, abierto: true);
      expect(find.text('Panel de zona'), findsOneWidget);
      expect(
        find.textContaining('Riesgo calculado para la hora de salida'),
        findsOneWidget,
      );
      expect(
        find.text('Frecuencia: 5 siniestros en esta cuadra'),
        findsOneWidget,
      );

      await mostrar(tester, abierto: true, navegando: true);
      expect(find.text('Panel de zona'), findsOneWidget);
      expect(find.text('7,2 km'), findsOneWidget);
    });

    testWidgets('al cerrar la hoja el panel se va y queda tiempo y km', (
      tester,
    ) async {
      await mostrar(tester, abierto: false);
      expect(find.text('Panel de zona'), findsNothing);
      expect(find.text('18 min · 7,2 km'), findsOneWidget);

      await mostrar(tester, abierto: false, navegando: true);
      expect(find.text('18 min · 7,2 km · llegada 14:32'), findsOneWidget);
    });

    testWidgets('sin cuadra tocada el panel explica qué hacer', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: PanelZona())),
      );
      expect(find.text(PanelZona.ayuda), findsOneWidget);
    });
  });
}
