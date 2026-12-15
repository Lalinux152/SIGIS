import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:http/http.dart' as http;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart' hide Size;
import 'package:sigis/navegacion.dart';
import 'package:sigis/notificacion_velocidad.dart';
import 'package:sigis/rutas.dart';
import 'package:sigis/velocidad.dart';

const _apiBaseDefinida = String.fromEnvironment('API_BASE');
const accessToken = String.fromEnvironment('ACCESS_TOKEN');

bool tokenMapboxValido(String token) {
  if (token.isEmpty) {
    return false;
  }
  if (!token.startsWith('pk.')) {
    return false;
  }
  if (token.contains('TU_TOKEN') || token.contains('TOKEN_REAL')) {
    return false;
  }
  return true;
}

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
  if (tokenMapboxValido(accessToken)) {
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

class ResumenIndice {
  const ResumenIndice({
    required this.total,
    required this.promedio,
    required this.maximo,
    required this.muyAlto,
    required this.alto,
  });

  final int total;
  final double promedio;
  final double maximo;
  final int muyAlto;
  final int alto;

  factory ResumenIndice.fromJson(Map<String, dynamic> json) {
    final base = json['base'];
    if (base is! Map<String, dynamic>) {
      throw const FormatException('La API no devolvió base de resumen del indice.');
    }

    double leerDouble(dynamic valor) {
      if (valor is num) {
        return valor.toDouble();
      }
      return double.tryParse(valor?.toString() ?? '') ?? 0;
    }

    var muyAlto = 0;
    var alto = 0;
    final niveles = json['por_nivel_4'];
    if (niveles is List) {
      for (final item in niveles) {
        if (item is Map<String, dynamic>) {
          final nivel = item['nivel_4']?.toString();
          final n = (item['n'] as num?)?.toInt() ?? 0;
          if (nivel == 'muy_alto') {
            muyAlto = n;
          } else if (nivel == 'alto') {
            alto = n;
          }
        }
      }
    }

    return ResumenIndice(
      total: (base['total'] as num?)?.toInt() ?? 0,
      promedio: leerDouble(base['promedio']),
      maximo: leerDouble(base['maximo']),
      muyAlto: muyAlto,
      alto: alto,
    );
  }
}

class ResumenZona {
  const ResumenZona({
    required this.frecuencia,
    required this.tipoPredominante,
    required this.causaPrincipal,
    required this.horariosMayorRiesgo,
  });

  final int frecuencia;
  final String tipoPredominante;
  final String causaPrincipal;
  final List<String> horariosMayorRiesgo;

  factory ResumenZona.fromJson(Map<String, dynamic> json) {
    final horariosRaw = json['horarios_mayor_riesgo'];
    final horarios = <String>[];
    if (horariosRaw is List) {
      for (final item in horariosRaw) {
        if (item is Map<String, dynamic>) {
          final franja = item['franja']?.toString() ?? '';
          final n = (item['n'] as num?)?.toInt() ?? 0;
          if (franja.isNotEmpty) {
            horarios.add('$franja ($n)');
          }
        }
      }
    }
    return ResumenZona(
      frecuencia: (json['frecuencia'] as num?)?.toInt() ?? 0,
      tipoPredominante: json['tipo_predominante']?.toString() ?? 'Sin tipo',
      causaPrincipal: json['causa_principal']?.toString() ?? 'Sin causa',
      horariosMayorRiesgo: horarios,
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
    center: Point(coordinates: Position(-70.65, -33.45)),
    zoom: 13.0,
  );

  late final String _apiBase = resolverApiBase();

  Salud? _salud;
  String? _errorRed;
  bool _cargando = false;
  Marcas? _marcas;
  String? _errorMarcas;
  bool _cargandoMarcas = false;
  bool _modoIndice = false;
  bool _cargandoIndice = false;
  String? _errorIndice;
  int? _indiceTotal;
  int? _indiceDevueltos;
  ResumenIndice? _resumenIndice;
  String? _errorResumenIndice;
  ResumenZona? _resumenZona;
  bool _cargandoResumenZona = false;
  String? _errorResumenZona;
  int _pedidoResumenZona = 0;
  String _tipoDiaIndice = 'laboral';
  String _franjaIndice = '06_11';
  String? _seleccionTitulo;
  String? _seleccionDetalle;
  MapboxMap? _mapa;
  GeoJsonSource? _fuente;
  GeoJsonSource? _fuenteIndice;
  String? _indiceGeojson;
  bool _estiloListo = false;
  bool _capasListas = false;
  Future<void>? _montaje;
  int _pedidoMarcas = 0;
  int _pedidoIndice = 0;
  String? _vistaConsultada;
  Timer? _reintentoVista;
  final TextEditingController _destinoCtrl = TextEditingController();
  Timer? _busquedaTimer;
  StreamSubscription<geo.Position>? _posicion;
  List<Lugar> _sugerencias = const [];
  List<OpcionRuta> _opciones = const [];
  Lugar? _origenNav;
  Lugar? _destinoNav;
  String _perfilNav = 'auto';
  int _seleccionRuta = 0;
  int _pasoNav = 0;
  bool _cargandoRuta = false;
  bool _navegando = false;
  String? _errorRuta;
  GeoJsonSource? _fuenteRutas;
  bool _ubicacionInicialIntentada = false;
  geo.Position? _ultimaPosicionCamara;
  DateTime? _ultimaCamaraNav;
  bool _vigilar = true;
  bool _excesoVelocidad = false;
  bool _avisosSistema = false;
  String _textoVelocidad = 'Midiendo…';
  String _detalleVelocidad = 'El primer cálculo llega al minuto de GPS.';
  MuestraGps? _muestraPrevia;
  StreamSubscription<geo.Position>? _vigilanciaSub;
  int _pedidoVelocidad = 0;

  @override
  void initState() {
    super.initState();
    if (widget.autocomprobar) {
      _comprobar();
      _cargarResumenIndice();
      _iniciarVigilancia();
    }
  }

  Future<void> _centrarInicioInteligente() async {
    if (_ubicacionInicialIntentada) {
      return;
    }
    _ubicacionInicialIntentada = true;

    geo.Position? posicion;
    var nombre = 'Última ubicación conocida';
    var detalle = 'Tomada del dispositivo';

    try {
      final servicio = await geo.Geolocator.isLocationServiceEnabled();
      if (servicio) {
        var permiso = await geo.Geolocator.checkPermission();
        if (permiso == geo.LocationPermission.denied) {
          permiso = await geo.Geolocator.requestPermission();
        }
        final permitido = permiso == geo.LocationPermission.whileInUse ||
            permiso == geo.LocationPermission.always;
        if (permitido) {
          posicion = await geo.Geolocator.getCurrentPosition(
            locationSettings: const geo.LocationSettings(
              accuracy: geo.LocationAccuracy.high,
            ),
            timeLimit: const Duration(seconds: 6),
          );
          nombre = 'Tu ubicación';
          detalle = 'Ubicación actual';
        }
      }
    } catch (_) {
      posicion = null;
    }

    posicion ??= await geo.Geolocator.getLastKnownPosition();
    if (posicion != null) {
      final marca = posicion.timestamp;
      if (marca != null && DateTime.now().difference(marca) > const Duration(hours: 24)) {
        posicion = null;
      }
    }

    if (posicion != null) {
      _origenNav = Lugar(
        nombre: nombre,
        detalle: detalle,
        lng: posicion.longitude,
        lat: posicion.latitude,
        esAqui: true,
      );
      await _volar(posicion.longitude, posicion.latitude, 13.0);
      _cargarSiniestros();
      return;
    }

    _cargarSiniestros();
  }

  @override
  void dispose() {
    _reintentoVista?.cancel();
    _busquedaTimer?.cancel();
    _posicion?.cancel();
    _vigilanciaSub?.cancel();
    _destinoCtrl.dispose();
    super.dispose();
  }

  geo.LocationSettings _ajustesVigilancia() {
    if (kIsWeb) {
      return const geo.LocationSettings(
        accuracy: geo.LocationAccuracy.high,
        distanceFilter: 0,
      );
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      return geo.AndroidSettings(
        accuracy: geo.LocationAccuracy.high,
        distanceFilter: 0,
        intervalDuration: const Duration(seconds: 60),
        foregroundNotificationConfig: const geo.ForegroundNotificationConfig(
          notificationTitle: 'SIGIS vigila la velocidad',
          notificationText:
              'Calcula una vez por minuto si superás el límite en la Región Metropolitana.',
          notificationChannelName: 'Vigilancia de velocidad',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    return const geo.LocationSettings(
      accuracy: geo.LocationAccuracy.high,
      distanceFilter: 0,
    );
  }

  void _ponerVelocidad(String texto, String detalle, {bool exceso = false}) {
    if (!mounted) {
      return;
    }
    setState(() {
      _textoVelocidad = texto;
      _detalleVelocidad = detalle;
      _excesoVelocidad = exceso;
    });
  }

  Future<void> _cerrarAlertaVelocidad() async {
    if (!_excesoVelocidad && !_avisosSistema) {
      return;
    }
    await retirarAlertaVelocidad();
  }

  Future<void> _iniciarVigilancia() async {
    await _vigilanciaSub?.cancel();
    _vigilanciaSub = null;
    if (!_vigilar || !mounted) {
      return;
    }
    try {
      final servicio = await geo.Geolocator.isLocationServiceEnabled();
      if (!servicio) {
        _ponerVelocidad('Ubicación apagada', 'Activá el GPS para calcular la velocidad.');
        return;
      }
      var permiso = await geo.Geolocator.checkPermission();
      if (permiso == geo.LocationPermission.denied) {
        permiso = await geo.Geolocator.requestPermission();
      }
      final permitido = permiso == geo.LocationPermission.whileInUse ||
          permiso == geo.LocationPermission.always;
      if (!permitido) {
        _ponerVelocidad('Sin permiso de ubicación', 'La alerta necesita el GPS.');
        return;
      }
      _muestraPrevia = null;
      _ponerVelocidad('Midiendo…', 'El primer cálculo llega al minuto de GPS.');
      _vigilanciaSub = geo.Geolocator.getPositionStream(
        locationSettings: _ajustesVigilancia(),
      ).listen(
        _alGpsVigilancia,
        onError: (Object error) {
          _ponerVelocidad('GPS', 'No pude leer la ubicación. $error');
        },
      );
    } catch (error) {
      _ponerVelocidad('GPS', 'No pude vigilar la velocidad. $error');
    }
  }

  Future<void> _cambiarVigilancia(bool activa) async {
    setState(() => _vigilar = activa);
    if (!activa) {
      await _vigilanciaSub?.cancel();
      _vigilanciaSub = null;
      _muestraPrevia = null;
      await _cerrarAlertaVelocidad();
      _ponerVelocidad(
        'Alerta apagada',
        'Activala para medir la velocidad una vez por minuto.',
      );
      return;
    }
    await pedirPermisoAviso().then((concedido) {
      if (mounted) {
        setState(() => _avisosSistema = concedido);
      }
    });
    await _iniciarVigilancia();
  }

  Future<void> _permitirAvisos() async {
    final concedido = await pedirPermisoAviso();
    if (!mounted) {
      return;
    }
    setState(() => _avisosSistema = concedido);
  }

  void _alGpsVigilancia(geo.Position pos) {
    if (!_vigilar || !mounted) {
      return;
    }
    final actual = MuestraGps(
      momento: DateTime.now(),
      lng: pos.longitude,
      lat: pos.latitude,
      precisionMetros: pos.accuracy,
    );
    final previa = _muestraPrevia;
    if (previa == null) {
      _muestraPrevia = actual;
      return;
    }
    final calculo = calcularVelocidadMinuto(previa, actual);
    if (calculo == null) {
      return;
    }
    _muestraPrevia = actual;
    if (!calculo.valida) {
      _ponerVelocidad('Sin cálculo', calculo.omision ?? 'GPS inestable.');
      return;
    }
    _consultarLimite(actual, calculo);
  }

  Future<void> _consultarLimite(MuestraGps muestra, CalculoVelocidad calculo) async {
    final pedido = ++_pedidoVelocidad;
    final kmh = calculo.kmh!;
    try {
      final parametros = <String, String>{
        'lng': muestra.lng.toString(),
        'lat': muestra.lat.toString(),
      };
      final rumbo = calculo.rumbo;
      if (rumbo != null) {
        parametros['rumbo'] = rumbo.toString();
      }
      final uri = Uri.parse('$_apiBase/velocidad/limite').replace(queryParameters: parametros);
      final respuesta = await http.get(uri).timeout(const Duration(seconds: 8));
      if (!mounted || pedido != _pedidoVelocidad || !_vigilar) {
        return;
      }
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic> || cuerpo['ok'] != true) {
        final detalle = cuerpo is Map ? cuerpo['detalle']?.toString() : null;
        await _cerrarAlertaVelocidad();
        _ponerVelocidad('${kmh.round()} km/h', detalle ?? 'No pude consultar el límite.');
        return;
      }
      final limite = LimiteCalle.fromJson(cuerpo);
      final exceso = superaLimite(
        kmh: kmh,
        limiteKmh: limite.limiteKmh,
        enRm: limite.enRm,
      );
      if (!limite.enRm) {
        await _cerrarAlertaVelocidad();
        _ponerVelocidad(
          '${kmh.round()} km/h',
          'Fuera de la Región Metropolitana. Acá no aviso.',
        );
        return;
      }
      if (limite.limiteKmh == null) {
        await _cerrarAlertaVelocidad();
        _ponerVelocidad(
          '${kmh.round()} km/h',
          limite.detalle.isEmpty ? 'No hay una calle cercana.' : limite.detalle,
        );
        return;
      }
      final calle = (limite.calle == null || limite.calle!.isEmpty) ? 'esta calle' : limite.calle!;
      final origen = limite.fuente == 'osm' ? 'según la calle' : 'límite legal';
      if (exceso) {
        final titulo = 'Superaste el límite';
        final mensaje =
            'Vas a ${kmh.round()} km/h y el límite en $calle es ${limite.limiteKmh} km/h.';
        final publicado = await publicarAlertaVelocidad(titulo: titulo, cuerpo: mensaje);
        if (!mounted || pedido != _pedidoVelocidad || !_vigilar) {
          return;
        }
        if (publicado) {
          _avisosSistema = true;
        }
        final aviso = publicado || _avisosSistema
            ? mensaje
            : '$mensaje Tocá la tarjeta para permitir el aviso del sistema.';
        _ponerVelocidad('${kmh.round()} km/h', aviso, exceso: true);
        return;
      }
      await _cerrarAlertaVelocidad();
      _ponerVelocidad(
        '${kmh.round()} km/h',
        'Límite ${limite.limiteKmh} km/h · $origen · $calle',
      );
    } catch (error) {
      if (!mounted || pedido != _pedidoVelocidad) {
        return;
      }
      _ponerVelocidad('${kmh.round()} km/h', 'No pude consultar el límite. $error');
    }
  }

  Widget _tarjetaVelocidad() {
    return TarjetaVelocidad(
      activa: _vigilar,
      exceso: _excesoVelocidad,
      texto: _textoVelocidad,
      detalle: _detalleVelocidad,
      onCambiar: _cambiarVigilancia,
      onTocar: _permitirAvisos,
    );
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

  Future<void> _cargarIndice({bool mundo = false}) async {
    final pedido = ++_pedidoIndice;
    double oeste = -180;
    double sur = -85;
    double este = 180;
    double norte = 85;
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
        if (!limites.infiniteBounds) {
          oeste = limites.southwest.coordinates.lng.toDouble();
          sur = limites.southwest.coordinates.lat.toDouble();
          este = limites.northeast.coordinates.lng.toDouble();
          norte = limites.northeast.coordinates.lat.toDouble();
        }
      } catch (error) {
        if (!mounted || pedido != _pedidoIndice) {
          return;
        }
        setState(() => _errorIndice = 'No pude leer la vista del mapa. $error');
        return;
      }
    }
    if (!mounted || pedido != _pedidoIndice) {
      return;
    }
    setState(() {
      _cargandoIndice = true;
      _errorIndice = null;
    });
    try {
      final uri = Uri.parse('$_apiBase/indice').replace(
        queryParameters: {
          'tipo_dia': _tipoDiaIndice,
          'franja_horaria': _franjaIndice,
          'oeste': oeste.toString(),
          'sur': sur.toString(),
          'este': este.toString(),
          'norte': norte.toString(),
          'limit': '4000',
        },
      );
      final respuesta = await http.get(uri).timeout(const Duration(seconds: 20));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      if (cuerpo['ok'] != true) {
        throw FormatException(cuerpo['detalle'] as String? ?? 'La API no pudo leer el indice.');
      }
      if (!mounted || pedido != _pedidoIndice) {
        return;
      }
      setState(() {
        _indiceTotal = (cuerpo['total'] as num?)?.toInt() ?? 0;
        _indiceDevueltos = (cuerpo['devueltos'] as num?)?.toInt() ?? 0;
        final geojson = cuerpo['geojson'];
        _indiceGeojson = geojson is Map<String, dynamic>
            ? jsonEncode(geojson)
            : '{"type":"FeatureCollection","features":[]}';
      });
      await _aplicarIndice(_indiceGeojson!);
    } catch (error) {
      if (!mounted || pedido != _pedidoIndice) {
        return;
      }
      setState(() => _errorIndice = 'No pude cargar el indice. $error');
    } finally {
      if (mounted && pedido == _pedidoIndice) {
        setState(() => _cargandoIndice = false);
      }
    }
  }

  Future<void> _cargarResumenIndice() async {
    setState(() {
      _errorResumenIndice = null;
    });
    try {
      final uri = Uri.parse('$_apiBase/indice/resumen').replace(
        queryParameters: {
          'tipo_dia': _tipoDiaIndice,
          'franja_horaria': _franjaIndice,
        },
      );
      final respuesta = await http.get(uri).timeout(const Duration(seconds: 12));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      if (cuerpo['ok'] != true) {
        throw FormatException(cuerpo['detalle'] as String? ?? 'La API no pudo resumir el indice.');
      }
      if (!mounted) {
        return;
      }
      setState(() => _resumenIndice = ResumenIndice.fromJson(cuerpo));
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _errorResumenIndice = 'No pude cargar resumen del indice. $error');
    }
  }

  Future<void> _cargarResumenZona(Map<String, Object?> propiedades) async {
    final lng = _leerDouble(propiedades['lng']);
    final lat = _leerDouble(propiedades['lat']);
    if (lng == null || lat == null) {
      return;
    }
    final pedido = ++_pedidoResumenZona;
    setState(() {
      _cargandoResumenZona = true;
      _errorResumenZona = null;
    });
    try {
      final radio = propiedades['radio']?.toString() ??
          (propiedades['agrupado'] == true ? '700' : '350');
      final uri = Uri.parse('$_apiBase/siniestros/zona/resumen').replace(
        queryParameters: {
          'lng': lng.toString(),
          'lat': lat.toString(),
          'radio_m': radio,
        },
      );
      final respuesta = await http.get(uri).timeout(const Duration(seconds: 12));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      if (cuerpo['ok'] != true) {
        throw FormatException(cuerpo['detalle'] as String? ?? 'La API no pudo resumir la zona.');
      }
      if (!mounted || pedido != _pedidoResumenZona) {
        return;
      }
      setState(() => _resumenZona = ResumenZona.fromJson(cuerpo));
    } catch (error) {
      if (!mounted || pedido != _pedidoResumenZona) {
        return;
      }
      setState(() => _errorResumenZona = 'No pude cargar resumen de zona. $error');
    } finally {
      if (mounted && pedido == _pedidoResumenZona) {
        setState(() => _cargandoResumenZona = false);
      }
    }
  }

  void _programarVista() {
    _reintentoVista?.cancel();
    _reintentoVista = Timer(const Duration(milliseconds: 350), () {
      if (_modoIndice) {
        _cargarIndice();
      } else {
        _cargarSiniestros();
      }
    });
  }

  Future<void> _asegurarCapas() {
    final mapa = _mapa;
    if (mapa == null || !_estiloListo) {
      return Future.value();
    }
    return _montaje ??= _montarCapas(mapa);
  }

  Future<void> _ponerRellenoBajoLasCalles(MapboxMap mapa) async {
    const rellenos = [
      'siniestros-relleno-bajo',
      'siniestros-relleno-medio',
      'siniestros-relleno-alto',
    ];
    for (final id in rellenos) {
      try {
        await mapa.moveStyleLayer(id, LayerPosition(below: 'tunnel-minor-case'));
      } catch (_) {}
    }
    const agua = [
      'waterway-shadow',
      'water-shadow',
      'waterway',
      'water',
      'water-depth',
    ];
    for (final id in agua) {
      try {
        await mapa.moveStyleLayer(id, LayerPosition(below: 'tunnel-minor-case'));
      } catch (_) {}
    }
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
    final fuenteIndice = GeoJsonSource(
      id: 'indice-tramos',
      data: '{"type":"FeatureCollection","features":[]}',
    );
    _fuente = fuente;
    _fuenteIndice = fuenteIndice;
    await mapa.addSource(fuente);
    await mapa.addSource(fuenteIndice);
    await mapa.addLayer(
      LineLayer(
        id: 'indice-tramos-lineas',
        sourceId: 'indice-tramos',
        lineOpacity: 0.85,
        lineColorExpression: const [
          'match',
          ['get', 'nivel_4'],
          'muy_alto',
          '#7F1D1D',
          'alto',
          '#B45309',
          'moderado',
          '#CA8A04',
          '#1F2937',
        ],
        lineWidthExpression: const [
          'interpolate',
          ['linear'],
          ['to-number', ['get', 'indice_0_1']],
          0,
          1.0,
          1,
          4.5,
        ],
      ),
    );
    await mapa.addLayer(
      FillLayer(
        id: 'siniestros-relleno-bajo',
        sourceId: 'siniestros',
        filter: const [
          '==',
          ['get', 'nivel_zona'],
          'bajo',
        ],
        fillColor: 0xFFD7E7DE,
        fillOpacity: 0.86,
      ),
    );
    await mapa.addLayer(
      FillLayer(
        id: 'siniestros-relleno-medio',
        sourceId: 'siniestros',
        filter: const [
          '==',
          ['get', 'nivel_zona'],
          'medio',
        ],
        fillColor: 0xFFE7D3A4,
        fillOpacity: 0.86,
      ),
    );
    await mapa.addLayer(
      FillLayer(
        id: 'siniestros-relleno-alto',
        sourceId: 'siniestros',
        filter: const [
          '==',
          ['get', 'nivel_zona'],
          'alto',
        ],
        fillColor: 0xFFE7B2A6,
        fillOpacity: 0.86,
      ),
    );
    await _ponerRellenoBajoLasCalles(mapa);
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'indice-tramos-lineas'),
        (feature, _) => _elegirIndice(feature.properties),
        radius: 16,
      ),
    );
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-relleno-bajo'),
        (feature, _) => _elegir(feature.properties),
        radius: 8,
      ),
    );
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-relleno-medio'),
        (feature, _) => _elegir(feature.properties),
        radius: 8,
      ),
    );
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-relleno-alto'),
        (feature, _) => _elegir(feature.properties),
        radius: 12,
      ),
    );
    final fuenteRutas = GeoJsonSource(
      id: 'rutas-riesgo',
      data: '{"type":"FeatureCollection","features":[]}',
    );
    _fuenteRutas = fuenteRutas;
    await mapa.addSource(fuenteRutas);
    await mapa.addLayer(
      LineLayer(
        id: 'rutas-riesgo-lineas',
        sourceId: 'rutas-riesgo',
        filter: const [
          '==',
          ['get', 'rol'],
          'tramo',
        ],
        lineCap: LineCap.ROUND,
        lineJoin: LineJoin.ROUND,
        lineColorExpression: const [
          'match',
          ['get', 'nivel'],
          'alto',
          '#D4533E',
          'medio',
          '#E39B2B',
          '#1B7F4E',
        ],
        lineWidthExpression: const [
          'case',
          ['==', ['to-number', ['get', 'seleccionada']], 1],
          7,
          3.5,
        ],
        lineOpacityExpression: const [
          'case',
          ['==', ['to-number', ['get', 'seleccionada']], 1],
          0.95,
          0.38,
        ],
        lineSortKeyExpression: const [
          'to-number',
          ['get', 'seleccionada'],
        ],
      ),
    );
    await mapa.addLayer(
      CircleLayer(
        id: 'rutas-origen',
        sourceId: 'rutas-riesgo',
        filter: const [
          '==',
          ['get', 'rol'],
          'origen',
        ],
        circleRadius: 7,
        circleColor: 0xFF0E6B57,
        circleStrokeWidth: 2,
        circleStrokeColor: 0xFFFFFFFF,
      ),
    );
    await mapa.addLayer(
      CircleLayer(
        id: 'rutas-destino',
        sourceId: 'rutas-riesgo',
        filter: const [
          '==',
          ['get', 'rol'],
          'destino',
        ],
        circleRadius: 7,
        circleColor: 0xFF163A3A,
        circleStrokeWidth: 2,
        circleStrokeColor: 0xFFFFFFFF,
      ),
    );
  }

  Future<void> _aplicarMarcas(String geojson) async {
    await _asegurarCapas();
    await _fuente?.updateGeoJSON(geojson);
    if (!_modoIndice) {
      await _fuenteIndice?.updateGeoJSON('{"type":"FeatureCollection","features":[]}');
    }
  }

  Future<void> _aplicarIndice(String geojson) async {
    await _asegurarCapas();
    await _fuenteIndice?.updateGeoJSON(geojson);
    if (_modoIndice) {
      await _fuente?.updateGeoJSON('{"type":"FeatureCollection","features":[]}');
    }
  }

  void _elegir(Map<String, Object?> propiedades) {
    if (!mounted) {
      return;
    }
    setState(() {
      _seleccionTitulo = propiedades['titulo']?.toString() ?? 'Siniestro';
      _seleccionDetalle = propiedades['detalle']?.toString() ?? '';
      _resumenZona = null;
      _errorResumenZona = null;
    });
    _cargarResumenZona(propiedades);
  }

  void _elegirIndice(Map<String, Object?> propiedades) {
    if (!mounted) {
      return;
    }
    final indice = propiedades['indice_0_100']?.toString() ?? '-';
    final nivel = propiedades['nivel_4']?.toString() ?? 'sin nivel';
    final clase = propiedades['clase_via_preliminar']?.toString() ?? 'sin clase';
    final siniestros = propiedades['siniestros_n']?.toString() ?? '0';
    setState(() {
      _seleccionTitulo = 'Indice $indice · $nivel';
      _seleccionDetalle = 'Clase $clase · siniestros $siniestros';
    });
  }

  OpcionRuta? get _opcionElegida {
    if (_opciones.isEmpty) {
      return null;
    }
    return _opciones[_seleccionRuta.clamp(0, _opciones.length - 1)];
  }

  void _alEscribirDestino(String texto) {
    setState(() {});
    _busquedaTimer?.cancel();
    _busquedaTimer = Timer(const Duration(milliseconds: 350), () {
      _buscarDestino(texto);
    });
  }

  Future<void> _buscarDestino(String texto) async {
    if (!tokenMapboxValido(accessToken) || texto.trim().length < 3) {
      if (mounted) {
        setState(() => _sugerencias = const []);
      }
      return;
    }
    try {
      final lugares = await buscarLugares(
        token: accessToken,
        consulta: texto,
        cercaLng: _origenNav?.lng ?? -70.65,
        cercaLat: _origenNav?.lat ?? -33.45,
      );
      if (!mounted || _destinoCtrl.text.trim() != texto.trim()) {
        return;
      }
      setState(() => _sugerencias = lugares);
    } catch (_) {
      if (mounted) {
        setState(() => _sugerencias = const []);
      }
    }
  }

  Future<void> _elegirDestino(Lugar lugar) async {
    _destinoCtrl.text = lugar.nombre;
    setState(() {
      _destinoNav = lugar;
      _sugerencias = const [];
      _navegando = false;
    });
    await _pedirOpciones();
  }

  void _cambiarPerfil(String perfil) {
    if (perfil == _perfilNav) {
      return;
    }
    setState(() => _perfilNav = perfil);
    if (_destinoNav != null) {
      _pedirOpciones();
    }
  }

  Future<void> _limpiarDestino() async {
    _destinoCtrl.clear();
    await _posicion?.cancel();
    if (!mounted) {
      return;
    }
    setState(() {
      _destinoNav = null;
      _sugerencias = const [];
      _opciones = const [];
      _navegando = false;
      _errorRuta = null;
      _pasoNav = 0;
      _seleccionRuta = 0;
    });
    await _fuenteRutas?.updateGeoJSON('{"type":"FeatureCollection","features":[]}');
  }

  Future<Lugar?> _ubicacionActual() async {
    try {
      final servicio = await geo.Geolocator.isLocationServiceEnabled();
      if (!servicio) {
        if (mounted) {
          setState(() {
            _errorRuta = 'Activá la ubicación del teléfono para salir desde donde estás.';
          });
        }
        return null;
      }
      var permiso = await geo.Geolocator.checkPermission();
      if (permiso == geo.LocationPermission.denied) {
        permiso = await geo.Geolocator.requestPermission();
      }
      if (permiso == geo.LocationPermission.denied ||
          permiso == geo.LocationPermission.deniedForever) {
        if (mounted) {
          setState(() {
            _errorRuta = 'Necesito permiso de ubicación para trazar la ruta.';
          });
        }
        return null;
      }
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.medium,
        ),
      );
      final lugar = Lugar(
        nombre: 'Tu ubicación',
        detalle: 'Ubicación del dispositivo',
        lng: pos.longitude,
        lat: pos.latitude,
        esAqui: true,
      );
      _origenNav = lugar;
      try {
        await _mapa?.location.updateSettings(
          LocationComponentSettings(enabled: true, pulsingEnabled: true),
        );
      } catch (_) {}
      return lugar;
    } catch (error) {
      if (mounted) {
        setState(() => _errorRuta = 'No pude leer la ubicación. $error');
      }
      return null;
    }
  }

  Future<void> _centrarEnMi() async {
    final lugar = await _ubicacionActual();
    if (lugar == null) {
      return;
    }
    await _volar(lugar.lng, lugar.lat, 15);
  }

  Future<void> _cambiarZoom(double delta) async {
    final mapa = _mapa;
    if (mapa == null) {
      return;
    }
    final camara = await mapa.getCameraState();
    final nuevo = (camara.zoom + delta).clamp(2.0, 20.0);
    await mapa.flyTo(
      CameraOptions(
        center: camara.center,
        zoom: nuevo,
        bearing: camara.bearing,
        pitch: camara.pitch,
      ),
      MapAnimationOptions(duration: 320),
    );
  }

  Future<void> _pedirOpciones() async {
    final destino = _destinoNav;
    if (destino == null) {
      return;
    }
    setState(() {
      _cargandoRuta = true;
      _errorRuta = null;
      _navegando = false;
    });
    final origen = await _ubicacionActual();
    if (origen == null) {
      if (mounted) {
        setState(() => _cargandoRuta = false);
      }
      return;
    }
    try {
      final uri = Uri.parse('$_apiBase/rutas/opciones').replace(
        queryParameters: {
          'origen_lng': origen.lng.toString(),
          'origen_lat': origen.lat.toString(),
          'destino_lng': destino.lng.toString(),
          'destino_lat': destino.lat.toString(),
          'perfil': _perfilNav,
        },
      );
      final respuesta = await http.get(uri).timeout(const Duration(seconds: 50));
      final cuerpo = jsonDecode(respuesta.body);
      final opciones = opcionesDesdeJson(cuerpo);
      if (!mounted) {
        return;
      }
      setState(() {
        _opciones = opciones;
        _seleccionRuta = 0;
        _pasoNav = 0;
        _origenNav = origen;
      });
      await _dibujarRutas();
      await _encuadrarRutas();
    } on FalloLugar catch (error) {
      if (mounted) {
        setState(() {
          _opciones = const [];
          _errorRuta = error.mensaje;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _opciones = const [];
          _errorRuta = 'No pude calcular las rutas. $error';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _cargandoRuta = false);
      }
    }
  }

  Future<void> _dibujarRutas() async {
    final elegida = _opcionElegida;
    if (_opciones.isEmpty || elegida == null) {
      return;
    }
    await _asegurarCapas();
    await _fuenteIndice?.updateGeoJSON('{"type":"FeatureCollection","features":[]}');
    await _fuente?.updateGeoJSON('{"type":"FeatureCollection","features":[]}');
    await _fuenteRutas?.updateGeoJSON(
      geojsonDeOpciones(
        _opciones,
        rolSeleccionado: elegida.rol,
        soloSeleccionada: _navegando,
      ),
    );
  }

  Future<void> _encuadrarRutas() async {
    final elegida = _opcionElegida;
    if (elegida == null || elegida.tramos.isEmpty) {
      return;
    }
    var oeste = 180.0;
    var este = -180.0;
    var sur = 90.0;
    var norte = -90.0;
    for (final tramo in elegida.tramos) {
      for (final par in tramo.coordenadas) {
        oeste = math.min(oeste, par[0]);
        este = math.max(este, par[0]);
        sur = math.min(sur, par[1]);
        norte = math.max(norte, par[1]);
      }
    }
    final ancho = (este - oeste).abs();
    final alto = (norte - sur).abs();
    final span = ancho > alto ? ancho : alto;
    final zoom = span < 0.01
        ? 15.0
        : span < 0.03
        ? 13.5
        : span < 0.08
        ? 12.0
        : span < 0.2
        ? 10.5
        : 9.0;
    await _volar((oeste + este) / 2, (sur + norte) / 2, zoom);
  }

  void _elegirOpcion(int indice) {
    setState(() {
      _seleccionRuta = indice;
      _pasoNav = 0;
    });
    _dibujarRutas();
    _encuadrarRutas();
  }

  Future<void> _iniciarRuta() async {
    setState(() {
      _navegando = true;
      _pasoNav = 0;
    });
    await _dibujarRutas();
    final origen = _origenNav;
    if (origen != null) {
      await _volar(origen.lng, origen.lat, 17.2);
    }
    await _seguirPosicion();
  }

  Future<void> _salirNavegacion() async {
    await _posicion?.cancel();
    _ultimaPosicionCamara = null;
    _ultimaCamaraNav = null;
    if (!mounted) {
      return;
    }
    setState(() => _navegando = false);
    await _dibujarRutas();
    await _encuadrarRutas();
  }

  Future<void> _seguirPosicion() async {
    await _posicion?.cancel();
    _ultimaPosicionCamara = null;
    _ultimaCamaraNav = null;
    _posicion = geo.Geolocator.getPositionStream(
      locationSettings: const geo.LocationSettings(
        accuracy: geo.LocationAccuracy.high,
        distanceFilter: 8,
      ),
    ).listen((pos) {
      if (!mounted || !_navegando) {
        return;
      }
      setState(() {
        _origenNav = Lugar(
          nombre: 'Tu ubicación',
          detalle: 'Ubicación del dispositivo',
          lng: pos.longitude,
          lat: pos.latitude,
          esAqui: true,
        );
      });
      _actualizarCamaraNavegacion(pos);
      _avanzarPaso(pos.longitude, pos.latitude);
    });
  }

  Future<void> _actualizarCamaraNavegacion(geo.Position posicion) async {
    final mapa = _mapa;
    if (!_navegando || mapa == null) {
      return;
    }
    final ahora = DateTime.now();
    if (_ultimaCamaraNav != null &&
        ahora.difference(_ultimaCamaraNav!).inMilliseconds < 550) {
      _ultimaPosicionCamara = posicion;
      return;
    }

    double? bearing = _rumboASiguientePaso(posicion.longitude, posicion.latitude);
    final anterior = _ultimaPosicionCamara;
    if (bearing == null && anterior != null) {
      bearing = _rumbo(
        anterior.longitude,
        anterior.latitude,
        posicion.longitude,
        posicion.latitude,
      );
    }
    _ultimaPosicionCamara = posicion;
    _ultimaCamaraNav = ahora;

    await mapa.flyTo(
      CameraOptions(
        center: Point(coordinates: Position(posicion.longitude, posicion.latitude)),
        zoom: 17.6,
        pitch: 68,
        bearing: bearing,
      ),
      MapAnimationOptions(duration: 520),
    );
  }

  double? _rumboASiguientePaso(double lng, double lat) {
    final elegida = _opcionElegida;
    if (elegida == null || elegida.pasos.isEmpty) {
      return null;
    }
    final indice = _pasoNav.clamp(0, elegida.pasos.length - 1);
    final paso = elegida.pasos[indice];
    if (paso.lng == null || paso.lat == null) {
      return null;
    }
    return _rumbo(lng, lat, paso.lng!, paso.lat!);
  }

  void _avanzarPaso(double lng, double lat) {
    final elegida = _opcionElegida;
    if (elegida == null || elegida.pasos.isEmpty) {
      return;
    }
    final indice = _pasoNav.clamp(0, elegida.pasos.length - 1);
    final paso = elegida.pasos[indice];
    if (paso.lng == null || paso.lat == null) {
      return;
    }
    final metros = distanciaMetros(lng, lat, paso.lng!, paso.lat!);
    if (metros < 35 && indice + 1 < elegida.pasos.length) {
      setState(() => _pasoNav = indice + 1);
    }
  }

  String _textoPaso(PasoNav paso) {
    final origen = _origenNav;
    if (origen != null && paso.lng != null && paso.lat != null) {
      return textoDistancia(
        distanciaMetros(origen.lng, origen.lat, paso.lng!, paso.lat!),
      );
    }
    return textoDistancia(paso.distanciaMetros);
  }

  String? _llegada() {
    final elegida = _opcionElegida;
    if (elegida == null) {
      return null;
    }
    final hora = DateTime.now().add(
      Duration(seconds: elegida.duracionSegundos.round()),
    );
    final minutos = hora.minute.toString().padLeft(2, '0');
    final horas = hora.hour.toString().padLeft(2, '0');
    return '$horas:$minutos';
  }

  Future<void> _volar(
    double lng,
    double lat,
    double zoom, {
    double bearing = 0,
    double pitch = 0,
  }) async {
    final mapa = _mapa;
    if (mapa == null) {
      return;
    }
    await mapa.flyTo(
      CameraOptions(
        center: Point(coordinates: Position(lng, lat)),
        zoom: zoom,
        bearing: bearing,
        pitch: pitch,
      ),
      MapAnimationOptions(duration: 1400),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('SIGIS')),
      body: tokenMapboxValido(accessToken) ? _conMapa() : _sinMapa(),
    );
  }

  Widget _sinMapa() {
    final texto = accessToken.isEmpty
        ? 'La API se puede probar igual. Para ver el mapa mundi, ejecutá la app con --dart-define=ACCESS_TOKEN y tu token público.'
        : 'El token de Mapbox parece de ejemplo o inválido. Reemplazá ACCESS_TOKEN por uno real (pk...) y relanza flutter run.';
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: _tarjeta(),
        ),
        if (widget.autocomprobar)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: _tarjetaVelocidad(),
          ),
        Expanded(
          child: _Aviso(
            titulo: 'Token de Mapbox no válido',
            texto: texto,
          ),
        ),
      ],
    );
  }

  Widget _conMapa() {
    final hayRuta = _opciones.isNotEmpty || _cargandoRuta || _errorRuta != null;
    final elegida = _opcionElegida;
    final paso = elegida == null || elegida.pasos.isEmpty
        ? null
        : elegida.pasos[_pasoNav.clamp(0, elegida.pasos.length - 1)];
    return Stack(
      children: [
        Positioned.fill(child: _mapaWidget()),
        if (_navegando && paso != null)
          Positioned(
            left: 12,
            right: 12,
            top: 12,
            child: BannerManiobra(paso: paso, distancia: _textoPaso(paso)),
          )
        else
          Positioned(
            left: 12,
            right: 12,
            top: 12,
            child: BarraBusqueda(
              controlador: _destinoCtrl,
              perfil: _perfilNav,
              origen: _origenNav == null ? null : 'Desde tu ubicación',
              sugerencias: _sugerencias,
              onCambio: _alEscribirDestino,
              onPerfil: _cambiarPerfil,
              onLimpiar: _limpiarDestino,
              onElegir: _elegirDestino,
            ),
          ),
        Positioned(
          right: 16,
          bottom: hayRuta ? 300 : 210,
          child: Column(
            children: [
              FloatingActionButton.small(
                heroTag: 'zoom-mas',
                backgroundColor: Colors.white,
                foregroundColor: colorSigis,
                onPressed: () => _cambiarZoom(0.9),
                child: const Icon(Icons.add),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'zoom-menos',
                backgroundColor: Colors.white,
                foregroundColor: colorSigis,
                onPressed: () => _cambiarZoom(-0.9),
                child: const Icon(Icons.remove),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'ubicacion',
                backgroundColor: Colors.white,
                foregroundColor: colorSigis,
                onPressed: _centrarEnMi,
                child: const Icon(Icons.my_location),
              ),
            ],
          ),
        ),
        if (hayRuta)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: HojaRuta(
              opciones: _opciones,
              seleccion: _seleccionRuta,
              navegando: _navegando,
              cargando: _cargandoRuta,
              error: _errorRuta,
              llegada: _llegada(),
              onElegir: _elegirOpcion,
              onIniciar: _iniciarRuta,
              onSalir: _salirNavegacion,
            ),
          )
        else
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: _barraMarcas(),
          ),
        if (hayRuta && !_modoIndice)
          Positioned(
            left: 12,
            right: 12,
            bottom: 220,
            child: _panelZonaCompacto(),
          ),
        if (widget.autocomprobar)
          Positioned(
            left: 12,
            right: 12,
            top: _navegando ? 108 : 158,
            child: _tarjetaVelocidad(),
          ),
      ],
    );
  }

  Widget _panelZonaCompacto() {
    final resumenZona = _resumenZona;
    final theme = Theme.of(context);
    return Material(
      elevation: 3,
      borderRadius: BorderRadius.circular(14),
      color: const Color(0xFFF2F7F5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Row(
              children: [
                Icon(Icons.info_outline, size: 16, color: colorSigis),
                SizedBox(width: 6),
                Text('Panel de zona', style: TextStyle(fontWeight: FontWeight.w700)),
              ],
            ),
            const SizedBox(height: 6),
            if (_cargandoResumenZona)
              const Text('Consultando información de la zona...')
            else if (_errorResumenZona != null)
              Text(_errorResumenZona!, style: theme.textTheme.bodySmall)
            else if (resumenZona == null)
              Text(
                'Toca un recuadro del mapa para ver frecuencia, tipo, causa y horarios de mayor riesgo.',
                style: theme.textTheme.bodySmall,
              )
            else
              Text(
                'Frecuencia ${_miles(resumenZona.frecuencia)} · '
                '${resumenZona.tipoPredominante} · '
                'Causa ${resumenZona.causaPrincipal}',
                style: theme.textTheme.bodySmall,
              ),
          ],
        ),
      ),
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
        _centrarInicioInteligente();
        if (_modoIndice) {
          final geojsonIndice = _indiceGeojson;
          if (geojsonIndice != null) {
            _aplicarIndice(geojsonIndice);
          } else {
            _asegurarCapas();
          }
        } else {
          final geojson = _marcas?.geojson;
          if (geojson != null) {
            _aplicarMarcas(geojson);
          } else {
            _asegurarCapas();
          }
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
        _cargarIndice();
        _cargarResumenIndice();
      },
    );
  }

  Widget _barraMarcas() {
    final marcas = _marcas;
    final resumenIndice = _resumenIndice;
    final resumenZona = _resumenZona;
    final scheme = Theme.of(context).colorScheme;
    final texto = _modoIndice
      ? (_errorIndice ??
        (_indiceTotal == null
          ? 'Cargando riesgo de tramos...'
          : '${_miles(_indiceTotal!)} tramos en ventana. ${_miles(_indiceDevueltos ?? 0)} tramos consultados en esta vista.'))
      : (_errorMarcas ??
        (marcas == null
          ? 'Cargando siniestros cercanos...'
          : marcas.agrupados
          ? '${_miles(marcas.total)} siniestros en la base. ${_miles(marcas.devueltos)} zonas visibles en esta área.'
          : '${_miles(marcas.devueltos)} siniestros marcados en esta vista.'));
    final ayuda = _modoIndice
      ? 'Estás viendo riesgo por tramos y horario.'
      : (marcas == null
          ? null
          : marcas.agrupados
          ? 'Cada cuadra está pintada hasta las calles. Rosa es Alto, beige es Medio y verde claro no tiene siniestros. El agua y las calles quedan libres.'
          : 'Cada cuadra está pintada hasta las calles. Rosa es Alto, beige es Medio y verde claro no tiene siniestros.');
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
                if ((_modoIndice && _cargandoIndice) || (!_modoIndice && _cargandoMarcas))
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
            if (!_modoIndice) ...[
              const SizedBox(height: 6),
              const Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _MuestraZona(color: Color(0xFFE7B2A6), texto: 'Alto · con fallecidos'),
                  _MuestraZona(color: Color(0xFFE7D3A4), texto: 'Medio · solo lesionados'),
                  _MuestraZona(color: Color(0xFFD7E7DE), texto: 'Sin siniestros'),
                ],
              ),
            ],
            if (_modoIndice && resumenIndice != null) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  Chip(label: Text('Prom ${(resumenIndice.promedio * 100).toStringAsFixed(1)}')),
                  Chip(label: Text('Max ${(resumenIndice.maximo * 100).toStringAsFixed(1)}')),
                  Chip(label: Text('Muy alto ${_miles(resumenIndice.muyAlto)}')),
                  Chip(label: Text('Alto ${_miles(resumenIndice.alto)}')),
                ],
              ),
            ],
            if (_modoIndice && _errorResumenIndice != null) ...[
              const SizedBox(height: 4),
              Text(_errorResumenIndice!, style: Theme.of(context).textTheme.bodySmall),
            ],
            if (!_modoIndice) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F7F5),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFD8E5DF)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.info_outline, size: 16, color: colorSigis),
                        SizedBox(width: 6),
                        Text(
                          'Panel de zona',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (_cargandoResumenZona)
                      const Row(
                        children: [
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 8),
                          Expanded(child: Text('Consultando información de la zona...')),
                        ],
                      )
                    else if (_errorResumenZona != null)
                      Text(
                        _errorResumenZona!,
                        style: Theme.of(context).textTheme.bodySmall,
                      )
                    else if (resumenZona == null)
                      Text(
                        'Toca un recuadro para ver un resumen claro: frecuencia, tipo predominante, causa principal y horarios de mayor riesgo.',
                        style: Theme.of(context).textTheme.bodySmall,
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_seleccionTitulo != null)
                            Text(
                              'Zona seleccionada: ${_seleccionTitulo!}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          const SizedBox(height: 4),
                          Text('Frecuencia: ${_miles(resumenZona.frecuencia)} siniestros cercanos'),
                          Text('Tipo predominante: ${resumenZona.tipoPredominante}'),
                          Text('Causa principal: ${resumenZona.causaPrincipal}'),
                          Text(
                            resumenZona.horariosMayorRiesgo.isEmpty
                                ? 'Horarios de mayor riesgo: sin datos disponibles.'
                                : 'Horarios de mayor riesgo: ${resumenZona.horariosMayorRiesgo.join(', ')}',
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ] else if (_seleccionTitulo != null) ...[
              const SizedBox(height: 8),
              Text(_seleccionTitulo!, style: Theme.of(context).textTheme.titleSmall),
              if (_seleccionDetalle != null && _seleccionDetalle!.isNotEmpty)
                Text(_seleccionDetalle!),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilterChip(
                  label: Text(_modoIndice ? 'Modo indice' : 'Modo siniestros'),
                  selected: _modoIndice,
                  onSelected: (activo) {
                    setState(() {
                      _modoIndice = activo;
                    });
                    if (activo) {
                      _cargarIndice();
                      _cargarResumenIndice();
                    } else {
                      _cargarSiniestros();
                    }
                  },
                ),
                if (_modoIndice)
                  ChoiceChip(
                    label: Text(_tipoDiaIndice == 'laboral' ? 'Laboral' : 'Fin semana'),
                    selected: true,
                    onSelected: (_) {
                      setState(() {
                        _tipoDiaIndice = _tipoDiaIndice == 'laboral' ? 'fin_semana' : 'laboral';
                      });
                      _cargarIndice();
                      _cargarResumenIndice();
                    },
                  ),
                if (_modoIndice)
                  PopupMenuButton<String>(
                    initialValue: _franjaIndice,
                    onSelected: (valor) {
                      setState(() {
                        _franjaIndice = valor;
                      });
                      _cargarIndice();
                      _cargarResumenIndice();
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(value: '06_11', child: Text('Franja 06_11 (manana)')),
                      PopupMenuItem(value: '12_17', child: Text('Franja 12_17 (tarde)')),
                      PopupMenuItem(value: '18_21', child: Text('Franja 18_21 (noche)')),
                      PopupMenuItem(value: '22_05', child: Text('Franja 22_05 (madrugada)')),
                    ],
                    child: Chip(label: Text('Franja $_franjaIndice')),
                  ),
                OutlinedButton(
                  onPressed: () => _volar(0, 15, 1.1),
                  child: const Text('Mapa mundi'),
                ),
                FilledButton(
                  onPressed: () => _volar(-70.67, -33.45, 10.2),
                  child: Text(_modoIndice ? 'Ver RM' : 'Ver siniestros'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

double _rumbo(double lng1, double lat1, double lng2, double lat2) {
  final phi1 = lat1 * math.pi / 180;
  final phi2 = lat2 * math.pi / 180;
  final dlng = (lng2 - lng1) * math.pi / 180;
  final y = math.sin(dlng) * math.cos(phi2);
  final x =
      math.cos(phi1) * math.sin(phi2) - math.sin(phi1) * math.cos(phi2) * math.cos(dlng);
  var grados = math.atan2(y, x) * 180 / math.pi;
  grados = (grados + 360) % 360;
  return grados;
}

double? _leerDouble(Object? valor) {
  if (valor is num) {
    return valor.toDouble();
  }
  if (valor is String) {
    return double.tryParse(valor);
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

class _MuestraZona extends StatelessWidget {
  const _MuestraZona({required this.color, required this.texto});

  final Color color;
  final String texto;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F5F0),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFE4E0D8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 18,
            height: 12,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 6),
          Text(texto, style: const TextStyle(fontSize: 12)),
        ],
      ),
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
