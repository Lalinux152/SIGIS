import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:http/http.dart' as http;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import 'rutas.dart';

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
  const Punto({required this.nombre, required this.lng, required this.lat});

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
      throw const FormatException(
        'La API no devolvió el GeoJSON de siniestros.',
      );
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
  MapboxMap? _mapa;
  GeoJsonSource? _fuente;
  bool _estiloListo = false;
  bool _capasListas = false;
  Future<void>? _montaje;
  int _pedidoMarcas = 0;
  String? _vistaConsultada;
  Timer? _reintentoVista;
  final _busqueda = TextEditingController();
  Timer? _busquedaTimer;
  bool _ignorarBusqueda = false;
  int _pedidoBusqueda = 0;
  int _pedidoRuta = 0;
  List<Lugar> _sugerencias = const [];
  bool _buscando = false;
  String? _errorBusqueda;
  bool _elegirOrigen = false;
  Lugar? _origenManual;
  Lugar? _origenGps;
  Lugar? _destino;
  Lugar? _origenRuta;
  Ruta? _ruta;
  PerfilRuta _perfil = PerfilRuta.auto;
  bool _calculandoRuta = false;
  bool _ubicando = false;
  bool _verPasos = false;
  String? _errorRuta;
  String? _geojsonRuta;
  GeoJsonSource? _fuenteRuta;
  _MarcaElegida? _marca;

  static const _geojsonVacio = '{"type":"FeatureCollection","features":[]}';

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
    _busquedaTimer?.cancel();
    _busqueda.dispose();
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
      final respuesta = await http
          .get(uri)
          .timeout(const Duration(seconds: 20));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      if (cuerpo['ok'] != true) {
        throw FormatException(
          cuerpo['detalle'] as String? ?? 'La API no pudo leer siniestros.',
        );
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
            [
              'to-number',
              ['get', 'fallecidos'],
            ],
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
        (feature, _) => _elegir(feature),
        radius: 16,
      ),
    );
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-puntos'),
        (feature, _) => _elegir(feature),
        radius: 16,
      ),
    );
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-cuentas'),
        (feature, _) => _elegir(feature),
        radius: 16,
      ),
    );
    final fuenteRuta = GeoJsonSource(id: 'ruta', data: _geojsonVacio);
    _fuenteRuta = fuenteRuta;
    await mapa.addSource(fuenteRuta);
    await mapa.addLayer(
      LineLayer(
        id: 'ruta-trazo',
        sourceId: 'ruta',
        filter: const [
          '==',
          ['geometry-type'],
          'LineString',
        ],
        lineCap: LineCap.ROUND,
        lineJoin: LineJoin.ROUND,
        lineColorExpression: const [
          'match',
          ['get', 'modo'],
          'red',
          '#C8102E',
          '#2563EB',
        ],
        lineWidth: 5,
        lineOpacity: 0.95,
      ),
    );
    await mapa.addLayer(
      CircleLayer(
        id: 'ruta-puntos',
        sourceId: 'ruta',
        filter: const [
          '==',
          ['geometry-type'],
          'Point',
        ],
        circleRadiusExpression: const [
          'match',
          ['get', 'rol'],
          'destino',
          8,
          6,
        ],
        circleStrokeWidth: 2,
        circleStrokeColor: 0xFFFFFFFF,
        circleColorExpression: const [
          'match',
          ['get', 'rol'],
          'destino',
          '#DC2626',
          '#2563EB',
        ],
      ),
    );
  }

  Future<void> _aplicarMarcas(String geojson) async {
    await _asegurarCapas();
    await _fuente?.updateGeoJSON(geojson);
  }

  void _elegir(TypedFeaturesetFeature<FeaturesetDescriptor> feature) {
    if (!mounted) {
      return;
    }
    final propiedades = feature.properties;
    final coordenada =
        coordenadaDeNumeros(propiedades['lng'], propiedades['lat']) ??
        coordenadaDeGeometria(feature.geometry);
    final titulo = propiedades['titulo']?.toString() ?? 'Siniestro';
    final detalle = propiedades['detalle']?.toString() ?? '';
    final direccion = propiedades['direccion']?.toString().trim() ?? '';
    setState(() {
      _marca = _MarcaElegida(
        titulo: titulo,
        detalle: detalle,
        agrupada: propiedades['agrupado'] == true,
        lugar: coordenada == null
            ? null
            : Lugar(
                nombre: direccion.isNotEmpty ? direccion : titulo,
                detalle: detalle,
                lng: coordenada.lng,
                lat: coordenada.lat,
              ),
      );
    });
  }

  void _ponerTexto(String texto) {
    _busquedaTimer?.cancel();
    _ignorarBusqueda = true;
    _busqueda.value = TextEditingValue(
      text: texto,
      selection: TextSelection.collapsed(offset: texto.length),
    );
    _ignorarBusqueda = false;
  }

  void _programarBusqueda(String texto) {
    if (_ignorarBusqueda) {
      return;
    }
    _busquedaTimer?.cancel();
    final consulta = texto.trim();
    setState(() {
      if (consulta.length < 3) {
        _sugerencias = const [];
        _errorBusqueda = null;
      }
    });
    if (consulta.length < 3) {
      return;
    }
    _busquedaTimer = Timer(const Duration(milliseconds: 400), () {
      _buscar(consulta);
    });
  }

  Future<void> _buscar(String consulta) async {
    final pedido = ++_pedidoBusqueda;
    setState(() {
      _buscando = true;
      _errorBusqueda = null;
    });
    try {
      final cerca = _origenGps ?? _origenManual;
      final lugares = await buscarLugares(
        token: accessToken,
        consulta: consulta,
        cercaLng: cerca?.lng,
        cercaLat: cerca?.lat,
      );
      if (!mounted || pedido != _pedidoBusqueda) {
        return;
      }
      setState(() {
        _sugerencias = lugares;
        _errorBusqueda = lugares.isEmpty ? 'No encontré esa dirección.' : null;
      });
    } on FalloLugar catch (error) {
      if (!mounted || pedido != _pedidoBusqueda) {
        return;
      }
      setState(() {
        _sugerencias = const [];
        _errorBusqueda = error.mensaje;
      });
    } catch (error) {
      if (!mounted || pedido != _pedidoBusqueda) {
        return;
      }
      setState(() {
        _sugerencias = const [];
        _errorBusqueda = 'No pude buscar direcciones. $error';
      });
    } finally {
      if (mounted && pedido == _pedidoBusqueda) {
        setState(() => _buscando = false);
      }
    }
  }

  Future<void> _enviarBusqueda(String texto) async {
    if (_sugerencias.isNotEmpty) {
      await _elegirSugerencia(_sugerencias.first);
      return;
    }
    final consulta = texto.trim();
    if (consulta.length < 3) {
      return;
    }
    _busquedaTimer?.cancel();
    await _buscar(consulta);
    if (!mounted || _sugerencias.isEmpty) {
      return;
    }
    await _elegirSugerencia(_sugerencias.first);
  }

  Future<void> _elegirSugerencia(Lugar lugar) async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_elegirOrigen) {
      _ponerTexto(_destino?.nombre ?? '');
      setState(() {
        _origenManual = lugar;
        _elegirOrigen = false;
        _sugerencias = const [];
        _errorBusqueda = null;
      });
      if (_destino != null) {
        await _trazar();
      }
      return;
    }
    await _fijarDestino(lugar);
  }

  Future<void> _fijarDestino(Lugar lugar) async {
    _ponerTexto(lugar.nombre);
    setState(() {
      _destino = lugar;
      _sugerencias = const [];
      _errorBusqueda = null;
      _elegirOrigen = false;
      _verPasos = false;
    });
    await _trazar();
  }

  Future<Lugar> _leerUbicacion() async {
    try {
      var servicioActivo = true;
      try {
        servicioActivo = await geo.Geolocator.isLocationServiceEnabled();
      } catch (_) {}
      if (!servicioActivo) {
        throw FalloLugar(
          'Activá la ubicación del dispositivo para saber desde dónde salir.',
        );
      }
      var permiso = await geo.Geolocator.checkPermission();
      if (permiso == geo.LocationPermission.denied) {
        permiso = await geo.Geolocator.requestPermission();
      }
      if (permiso == geo.LocationPermission.denied) {
        throw FalloLugar(
          'Necesito permiso de ubicación para calcular la ruta desde donde estás.',
        );
      }
      if (permiso == geo.LocationPermission.deniedForever) {
        throw FalloLugar(
          'La ubicación está bloqueada. Habilitala en los permisos del navegador o de la app.',
        );
      }
      final posicion = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
      return Lugar(
        nombre: 'Tu ubicación',
        detalle: '',
        lng: posicion.longitude,
        lat: posicion.latitude,
        esAqui: true,
      );
    } on FalloLugar {
      rethrow;
    } on TimeoutException {
      throw FalloLugar('La ubicación tardó demasiado. Probá de nuevo.');
    } catch (error) {
      throw FalloLugar('No pude leer la ubicación. $error');
    }
  }

  Future<Lugar> _reconocer(Lugar aqui) async {
    try {
      final lugares = await buscarLugares(
        token: accessToken,
        consulta: '${aqui.lng},${aqui.lat}',
        inverso: true,
      );
      if (lugares.isEmpty) {
        return aqui;
      }
      final primero = lugares.first;
      final direccion = primero.detalle.isNotEmpty
          ? primero.detalle
          : primero.nombre;
      return Lugar(
        nombre: direccion,
        detalle: 'Tu ubicación',
        lng: aqui.lng,
        lat: aqui.lat,
        esAqui: true,
      );
    } catch (_) {
      return aqui;
    }
  }

  Future<Lugar> _ubicacionReconocida() async {
    final aqui = await _leerUbicacion();
    final reconocida = await _reconocer(aqui);
    if (mounted) {
      setState(() => _origenGps = reconocida);
    }
    await _mostrarPuck();
    return reconocida;
  }

  Future<void> _mostrarPuck() async {
    final mapa = _mapa;
    if (mapa == null) {
      return;
    }
    try {
      await mapa.location.updateSettings(
        LocationComponentSettings(enabled: true, pulsingEnabled: true),
      );
    } catch (_) {}
  }

  Future<Lugar> _resolverOrigen() async {
    final manual = _origenManual;
    if (manual != null) {
      return manual;
    }
    final conocida = _origenGps;
    if (conocida != null) {
      return conocida;
    }
    return _ubicacionReconocida();
  }

  Future<void> _irAMiUbicacion() async {
    setState(() {
      _ubicando = true;
      _errorRuta = null;
    });
    try {
      final aqui = await _ubicacionReconocida();
      if (!mounted) {
        return;
      }
      if (_destino != null && _origenManual == null) {
        await _trazar();
      } else {
        await _volar(aqui.lng, aqui.lat, 15);
      }
    } on FalloLugar catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _errorRuta = error.mensaje);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _errorRuta = 'No pude leer la ubicación. $error');
    } finally {
      if (mounted) {
        setState(() => _ubicando = false);
      }
    }
  }

  Future<void> _trazar() async {
    final destino = _destino;
    if (destino == null) {
      return;
    }
    final pedido = ++_pedidoRuta;
    final perfil = _perfil;
    setState(() {
      _calculandoRuta = true;
      _errorRuta = null;
    });
    try {
      final origen = await _resolverOrigen();
      if (!mounted || pedido != _pedidoRuta) {
        return;
      }
      final ruta = await calcularRuta(
        token: accessToken,
        origen: origen,
        destino: destino,
        perfil: perfil,
        apiBase: _apiBase,
      );
      if (!mounted || pedido != _pedidoRuta) {
        return;
      }
      setState(() {
        _origenRuta = origen;
        _ruta = ruta;
      });
      await _dibujarRuta(ruta, origen, destino);
      if (!mounted || pedido != _pedidoRuta) {
        return;
      }
      await _encuadrarRuta(ruta, destino);
    } on FalloLugar catch (error) {
      if (!mounted || pedido != _pedidoRuta) {
        return;
      }
      setState(() => _errorRuta = error.mensaje);
    } catch (error) {
      if (!mounted || pedido != _pedidoRuta) {
        return;
      }
      setState(() => _errorRuta = 'No pude calcular la ruta. $error');
    } finally {
      if (mounted && pedido == _pedidoRuta) {
        setState(() => _calculandoRuta = false);
      }
    }
  }

  Future<void> _dibujarRuta(Ruta ruta, Lugar origen, Lugar destino) async {
    final geojson = geojsonDeRuta(ruta: ruta, origen: origen, destino: destino);
    _geojsonRuta = geojson;
    await _aplicarRuta(geojson);
  }

  Future<void> _aplicarRuta(String geojson) async {
    await _asegurarCapas();
    await _fuenteRuta?.updateGeoJSON(geojson);
  }

  Future<void> _encuadrarRuta(Ruta ruta, Lugar destino) async {
    final mapa = _mapa;
    if (mapa == null || ruta.coordenadas.isEmpty) {
      return;
    }
    var minLng = ruta.coordenadas.first[0];
    var maxLng = minLng;
    var minLat = ruta.coordenadas.first[1];
    var maxLat = minLat;
    for (final par in ruta.coordenadas) {
      final lng = par[0];
      final lat = par[1];
      if (lng < minLng) minLng = lng;
      if (lng > maxLng) maxLng = lng;
      if (lat < minLat) minLat = lat;
      if (lat > maxLat) maxLat = lat;
    }
    if (maxLng - minLng < 0.0004) {
      minLng -= 0.002;
      maxLng += 0.002;
    }
    if (maxLat - minLat < 0.0004) {
      minLat -= 0.002;
      maxLat += 0.002;
    }
    try {
      final camara = await mapa.cameraForCoordinateBounds(
        CoordinateBounds(
          southwest: Point(coordinates: Position(minLng, minLat)),
          northeast: Point(coordinates: Position(maxLng, maxLat)),
          infiniteBounds: false,
        ),
        MbxEdgeInsets(top: 220, left: 48, bottom: 280, right: 48),
        null,
        null,
        16,
        null,
      );
      await mapa.flyTo(camara, MapAnimationOptions(duration: 900));
    } catch (_) {
      await _volar(destino.lng, destino.lat, 14);
    }
  }

  Future<void> _quitarRuta() async {
    _pedidoRuta++;
    _pedidoBusqueda++;
    _ponerTexto('');
    setState(() {
      _destino = null;
      _origenManual = null;
      _origenRuta = null;
      _ruta = null;
      _errorRuta = null;
      _errorBusqueda = null;
      _verPasos = false;
      _sugerencias = const [];
      _elegirOrigen = false;
      _calculandoRuta = false;
      _geojsonRuta = _geojsonVacio;
    });
    await _fuenteRuta?.updateGeoJSON(_geojsonVacio);
  }

  void _borrarBusqueda() {
    if (_elegirOrigen) {
      setState(() {
        _elegirOrigen = false;
        _sugerencias = const [];
        _errorBusqueda = null;
      });
      _ponerTexto(_destino?.nombre ?? '');
      return;
    }
    _quitarRuta();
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
            texto: 'La API se puede probar igual. Para ver el mapa mundi, ejecutá la app con --dart-define=ACCESS_TOKEN y tu token público.',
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _tarjeta(compacto: true),
              const SizedBox(height: 8),
              _buscador(),
            ],
          ),
        ),
        Positioned(left: 12, right: 12, bottom: 12, child: _barraMarcas()),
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
        final ruta = _geojsonRuta;
        if (ruta != null) {
          _aplicarRuta(ruta);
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

  Widget _buscador() {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 3,
      borderRadius: BorderRadius.circular(16),
      color: scheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_elegirOrigen)
              Row(
                children: [
                  const Expanded(child: Text('Elegí la dirección de origen')),
                  TextButton(
                    onPressed: _borrarBusqueda,
                    child: const Text('Cancelar'),
                  ),
                ],
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _busqueda,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: _elegirOrigen
                          ? 'Dirección de origen'
                          : 'Buscar dirección o lugar',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _busqueda.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Borrar',
                              onPressed: _borrarBusqueda,
                              icon: const Icon(Icons.close),
                            ),
                      border: InputBorder.none,
                      isDense: true,
                    ),
                    onChanged: _programarBusqueda,
                    onSubmitted: _enviarBusqueda,
                  ),
                ),
                IconButton(
                  tooltip: 'Mi ubicación',
                  onPressed: _ubicando ? null : _irAMiUbicacion,
                  icon: _ubicando
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.my_location),
                ),
              ],
            ),
            if (_buscando)
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: LinearProgressIndicator(minHeight: 2),
              ),
            if (_sugerencias.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: ListView.builder(
                  shrinkWrap: true,
                  primary: false,
                  itemCount: _sugerencias.length,
                  itemBuilder: (context, indice) {
                    final lugar = _sugerencias[indice];
                    final subtitulo =
                        lugar.detalle.isEmpty || lugar.detalle == lugar.nombre
                        ? null
                        : lugar.detalle;
                    return ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                      title: Text(lugar.nombre),
                      subtitle: subtitulo == null
                          ? null
                          : Text(
                              subtitulo,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                      onTap: () => _elegirSugerencia(lugar),
                    );
                  },
                ),
              ),
            if (_errorBusqueda != null ||
                (_destino == null && _errorRuta != null))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Text(
                  _errorBusqueda ?? _errorRuta!,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _barraMarcas() {
    final marcas = _marcas;
    final scheme = Theme.of(context).colorScheme;
    final marca = _marca;
    final texto =
        _errorMarcas ??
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
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.46,
      ),
      child: Material(
        elevation: 3,
        borderRadius: BorderRadius.circular(16),
        color: scheme.surface,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_destino != null) ...[
                _resumenRuta(),
                const Divider(height: 16),
              ],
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
              if (marca != null) ...[
                const SizedBox(height: 8),
                Text(
                  marca.titulo,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (marca.detalle.isNotEmpty) Text(marca.detalle),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => _volar(0, 15, 1.1),
                    child: const Text('Mapa mundi'),
                  ),
                  FilledButton(
                    onPressed: () => _volar(-70.6, -37.5, 4.2),
                    child: const Text('Ver siniestros'),
                  ),
                  if (marca?.lugar != null)
                    FilledButton.icon(
                      onPressed: _calculandoRuta
                          ? null
                          : () => _fijarDestino(marca!.lugar!),
                      icon: const Icon(Icons.directions),
                      label: Text(
                        marca!.agrupada ? 'Ir a esta zona' : 'Cómo llegar',
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String? _aclaracion(Lugar lugar) {
    if (lugar.esAqui) {
      return lugar.nombre == 'Tu ubicación' ? null : lugar.nombre;
    }
    if (lugar.detalle.isEmpty || lugar.detalle == lugar.nombre) {
      return null;
    }
    return lugar.detalle;
  }

  Widget _resumenRuta() {
    final scheme = Theme.of(context).colorScheme;
    final ruta = _ruta;
    final origen = _origenRuta ?? _origenManual ?? _origenGps;
    final destino = _destino;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (ruta != null) ...[
          Text(
            '${textoDuracion(ruta.duracionSegundos)} · ${textoDistancia(ruta.distanciaMetros)}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (ruta.nota != null)
            Text(ruta.nota!, style: Theme.of(context).textTheme.bodySmall),
        ] else if (_calculandoRuta)
          Text(
            _perfil == PerfilRuta.bus
                ? 'Buscando un recorrido RED…'
                : 'Calculando el camino…',
          )
        else
          Text('Ruta', style: Theme.of(context).textTheme.titleMedium),
        if (origen != null) ...[
          const SizedBox(height: 6),
          Text(origen.esAqui ? 'Desde tu ubicación' : 'Desde ${origen.nombre}'),
          if (_aclaracion(origen) != null)
            Text(
              _aclaracion(origen)!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
        if (destino != null) ...[
          const SizedBox(height: 2),
          Text('Hasta ${destino.nombre}'),
          if (_aclaracion(destino) != null)
            Text(
              _aclaracion(destino)!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
        if (_errorRuta != null) ...[
          const SizedBox(height: 6),
          Text(
            _errorRuta!,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: scheme.error),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final perfil in PerfilRuta.values)
              ChoiceChip(
                label: Text(perfil.etiqueta),
                selected: _perfil == perfil,
                onSelected: _calculandoRuta
                    ? null
                    : (elegido) {
                        if (!elegido || _perfil == perfil) {
                          return;
                        }
                        setState(() => _perfil = perfil);
                        _trazar();
                      },
              ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: () {
                setState(() {
                  _elegirOrigen = true;
                  _sugerencias = const [];
                  _errorBusqueda = null;
                });
                _ponerTexto('');
              },
              child: const Text('Cambiar origen'),
            ),
            if (_origenManual != null)
              TextButton(
                onPressed: _calculandoRuta
                    ? null
                    : () {
                        setState(() => _origenManual = null);
                        _trazar();
                      },
                child: const Text('Usar mi ubicación'),
              ),
            if (ruta != null)
              TextButton(
                onPressed: () => setState(() => _verPasos = !_verPasos),
                child: Text(
                  _verPasos ? 'Ocultar indicaciones' : 'Indicaciones',
                ),
              ),
            TextButton(
              onPressed: _quitarRuta,
              child: const Text('Quitar ruta'),
            ),
          ],
        ),
        if (_verPasos && ruta != null && ruta.pasos.isNotEmpty) ...[
          const SizedBox(height: 4),
          for (final paso in ruta.pasos)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '${paso.instruccion} · ${textoDistancia(paso.distanciaMetros)}',
              ),
            ),
        ],
      ],
    );
  }
}

class _MarcaElegida {
  const _MarcaElegida({
    required this.titulo,
    required this.detalle,
    required this.agrupada,
    this.lugar,
  });

  final String titulo;
  final String detalle;
  final bool agrupada;
  final Lugar? lugar;
}

Coordenada? coordenadaDeGeometria(Map<String?, Object?> geometria) {
  return _coordenadaDeValor(geometria['coordinates']);
}

Coordenada? _coordenadaDeValor(Object? crudas) {
  if (crudas is Point) {
    return Coordenada(
      crudas.coordinates.lng.toDouble(),
      crudas.coordinates.lat.toDouble(),
    );
  }
  if (crudas is Position) {
    return Coordenada(crudas.lng.toDouble(), crudas.lat.toDouble());
  }
  if (crudas is List && crudas.length >= 2) {
    return coordenadaDeNumeros(crudas[0], crudas[1]);
  }
  return null;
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
    final detalle =
        errorRed ??
        salud?.detalle ??
        'Tocá probar para consultar la base mapa.';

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
                  child: Text(
                    titulo,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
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
                  if (salud!.base != null)
                    _Dato(etiqueta: 'Base', valor: salud!.base!),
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
              Icon(
                Icons.map_outlined,
                size: 40,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                titulo,
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(texto, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}
