import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

const _apiBaseDefinida = String.fromEnvironment('API_BASE');
const accessToken = String.fromEnvironment('ACCESS_TOKEN');

String resolverApiBase() {
  if (_apiBaseDefinida.isNotEmpty) {
    return _apiBaseDefinida;
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    return 'http://10.0.2.2:8000';
  }
  return 'http://127.0.0.1:8000';
}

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

class Marcas {
  const Marcas({
    required this.total,
    required this.enVista,
    required this.devueltos,
    required this.agrupados,
    required this.recorte,
    required this.geojson,
  });

  final int total;
  final int enVista;
  final int devueltos;
  final bool agrupados;
  final bool recorte;
  final String geojson;

  factory Marcas.fromJson(Map<String, dynamic> json) {
    final geojson = json['geojson'];
    if (geojson is! Map<String, dynamic>) {
      throw const FormatException('La API no devolvió el GeoJSON de siniestros.');
    }
    return Marcas(
      total: (json['total'] as num?)?.toInt() ?? 0,
      enVista: (json['en_vista'] as num?)?.toInt() ?? 0,
      devueltos: (json['devueltos'] as num?)?.toInt() ?? 0,
      agrupados: json['agrupados'] == true,
      recorte: json['recorte'] == true,
      geojson: jsonEncode(geojson),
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
  static final CameraViewportState _vistaMundo = CameraViewportState(
    center: Point(coordinates: Position(0, 15)),
    zoom: 1.1,
  );

  late final String _apiBase = resolverApiBase();

  Salud? _salud;
  String? _errorRed;
  bool _cargando = false;
  Marcas? _marcas;
  String? _errorMarcas;
  bool _cargandoMarcas = false;
  String? _seleccionTitulo;
  String? _seleccionDetalle;
  MapboxMap? _mapa;
  GeoJsonSource? _fuente;
  bool _estiloListo = false;
  bool _capasListas = false;
  Future<void>? _montaje;
  int _pedidoMarcas = 0;
  String? _vistaConsultada;
  Timer? _reintentoVista;

  @override
  void initState() {
    super.initState();
    if (widget.autocomprobar) {
      _comprobar();
      _cargarSiniestros(mundo: true);
    }
  }

  @override
  void dispose() {
    _reintentoVista?.cancel();
    super.dispose();
  }

  Future<void> _comprobar() async {
    setState(() {
      _cargando = true;
      _errorRed = null;
    });
    try {
      final respuesta = await http
          .get(Uri.parse('$_apiBase/salud'))
          .timeout(const Duration(seconds: 5));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      if (!mounted) {
        return;
      }
      setState(() => _salud = Salud.fromJson(cuerpo));
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _salud = null;
        _errorRed = 'No llegué a $_apiBase. ¿Está corriendo la API? $error';
      });
    } finally {
      if (mounted) {
        setState(() => _cargando = false);
      }
    }
  }

  Future<void> _cargarSiniestros({bool mundo = false}) async {
    final pedido = ++_pedidoMarcas;
    double oeste = -180;
    double sur = -85;
    double este = 180;
    double norte = 85;
    var zoom = 1.1;
    final mapa = _mapa;
    if (!mundo && mapa != null) {
      try {
        final camara = await mapa.getCameraState();
        final limites = await mapa.coordinateBoundsForCamera(
          CameraOptions(
            center: camara.center,
            padding: camara.padding,
            zoom: camara.zoom,
            bearing: camara.bearing,
            pitch: camara.pitch,
          ),
        );
        zoom = camara.zoom;
        if (!limites.infiniteBounds) {
          oeste = limites.southwest.coordinates.lng.toDouble();
          sur = limites.southwest.coordinates.lat.toDouble();
          este = limites.northeast.coordinates.lng.toDouble();
          norte = limites.northeast.coordinates.lat.toDouble();
        }
      } catch (error) {
        if (!mounted || pedido != _pedidoMarcas) {
          return;
        }
        setState(() => _errorMarcas = 'No pude leer la vista del mapa. $error');
        return;
      }
    }
    final clave =
        '${oeste.toStringAsFixed(2)},${sur.toStringAsFixed(2)},${este.toStringAsFixed(2)},${norte.toStringAsFixed(2)},${zoom.toStringAsFixed(1)}';
    if (clave == _vistaConsultada && _marcas != null) {
      return;
    }
    if (!mounted || pedido != _pedidoMarcas) {
      return;
    }
    setState(() {
      _cargandoMarcas = true;
      _errorMarcas = null;
    });
    try {
      final uri = Uri.parse('$_apiBase/siniestros').replace(
        queryParameters: {
          'oeste': oeste.toString(),
          'sur': sur.toString(),
          'este': este.toString(),
          'norte': norte.toString(),
          'zoom': zoom.toString(),
        },
      );
      final respuesta = await http.get(uri).timeout(const Duration(seconds: 20));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      if (cuerpo['ok'] != true) {
        throw FormatException(cuerpo['detalle'] as String? ?? 'La API no pudo leer siniestros.');
      }
      final marcas = Marcas.fromJson(cuerpo);
      if (!mounted || pedido != _pedidoMarcas) {
        return;
      }
      _vistaConsultada = clave;
      setState(() => _marcas = marcas);
      await _aplicarMarcas(marcas.geojson);
    } catch (error) {
      if (!mounted || pedido != _pedidoMarcas) {
        return;
      }
      setState(() => _errorMarcas = 'No pude marcar los siniestros. $error');
    } finally {
      if (mounted && pedido == _pedidoMarcas) {
        setState(() => _cargandoMarcas = false);
      }
    }
  }

