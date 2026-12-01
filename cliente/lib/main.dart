import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

const apiBase = String.fromEnvironment(
  'API_BASE',
  defaultValue: 'http://127.0.0.1:8000',
);
const accessToken = String.fromEnvironment('ACCESS_TOKEN');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (accessToken.isNotEmpty) {
    MapboxOptions.setAccessToken(accessToken);
  }
  runApp(const SigisApp());
}

class Punto {
  const Punto({
    required this.nombre,
    required this.lng,
    required this.lat,
  });

  final String nombre;
  final double lng;
  final double lat;

  factory Punto.fromJson(Map<String, dynamic> json) {
    return Punto(
      nombre: json['nombre'] as String,
      lng: (json['lng'] as num).toDouble(),
      lat: (json['lat'] as num).toDouble(),
    );
  }
}

class Salud {
  const Salud({
    required this.ok,
    required this.paso,
    required this.detalle,
    this.base,
    this.usuario,
    this.postgres,
    this.postgis,
    this.punto,
  });

  final bool ok;
  final String paso;
  final String detalle;
  final String? base;
  final String? usuario;
  final String? postgres;
  final String? postgis;
  final Punto? punto;

  factory Salud.fromJson(Map<String, dynamic> json) {
    final punto = json['punto'];
    return Salud(
      ok: json['ok'] == true,
      paso: json['paso'] as String? ?? 'desconocido',
      detalle: json['detalle'] as String? ?? '',
      base: json['base'] as String?,
      usuario: json['usuario'] as String?,
      postgres: json['postgres'] as String?,
      postgis: json['postgis'] as String?,
      punto: punto is Map<String, dynamic> ? Punto.fromJson(punto) : null,
    );
  }
}

class SigisApp extends StatelessWidget {
  const SigisApp({super.key, this.autocomprobar = true});

  final bool autocomprobar;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SIGIS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F3D3E),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      home: ConexionPage(autocomprobar: autocomprobar),
    );
  }
}

class ConexionPage extends StatefulWidget {
  const ConexionPage({super.key, required this.autocomprobar});

  final bool autocomprobar;

  @override
  State<ConexionPage> createState() => _ConexionPageState();
}

class _ConexionPageState extends State<ConexionPage> {
  Salud? _salud;
  String? _errorRed;
  bool _cargando = false;
  MapboxMap? _mapa;
  bool _puntoMarcado = false;

  @override
  void initState() {
    super.initState();
    if (widget.autocomprobar) {
      _comprobar();
    }
  }

  Future<void> _comprobar() async {
    setState(() {
      _cargando = true;
      _errorRed = null;
    });
    try {
      final respuesta = await http
          .get(Uri.parse('$apiBase/salud'))
          .timeout(const Duration(seconds: 5));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      setState(() {
        _salud = Salud.fromJson(cuerpo);
        _puntoMarcado = false;
      });
    } catch (error) {
      setState(() {
        _salud = null;
        _errorRed = 'No llegué a $apiBase. ¿Está corriendo la API? $error';
      });
    } finally {
      if (mounted) {
        setState(() => _cargando = false);
      }
    }
  }

  Future<void> _marcarPunto() async {
    final punto = _salud?.punto;
    final mapa = _mapa;
    if (punto == null || mapa == null || _puntoMarcado) {
      return;
    }
    _puntoMarcado = true;
    final datos = jsonEncode({
      'type': 'Feature',
      'properties': {'nombre': punto.nombre},
      'geometry': {
        'type': 'Point',
        'coordinates': [punto.lng, punto.lat],
      },
    });
    await mapa.addSource(GeoJsonSource(id: 'punto-prueba', data: datos));
    await mapa.addLayer(
      CircleLayer(
        id: 'punto-prueba-circulo',
        sourceId: 'punto-prueba',
        circleRadius: 9,
        circleColor: 0xFF0F3D3E,
        circleStrokeWidth: 2,
        circleStrokeColor: 0xFFFFFFFF,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final salud = _salud;
    final punto = salud?.punto;
    return Scaffold(
      appBar: AppBar(title: const Text('SIGIS')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: _EstadoConexion(
              cargando: _cargando,
              salud: salud,
              errorRed: _errorRed,
              onProbar: _comprobar,
            ),
          ),
          Expanded(child: _mapaOAviso(punto)),
        ],
      ),
    );
  }

  Widget _mapaOAviso(Punto? punto) {
    if (accessToken.isEmpty) {
      return const _Aviso(
        titulo: 'Falta el token de Mapbox',
        texto:
            'La API se puede probar igual. Para ver el mapa, ejecutá la app con --dart-define=ACCESS_TOKEN y tu token público.',
      );
    }
    if (_cargando && _salud == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final centro = punto == null
        ? Position(-56.1913, -34.9055)
        : Position(punto.lng, punto.lat);
    return MapWidget(
      key: ValueKey('${centro.lng},${centro.lat}'),
      styleUri: MapboxStyles.MAPBOX_STREETS,
      viewport: CameraViewportState(center: Point(coordinates: centro), zoom: punto == null ? 3 : 13),
      onMapCreated: (mapa) => _mapa = mapa,
      onStyleLoadedListener: (_) {
        _marcarPunto();
      },
      onMapLoadErrorListener: (evento) {
        if (!mounted) {
          return;
        }
        setState(() {
          _errorRed = 'Mapbox no cargó el mapa: ${evento.message}';
        });
      },
    );
  }
}

class _EstadoConexion extends StatelessWidget {
  const _EstadoConexion({
    required this.cargando,
    required this.salud,
    required this.errorRed,
    required this.onProbar,
  });

  final bool cargando;
  final Salud? salud;
  final String? errorRed;
  final VoidCallback onProbar;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ok = salud?.ok == true && errorRed == null;
    final titulo = cargando
        ? 'Consultando $apiBase/salud'
        : errorRed != null
        ? 'Sin respuesta de la API'
        : salud == null
        ? 'Conexión sin probar'
        : ok
        ? 'API, PostgreSQL y PostGIS responden'
        : 'La cadena se corta en ${salud!.paso}';
    final detalle = errorRed ?? salud?.detalle ?? 'Tocá probar para consultar la base mapa.';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  ok ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: ok ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(titulo, style: Theme.of(context).textTheme.titleMedium),
                ),
                TextButton(
                  onPressed: cargando ? null : onProbar,
                  child: const Text('Probar'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(detalle),
            if (salud != null && errorRed == null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (salud!.base != null) _Dato(etiqueta: 'Base', valor: salud!.base!),
                  if (salud!.usuario != null)
                    _Dato(etiqueta: 'Usuario', valor: salud!.usuario!),
                  if (salud!.postgis != null)
                    _Dato(etiqueta: 'PostGIS', valor: salud!.postgis!),
                  if (salud!.postgres != null)
                    _Dato(etiqueta: 'PostgreSQL', valor: salud!.postgres!),
                  if (salud!.punto != null)
                    _Dato(
                      etiqueta: salud!.punto!.nombre,
                      valor:
                          '${salud!.punto!.lat.toStringAsFixed(4)}, ${salud!.punto!.lng.toStringAsFixed(4)}',
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Dato extends StatelessWidget {
  const _Dato({required this.etiqueta, required this.valor});

  final String etiqueta;
  final String valor;

  @override
  Widget build(BuildContext context) {
    return Chip(
      label: Text('$etiqueta: $valor'),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _Aviso extends StatelessWidget {
  const _Aviso({required this.titulo, required this.texto});

  final String titulo;
  final String texto;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.map_outlined, size: 40, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 12),
              Text(titulo, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(texto, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}