  void _programarVista() {
    _reintentoVista?.cancel();
    _reintentoVista = Timer(const Duration(milliseconds: 350), () {
      _cargarSiniestros();
    });
  }

  Future<void> _asegurarCapas() {
    final mapa = _mapa;
    if (mapa == null || !_estiloListo) {
      return Future.value();
    }
    return _montaje ??= _montarCapas(mapa);
  }

  Future<void> _montarCapas(MapboxMap mapa) async {
    if (_capasListas) {
      return;
    }
    _capasListas = true;
    final fuente = GeoJsonSource(
      id: 'siniestros',
      data: '{"type":"FeatureCollection","features":[]}',
    );
    _fuente = fuente;
    await mapa.addSource(fuente);
    await mapa.addLayer(
      CircleLayer(
        id: 'siniestros-grupos',
        sourceId: 'siniestros',
        filter: const [
          '==',
          ['get', 'agrupado'],
          true,
        ],
        circleColor: 0xFFC2410C,
        circleStrokeWidth: 2,
        circleStrokeColor: 0xFFFFFFFF,
        circleRadiusExpression: const [
          'interpolate',
          ['linear'],
          ['get', 'cantidad'],
          1,
          8,
          100,
          14,
          10000,
          22,
          200000,
          34,
        ],
      ),
    );
    await mapa.addLayer(
      CircleLayer(
        id: 'siniestros-puntos',
        sourceId: 'siniestros',
        filter: const [
          '==',
          ['get', 'agrupado'],
          false,
        ],
        circleRadius: 6,
        circleStrokeWidth: 1.5,
        circleStrokeColor: 0xFFFFFFFF,
        circleColorExpression: const [
          'case',
          [
            '>',
            ['to-number', ['get', 'fallecidos']],
            0,
          ],
          '#B91C1C',
          '#0F3D3E',
        ],
      ),
    );
    await mapa.addLayer(
      SymbolLayer(
        id: 'siniestros-cuentas',
        sourceId: 'siniestros',
        filter: const [
          '==',
          ['get', 'agrupado'],
          true,
        ],
        textFieldExpression: const ['get', 'etiqueta'],
        textSize: 12,
        textColor: 0xFFFFFFFF,
        textHaloColor: 0xFF7C2D12,
        textHaloWidth: 1,
        textAllowOverlap: true,
        textIgnorePlacement: true,
      ),
    );
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-grupos'),
        (feature, _) => _elegir(feature.properties),
        radius: 16,
      ),
    );
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-puntos'),
        (feature, _) => _elegir(feature.properties),
        radius: 16,
      ),
    );
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-cuentas'),
        (feature, _) => _elegir(feature.properties),
        radius: 16,
      ),
    );
  }

  Future<void> _aplicarMarcas(String geojson) async {
    await _asegurarCapas();
    await _fuente?.updateGeoJSON(geojson);
  }

  void _elegir(Map<String, Object?> propiedades) {
    if (!mounted) {
      return;
    }
    setState(() {
      _seleccionTitulo = propiedades['titulo']?.toString() ?? 'Siniestro';
      _seleccionDetalle = propiedades['detalle']?.toString() ?? '';
    });
  }

  Future<void> _volar(double lng, double lat, double zoom) async {
    final mapa = _mapa;
    if (mapa == null) {
      return;
    }
    await mapa.flyTo(
      CameraOptions(
        center: Point(coordinates: Position(lng, lat)),
        zoom: zoom,
      ),
      MapAnimationOptions(duration: 1400),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('SIGIS')),
      body: accessToken.isEmpty ? _sinMapa() : _conMapa(),
    );
  }

  Widget _sinMapa() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: _tarjeta(),
        ),
        const Expanded(
          child: _Aviso(
            titulo: 'Falta el token de Mapbox',
            texto:
                'La API se puede probar igual. Para ver el mapa mundi, ejecutá la app con --dart-define=ACCESS_TOKEN y tu token público.',
          ),
        ),
      ],
    );
  }

  Widget _conMapa() {
    return Stack(
      children: [
        Positioned.fill(child: _mapaWidget()),
        Positioned(
          left: 12,
          right: 12,
          top: 12,
          child: _tarjeta(compacto: true),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: _barraMarcas(),
        ),
      ],
    );
  }

  Widget _mapaWidget() {
    return MapWidget(
      key: const ValueKey('mapa-mundi'),
      styleUri: MapboxStyles.MAPBOX_STREETS,
      viewport: _vistaMundo,
      onMapCreated: (mapa) => _mapa = mapa,
      onStyleLoadedListener: (_) {
        _estiloListo = true;
        final geojson = _marcas?.geojson;
        if (geojson != null) {
          _aplicarMarcas(geojson);
        } else {
          _asegurarCapas();
        }
      },
      onMapIdleListener: (_) => _programarVista(),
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

  Widget _tarjeta({bool compacto = false}) {
    return _EstadoConexion(
      cargando: _cargando,
      salud: _salud,
      errorRed: _errorRed,
      apiBase: _apiBase,
      compacto: compacto,
      onProbar: () {
        _comprobar();
        _vistaConsultada = null;
        _cargarSiniestros();
      },
    );
  }

  Widget _barraMarcas() {
    final marcas = _marcas;
    final scheme = Theme.of(context).colorScheme;
    final texto = _errorMarcas ??
        (marcas == null
            ? 'Esperando las ubicaciones de siniestros.'
            : marcas.agrupados
            ? '${_miles(marcas.total)} siniestros en la base. ${_miles(marcas.devueltos)} zonas en esta vista.'
            : '${_miles(marcas.devueltos)} siniestros marcados en esta vista.');
    final ayuda = marcas == null
        ? null
        : marcas.agrupados
        ? 'Cada círculo naranja agrupa siniestros de esa zona. Acercá el mapa para verlos uno por uno.'
        : marcas.recorte
        ? 'Hay más siniestros que los dibujados. Acercá un poco más.'
        : 'El punto rojo tiene fallecidos. El verde oscuro no.';
    return Material(
      elevation: 3,
      borderRadius: BorderRadius.circular(16),
      color: scheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (_cargandoMarcas)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(Icons.place, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(child: Text(texto)),
              ],
            ),
            if (ayuda != null) ...[
              const SizedBox(height: 4),
              Text(ayuda, style: Theme.of(context).textTheme.bodySmall),
            ],
            if (_seleccionTitulo != null) ...[
              const SizedBox(height: 8),
              Text(_seleccionTitulo!, style: Theme.of(context).textTheme.titleSmall),
              if (_seleccionDetalle != null && _seleccionDetalle!.isNotEmpty)
                Text(_seleccionDetalle!),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: () => _volar(0, 15, 1.1),
                  child: const Text('Mapa mundi'),
                ),
                FilledButton(
                  onPressed: () => _volar(-70.6, -37.5, 4.2),
                  child: const Text('Ver siniestros'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String _miles(int valor) {
  final texto = valor.abs().toString();
  final buffer = StringBuffer(valor < 0 ? '-' : '');
  for (var i = 0; i < texto.length; i++) {
    if (i > 0 && (texto.length - i) % 3 == 0) {
      buffer.write('.');
    }
    buffer.write(texto[i]);
  }
  return buffer.toString();
}

class _EstadoConexion extends StatelessWidget {
  const _EstadoConexion({
    required this.cargando,
    required this.salud,
    required this.errorRed,
    required this.apiBase,
    required this.compacto,
    required this.onProbar,
  });

  final bool cargando;
  final Salud? salud;
  final String? errorRed;
  final String apiBase;
  final bool compacto;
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
        padding: EdgeInsets.all(compacto ? 10 : 16),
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
            if (!compacto || errorRed != null || salud?.ok == false) ...[
              const SizedBox(height: 8),
              Text(detalle),
            ],
            if (!compacto && salud != null && errorRed == null) ...[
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
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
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
