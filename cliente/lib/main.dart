import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:http/http.dart' as http;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart' hide Size;
import 'package:sigis/navegacion.dart';
import 'package:sigis/notificacion_riesgo.dart';
import 'package:sigis/notificacion_velocidad.dart';
import 'package:sigis/rutas.dart';
import 'package:sigis/velocidad.dart';
import 'package:sigis/voz_navegacion.dart';

const _apiBaseDefinida = String.fromEnvironment('API_BASE');
const accessToken = String.fromEnvironment('ACCESS_TOKEN');

/// Dos encuadres son el mismo si el mapa no se corrió más que unos metros.
bool mismaVistaMapa({
  required double oeste,
  required double sur,
  required double este,
  required double norte,
  required double zoom,
  double? oestePrevio,
  double? surPrevio,
  double? estePrevio,
  double? nortePrevio,
  double? zoomPrevio,
}) {
  if (oestePrevio == null ||
      surPrevio == null ||
      estePrevio == null ||
      nortePrevio == null ||
      zoomPrevio == null) {
    return false;
  }
  // ~13 m. Una cuadra de la ciudad queda por encima de este umbral.
  const tol = 0.00012;
  return (oeste - oestePrevio).abs() < tol &&
      (sur - surPrevio).abs() < tol &&
      (este - estePrevio).abs() < tol &&
      (norte - nortePrevio).abs() < tol &&
      (zoom - zoomPrevio).abs() < 0.05;
}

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

const _apiPorCable = 'http://127.0.0.1:8000';

/// Cuánto se espera la ubicación antes de usar la última conocida.
const esperaMaximaUbicacion = Duration(seconds: 10);

/// Respaldo cuando el GPS no responde a tiempo: primero la posición que llegó
/// durante la navegación, después el último origen tomado del GPS.
Lugar? ultimaUbicacionConocida({geo.Position? viva, Lugar? origenGps}) {
  if (viva != null) {
    return Lugar(
      nombre: 'Tu ubicación',
      detalle: 'Última ubicación conocida',
      lng: viva.longitude,
      lat: viva.latitude,
      esAqui: true,
    );
  }
  if (origenGps != null && origenGps.esAqui) {
    return origenGps;
  }
  return null;
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (tokenMapboxValido(accessToken)) {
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
    this.aviso,
  });

  final int total;
  final int enVista;
  final int devueltos;
  final bool agrupados;
  final bool recorte;
  final String geojson;
  final String? aviso;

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
      aviso: json['aviso'] as String?,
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
      throw const FormatException(
        'La API no devolvió base de resumen del indice.',
      );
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
    this.alcance = 'radio',
    this.radioMetros,
    this.anioDesde,
    this.anioHasta,
  });

  final int frecuencia;
  final String tipoPredominante;
  final String causaPrincipal;
  final List<String> horariosMayorRiesgo;

  /// 'cuadra' si resume la cuadra tocada; 'radio' si es un círculo.
  final String alcance;
  final int? radioMetros;
  final int? anioDesde;
  final int? anioHasta;

  String get textoFrecuencia => textoFrecuenciaZona(
    frecuencia: frecuencia,
    alcance: alcance,
    radioMetros: radioMetros,
    anioDesde: anioDesde,
    anioHasta: anioHasta,
  );

  /// Versión corta para el panel dentro de la hoja de ruta.
  List<String> get lineasCortas => [
    textoFrecuencia,
    if (frecuencia > 0) ...[
      'Tipo más frecuente: $tipoPredominante',
      'Causa principal: $causaPrincipal',
      if (horariosMayorRiesgo.isNotEmpty)
        'Horario con más siniestros: ${horariosMayorRiesgo.first}',
    ],
  ];

  factory ResumenZona.fromJson(Map<String, dynamic> json) {
    final horariosRaw = json['horarios_mayor_riesgo'];
    final horarios = <String>[];
    if (horariosRaw is List) {
      for (final item in horariosRaw) {
        if (item is Map<String, dynamic>) {
          final franja = item['franja']?.toString() ?? '';
          if (franja.isNotEmpty) {
            horarios.add(textoHorarioZona(franja));
          }
        }
      }
    }
    return ResumenZona(
      frecuencia: (json['frecuencia'] as num?)?.toInt() ?? 0,
      tipoPredominante: json['tipo_predominante']?.toString() ?? 'Sin tipo',
      causaPrincipal: json['causa_principal']?.toString() ?? 'Sin causa',
      horariosMayorRiesgo: horarios,
      alcance: json['alcance']?.toString() ?? 'radio',
      radioMetros: ((json['filtros'] as Map?)?['radio_m'] as num?)?.toInt(),
      anioDesde: (json['anio_desde'] as num?)?.toInt(),
      anioHasta: (json['anio_hasta'] as num?)?.toInt(),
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
          seedColor: const Color(0xFF0E6B57),
          primary: const Color(0xFF0E6B57),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFF4F7F4),
        // Letra mínima más grande: en el piloto un adulto mayor tuvo que
        // acercar el teléfono para leer el panel. El tamaño de letra que la
        // persona elige en el sistema se sigue respetando encima de esto.
        textTheme: const TextTheme(
          bodySmall: TextStyle(fontSize: 14),
          labelSmall: TextStyle(fontSize: 13),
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

class _ConexionPageState extends State<ConexionPage>
    with WidgetsBindingObserver {
  static final CameraViewportState _vistaMundo = CameraViewportState(
    center: Point(coordinates: Position(-70.65, -33.45)),
    zoom: 15.5,
  );

  String _apiBase = resolverApiBase();
  Future<void>? _eleccionRed;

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
  // Tipo de siniestro predominante para filtrar la capa; null = todos.
  String? _tipoIndice;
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
  int _vistaEpoch = 0;
  int _epochPintado = -1;
  double? _oesteVisto;
  double? _surVisto;
  double? _esteVisto;
  double? _norteVisto;
  double? _zoomVisto;
  double? _camLng;
  double? _camLat;
  double? _camZoom;
  double? _camBearing;
  double? _camPitch;
  Timer? _reintentoVista;
  final TextEditingController _destinoCtrl = TextEditingController();
  final TextEditingController _origenCtrl = TextEditingController();
  final GlobalKey _barraSuperiorKey = GlobalKey();
  final GlobalKey _mapaKey = GlobalKey();
  final GlobalKey _panelInferiorKey = GlobalKey();
  double _margenBrujula = -1;
  double _abajoControles = 96;
  bool _panelZonaCerrado = false;

  /// Tramo de riesgo medio o alto por el que se pasó al navegar. Mientras no se
  /// toque una cuadra, el panel de zona muestra este tramo.
  TramoRecorrido? _tramoPanel;

  /// Para qué día y franja calculó el servidor el riesgo de las rutas.
  String? _ventanaRuta;
  bool _tramoPanelDentro = false;
  Timer? _busquedaTimer;
  StreamSubscription<geo.Position>? _posicion;
  List<Lugar> _sugerencias = const [];
  List<OpcionRuta> _opciones = const [];
  Lugar? _origenNav;
  Lugar? _origenManual;
  String _etiquetaGps = '';
  bool _silencioCampo = false;
  bool _buscandoOrigen = false;
  geo.Position? _posicionViva;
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
  final bool _vigilar = true;
  bool _panelInferiorAbierto = true;
  bool _excesoVelocidad = false;
  bool _avisosSistema = false;

  /// Aviso de velocidad visible dentro de la app. En el piloto la notificación
  /// del sistema aparecía arriba y se iba sin que la vieran.
  String? _avisoVelocidad;
  MuestraGps? _muestraPrevia;
  StreamSubscription<geo.Position>? _vigilanciaSub;
  int _pedidoVelocidad = 0;
  final VozNavegacion _voz = VozNavegacion();
  bool _vozActiva = true;
  bool _recalculando = false;
  int _lecturasFueraRuta = 0;
  DateTime? _ultimoRecalculo;
  AlertaZonaRiesgo? _alertaRiesgoVista;
  // Zonas ya avisadas en esta ruta: un solo aviso por zona (PR11 del piloto).
  final Set<int> _zonasRiesgoAvisadas = {};
  int _pasoAnunciado = -1;
  final Set<String> _avisosProximidadPaso = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ocultarBotonesNavegacion();
    if (widget.autocomprobar) {
      _comprobar();
      _cargarResumenIndice();
      _iniciarVigilancia();
    }
  }

  Future<void> _elegirApi() {
    return _eleccionRed ??= _elegirApiAhora();
  }

  Future<bool> _apiResponde(String base) async {
    try {
      final respuesta = await http
          .get(Uri.parse('$base/salud'))
          .timeout(const Duration(seconds: 2));
      return respuesta.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Si el celular está en datos y no llega a la IP de la laptop, usa el
  /// túnel USB (adb reverse) en 127.0.0.1.
  Future<void> _elegirApiAhora() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    if (await _apiResponde(_apiBase)) {
      return;
    }
    if (_apiBase == _apiPorCable || !await _apiResponde(_apiPorCable)) {
      return;
    }
    _apiBase = _apiPorCable;
    if (mounted) {
      setState(() {});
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
        final permitido =
            permiso == geo.LocationPermission.whileInUse ||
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

    try {
      posicion ??= await geo.Geolocator.getLastKnownPosition().timeout(
        const Duration(seconds: 2),
        onTimeout: () => null,
      );
    } catch (_) {
      posicion = null;
    }
    if (posicion != null) {
      final marca = posicion.timestamp;
      if (marca != null &&
          DateTime.now().difference(marca) > const Duration(hours: 24)) {
        posicion = null;
      }
    }

    if (posicion != null) {
      await _aplicarGps(
        Lugar(
          nombre: nombre,
          detalle: detalle,
          lng: posicion.longitude,
          lat: posicion.latitude,
          esAqui: true,
        ),
        reconocer: true,
      );
      await _volar(posicion.longitude, posicion.latitude, 15.5);
      _cargarSiniestros();
      return;
    }

    await _volar(-70.65, -33.45, 15.5);
    _cargarSiniestros();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _mostrarBotonesNavegacion();
    _reintentoVista?.cancel();
    _busquedaTimer?.cancel();
    _posicion?.cancel();
    _vigilanciaSub?.cancel();
    _voz.dispose();
    _destinoCtrl.dispose();
    _origenCtrl.dispose();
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
          notificationText: 'Revisa una vez por minuto si vas sobre el límite en la Región Metropolitana.',
          notificationChannelName: 'Vigilancia de velocidad',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      // iOS no tiene servicio en primer plano: sigue en segundo plano gracias
      // a UIBackgroundModes=location (Info.plist) y muestra el indicador azul.
      // No hay intervalo fijo; calcularVelocidadMinuto ya espera el minuto.
      return geo.AppleSettings(
        accuracy: geo.LocationAccuracy.high,
        distanceFilter: 0,
        activityType: geo.ActivityType.automotiveNavigation,
        pauseLocationUpdatesAutomatically: false,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
      );
    }
    return const geo.LocationSettings(
      accuracy: geo.LocationAccuracy.high,
      distanceFilter: 0,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _ocultarBotonesNavegacion();
      case AppLifecycleState.inactive:
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _mostrarBotonesNavegacion();
    }
  }

  void _ocultarBotonesNavegacion() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _mostrarBotonesNavegacion() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  void _registrarExceso(bool exceso) {
    _excesoVelocidad = exceso;
    if (!exceso && _avisoVelocidad != null && mounted) {
      setState(() => _avisoVelocidad = null);
    }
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
      final concedido = await pedirPermisoAviso();
      if (mounted) {
        setState(() => _avisosSistema = concedido);
      }
      final servicio = await geo.Geolocator.isLocationServiceEnabled();
      if (!servicio) {
        _registrarExceso(false);
        return;
      }
      var permiso = await geo.Geolocator.checkPermission();
      if (permiso == geo.LocationPermission.denied) {
        permiso = await geo.Geolocator.requestPermission();
      }
      final permitido =
          permiso == geo.LocationPermission.whileInUse ||
          permiso == geo.LocationPermission.always;
      if (!permitido) {
        _registrarExceso(false);
        return;
      }
      _muestraPrevia = null;
      _registrarExceso(false);
      _vigilanciaSub =
          geo.Geolocator.getPositionStream(
            locationSettings: _ajustesVigilancia(),
          ).listen(
            _alGpsVigilancia,
            onError: (Object _) {
              _registrarExceso(false);
            },
          );
    } catch (_) {
      _registrarExceso(false);
    }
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
      _registrarExceso(false);
      return;
    }
    _consultarLimite(actual, calculo);
  }

  Future<void> _consultarLimite(
    MuestraGps muestra,
    CalculoVelocidad calculo,
  ) async {
    await _elegirApi();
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
      final uri = Uri.parse('$_apiBase/velocidad/limite')
          .replace(queryParameters: parametros);
      final respuesta = await http.get(uri).timeout(const Duration(seconds: 8));
      if (!mounted || pedido != _pedidoVelocidad || !_vigilar) {
        return;
      }
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic> || cuerpo['ok'] != true) {
        await _cerrarAlertaVelocidad();
        _registrarExceso(false);
        return;
      }
      final limite = LimiteCalle.fromJson(cuerpo);
      final exceso = superaLimite(
        kmh: kmh,
        limiteKmh: limite.limiteKmh,
        enRm: limite.enRm,
      );
      if (!limite.enRm || limite.limiteKmh == null) {
        await _cerrarAlertaVelocidad();
        _registrarExceso(false);
        return;
      }
      final calle = (limite.calle == null || limite.calle!.isEmpty)
          ? 'esta calle'
          : limite.calle!;
      if (exceso) {
        final mensaje = mensajeAlertaVelocidad(
          kmh.round(),
          calle,
          limite.limiteKmh!,
        );
        final yaAvisado = _excesoVelocidad;
        setState(() => _avisoVelocidad = mensaje);
        final publicado = await publicarAlertaVelocidad(
          titulo: tituloAlertaVelocidad,
          cuerpo: mensaje,
        );
        if (!mounted || pedido != _pedidoVelocidad || !_vigilar) {
          return;
        }
        if (publicado) {
          _avisosSistema = true;
        }
        _registrarExceso(true);
        // Por voz solo al pasar el límite, no en cada minuto que siga sobre él.
        if (!yaAvisado && _navegando) {
          await _voz.decir(
            '$tituloAlertaVelocidad. $mensaje',
            forzar: true,
            aviso: true,
          );
        }
        return;
      }
      await _cerrarAlertaVelocidad();
      _registrarExceso(false);
    } catch (_) {
      if (!mounted || pedido != _pedidoVelocidad) {
        return;
      }
      _registrarExceso(false);
    }
  }

  Future<void> _comprobar() async {
    await _elegirApi();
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
    double oeste = -180;
    double sur = -85;
    double este = 180;
    double norte = 85;
    var zoom = 1.1;
    final mapa = _mapa;
    final epochLectura = _vistaEpoch;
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
        if (!mounted || epochLectura != _vistaEpoch) {
          return;
        }
        setState(() => _errorMarcas = 'No pude leer la vista del mapa. $error');
        return;
      }
    }
    if (!mounted || epochLectura != _vistaEpoch) {
      return;
    }
    if (!mundo &&
        _marcas != null &&
        mismaVistaMapa(
          oeste: oeste,
          sur: sur,
          este: este,
          norte: norte,
          zoom: zoom,
          oestePrevio: _oesteVisto,
          surPrevio: _surVisto,
          estePrevio: _esteVisto,
          nortePrevio: _norteVisto,
          zoomPrevio: _zoomVisto,
        )) {
      _epochPintado = _vistaEpoch;
      return;
    }
    final pedido = ++_pedidoMarcas;
    final epoch = _vistaEpoch;
    await _elegirApi();
    if (!mounted || pedido != _pedidoMarcas || epoch != _vistaEpoch) {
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
      if (!mounted || pedido != _pedidoMarcas || epoch != _vistaEpoch) {
        return;
      }
      setState(() => _marcas = marcas);
      await _aplicarMarcas(marcas.geojson);
      if (!mounted || pedido != _pedidoMarcas || epoch != _vistaEpoch) {
        return;
      }
      _oesteVisto = oeste;
      _surVisto = sur;
      _esteVisto = este;
      _norteVisto = norte;
      _zoomVisto = zoom;
      _epochPintado = epoch;
    } on TimeoutException {
      if (!mounted || pedido != _pedidoMarcas || epoch != _vistaEpoch) {
        return;
      }
      setState(
        () => _errorMarcas = 'La consulta tardó demasiado. Acercá el mapa para pintar las cuadras.',
      );
    } catch (error) {
      if (!mounted || pedido != _pedidoMarcas || epoch != _vistaEpoch) {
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
    final epoch = _vistaEpoch;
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
        if (!mounted || pedido != _pedidoIndice || epoch != _vistaEpoch) {
          return;
        }
        setState(() => _errorIndice = 'No pude leer la vista del mapa. $error');
        return;
      }
    }
    if (!mounted || pedido != _pedidoIndice || epoch != _vistaEpoch) {
      return;
    }
    await _elegirApi();
    if (!mounted || pedido != _pedidoIndice || epoch != _vistaEpoch) {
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
          'tipo': ?_tipoIndice,
          'oeste': oeste.toString(),
          'sur': sur.toString(),
          'este': este.toString(),
          'norte': norte.toString(),
          'limit': '4000',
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
          cuerpo['detalle'] as String? ?? 'La API no pudo leer el indice.',
        );
      }
      if (!mounted || pedido != _pedidoIndice || epoch != _vistaEpoch) {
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
      if (!mounted || pedido != _pedidoIndice || epoch != _vistaEpoch) {
        return;
      }
      _epochPintado = epoch;
    } on TimeoutException {
      if (!mounted || pedido != _pedidoIndice || epoch != _vistaEpoch) {
        return;
      }
      setState(() => _errorIndice = 'La consulta del índice tardó demasiado.');
    } catch (error) {
      if (!mounted || pedido != _pedidoIndice || epoch != _vistaEpoch) {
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
    await _elegirApi();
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
      final respuesta = await http
          .get(uri)
          .timeout(const Duration(seconds: 12));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      if (cuerpo['ok'] != true) {
        throw FormatException(
          cuerpo['detalle'] as String? ?? 'La API no pudo resumir el indice.',
        );
      }
      if (!mounted) {
        return;
      }
      setState(() => _resumenIndice = ResumenIndice.fromJson(cuerpo));
    } on TimeoutException {
      if (!mounted) {
        return;
      }
      setState(
        () => _errorResumenIndice = 'El resumen del índice tardó demasiado.',
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(
        () => _errorResumenIndice = 'No pude cargar resumen del indice. $error',
      );
    }
  }

  Future<void> _cargarResumenZona(Map<String, Object?> propiedades) async {
    final lng = _leerDouble(propiedades['lng']);
    final lat = _leerDouble(propiedades['lat']);
    if (lng == null || lat == null) {
      return;
    }
    await _elegirApi();
    final pedido = ++_pedidoResumenZona;
    setState(() {
      _cargandoResumenZona = true;
      _errorResumenZona = null;
    });
    try {
      final radio =
          propiedades['radio']?.toString() ??
          (propiedades['agrupado'] == true ? '700' : '350');
      // Con la cuadra, el servidor cuenta los mismos siniestros que su título;
      // el radio queda solo para lo que no es una cuadra.
      final cuadraId = _leerDouble(propiedades['cuadra_id'])?.round();
      final uri = Uri.parse('$_apiBase/siniestros/zona/resumen').replace(
        queryParameters: {
          'lng': lng.toString(),
          'lat': lat.toString(),
          'radio_m': radio,
          'cuadra_id': ?cuadraId?.toString(),
        },
      );
      final respuesta = await http
          .get(uri)
          .timeout(const Duration(seconds: 12));
      final cuerpo = jsonDecode(respuesta.body);
      if (cuerpo is! Map<String, dynamic>) {
        throw const FormatException('La API no devolvió un objeto JSON.');
      }
      if (cuerpo['ok'] != true) {
        throw FormatException(
          cuerpo['detalle'] as String? ?? 'La API no pudo resumir la zona.',
        );
      }
      if (!mounted || pedido != _pedidoResumenZona) {
        return;
      }
      setState(() => _resumenZona = ResumenZona.fromJson(cuerpo));
    } catch (error) {
      if (!mounted || pedido != _pedidoResumenZona) {
        return;
      }
      setState(
        () => _errorResumenZona = 'No pude cargar resumen de zona. $error',
      );
    } finally {
      if (mounted && pedido == _pedidoResumenZona) {
        setState(() => _cargandoResumenZona = false);
      }
    }
  }

  void _olvidarVista() {
    _oesteVisto = null;
    _surVisto = null;
    _esteVisto = null;
    _norteVisto = null;
    _zoomVisto = null;
    _epochPintado = -1;
  }

  /// Cada movimiento reinicia la espera. Si el mapa queda quieto más de un
  /// segundo, se vuelven a pintar las cuadras enfocadas y se dejan así hasta
  /// el próximo movimiento.
  void _alMoverCamara(CameraChangedEventData evento) {
    final camara = evento.cameraState;
    final lng = camara.center.coordinates.lng.toDouble();
    final lat = camara.center.coordinates.lat.toDouble();
    final zoom = camara.zoom;
    final bearing = camara.bearing;
    final pitch = camara.pitch;
    final previo = _camLng;
    if (previo != null &&
        _camLat != null &&
        _camZoom != null &&
        _camBearing != null &&
        _camPitch != null &&
        (lng - previo).abs() < 0.00002 &&
        (lat - _camLat!).abs() < 0.00002 &&
        (zoom - _camZoom!).abs() < 0.01 &&
        (bearing - _camBearing!).abs() < 0.4 &&
        (pitch - _camPitch!).abs() < 0.4) {
      return;
    }
    _camLng = lng;
    _camLat = lat;
    _camZoom = zoom;
    _camBearing = bearing;
    _camPitch = pitch;
    _vistaEpoch++;
    _programarVista();
  }

  void _alQuedarQuieto() {
    if (_vistaEpoch == _epochPintado) {
      return;
    }
    _programarVista(reiniciar: false);
  }

  void _programarVista({bool reiniciar = true}) {
    if (!reiniciar && (_reintentoVista?.isActive ?? false)) {
      return;
    }
    _reintentoVista?.cancel();
    final epoch = _vistaEpoch;
    _reintentoVista = Timer(const Duration(seconds: 1), () {
      if (!mounted || epoch != _vistaEpoch) {
        return;
      }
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
      'siniestros-achurado',
    ];
    for (final id in rellenos) {
      try {
        await mapa.moveStyleLayer(
          id,
          LayerPosition(below: 'tunnel-minor-case'),
        );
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
        await mapa.moveStyleLayer(
          id,
          LayerPosition(below: 'tunnel-minor-case'),
        );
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
    await mapa.addImage(
      'sigis-achurado-rojo',
      2,
      StyleImage.rgba(width: 64, height: 64, pixels: _achuradoRojo()),
    );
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
          [
            'to-number',
            ['get', 'indice_0_1'],
          ],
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
    await mapa.addLayer(
      FillLayer(
        id: 'siniestros-achurado',
        sourceId: 'siniestros',
        filter: const [
          '==',
          ['get', 'achurado'],
          true,
        ],
        fillPattern: 'sigis-achurado-rojo',
        fillOpacity: 1,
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
    mapa.addInteraction(
      TapInteraction(
        FeaturesetDescriptor(layerId: 'siniestros-achurado'),
        (feature, _) => _elegir(feature.properties),
        radius: 8,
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
          'red',
          '#C8102E',
          '#1B7F4E',
        ],
        lineWidthExpression: const [
          'case',
          [
            '==',
            [
              'to-number',
              ['get', 'seleccionada'],
            ],
            1,
          ],
          7,
          3.5,
        ],
        lineOpacityExpression: const [
          'case',
          [
            '==',
            [
              'to-number',
              ['get', 'seleccionada'],
            ],
            1,
          ],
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
      await _fuenteIndice?.updateGeoJSON(
        '{"type":"FeatureCollection","features":[]}',
      );
    }
  }

  Future<void> _aplicarIndice(String geojson) async {
    await _asegurarCapas();
    await _fuenteIndice?.updateGeoJSON(geojson);
    if (_modoIndice) {
      await _fuente?.updateGeoJSON(
        '{"type":"FeatureCollection","features":[]}',
      );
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
      _panelZonaCerrado = false;
      // Lo tocado manda sobre el último tramo recorrido.
      _tramoPanel = null;
      _tramoPanelDentro = false;
    });
    _cargarResumenZona(propiedades);
  }

  void _elegirIndice(Map<String, Object?> propiedades) {
    if (!mounted) {
      return;
    }
    final indice = propiedades['indice_0_100']?.toString() ?? '-';
    final nivel = propiedades['nivel_4']?.toString() ?? 'sin nivel';
    final clase =
        propiedades['clase_via_preliminar']?.toString() ?? 'sin clase';
    final siniestros = propiedades['siniestros_n']?.toString() ?? '0';
    setState(() {
      _seleccionTitulo = 'Indice $indice · $nivel';
      _seleccionDetalle =
          'Clase $clase · siniestros $siniestros\n'
          '${lineaTipoPredominante(propiedades)}';
    });
  }

  OpcionRuta? get _opcionElegida {
    if (_opciones.isEmpty) {
      return null;
    }
    return _opciones[_seleccionRuta.clamp(0, _opciones.length - 1)];
  }

  void _escribirCampo(TextEditingController controlador, String texto) {
    _silencioCampo = true;
    controlador.value = TextEditingValue(
      text: texto,
      selection: TextSelection.collapsed(offset: texto.length),
    );
    _silencioCampo = false;
  }

  bool get _origenSigueSiendoGps =>
      _origenManual == null &&
      (_origenCtrl.text.isEmpty || _origenCtrl.text == _etiquetaGps);

  void _alEscribirDestino(String texto) {
    if (_silencioCampo) {
      return;
    }
    setState(() => _buscandoOrigen = false);
    _busquedaTimer?.cancel();
    _busquedaTimer = Timer(const Duration(milliseconds: 350), () {
      _buscarCampo(texto, origen: false);
    });
  }

  void _alEscribirOrigen(String texto) {
    if (_silencioCampo) {
      return;
    }
    setState(() {
      _buscandoOrigen = true;
      if (texto.trim() != _etiquetaGps) {
        _origenManual = null;
      }
    });
    _busquedaTimer?.cancel();
    _busquedaTimer = Timer(const Duration(milliseconds: 350), () {
      _buscarCampo(texto, origen: true);
    });
  }

  void _focoOrigen() {
    setState(() {
      _buscandoOrigen = true;
      if (_origenCtrl.text == _etiquetaGps) {
        _sugerencias = const [];
      }
    });
  }

  void _focoDestino() {
    setState(() {
      _buscandoOrigen = false;
      _sugerencias = const [];
    });
  }

  Future<void> _buscarCampo(String texto, {required bool origen}) async {
    final consulta = texto.trim();
    final esLaUbicacion = origen && consulta == _etiquetaGps.trim();
    if (!tokenMapboxValido(accessToken) ||
        consulta.length < 3 ||
        esLaUbicacion) {
      if (mounted) {
        setState(() => _sugerencias = const []);
      }
      return;
    }
    try {
      final ancla = _origenManual ?? _origenNav;
      final lugares = await buscarLugares(
        token: accessToken,
        consulta: consulta,
        cercaLng: ancla?.lng ?? -70.65,
        cercaLat: ancla?.lat ?? -33.45,
      );
      final actual = origen ? _origenCtrl.text : _destinoCtrl.text;
      if (!mounted || actual.trim() != consulta || _buscandoOrigen != origen) {
        return;
      }
      setState(() => _sugerencias = lugares);
    } catch (_) {
      if (mounted) {
        setState(() => _sugerencias = const []);
      }
    }
  }

  Future<void> _enviarOrigen(String texto) async {
    if (_buscandoOrigen && _sugerencias.isNotEmpty) {
      await _elegirOrigen(_sugerencias.first);
      return;
    }
    final consulta = texto.trim();
    if (consulta.length < 3 || consulta == _etiquetaGps.trim()) {
      return;
    }
    _busquedaTimer?.cancel();
    await _buscarCampo(consulta, origen: true);
    if (!mounted || !_buscandoOrigen || _sugerencias.isEmpty) {
      return;
    }
    await _elegirOrigen(_sugerencias.first);
  }

  Future<void> _elegirDestino(Lugar lugar) async {
    _escribirCampo(_destinoCtrl, lugar.nombre);
    setState(() {
      _destinoNav = lugar;
      _sugerencias = const [];
      _buscandoOrigen = false;
      _navegando = false;
    });
    await _pedirOpciones();
  }

  Future<void> _elegirOrigen(Lugar lugar) async {
    final elegido = Lugar(
      nombre: lugar.nombre,
      detalle: lugar.detalle,
      lng: lugar.lng,
      lat: lugar.lat,
    );
    _origenManual = elegido;
    _origenNav = elegido;
    _escribirCampo(_origenCtrl, lugar.nombre);
    if (!mounted) {
      return;
    }
    setState(() {
      _sugerencias = const [];
      _buscandoOrigen = false;
    });
    if (_destinoNav != null) {
      await _pedirOpciones();
    } else {
      await _volar(lugar.lng, lugar.lat, 15);
    }
  }

  Future<void> _limpiarOrigen() async {
    _origenManual = null;
    _busquedaTimer?.cancel();
    _etiquetaGps = '';
    _escribirCampo(_origenCtrl, '');
    if (!mounted) {
      return;
    }
    setState(() {
      _sugerencias = const [];
      _buscandoOrigen = false;
    });
    final lugar = await _ubicacionActual();
    if (!mounted || lugar == null || _origenManual != null) {
      return;
    }
    await _aplicarGps(lugar, reconocer: true);
    if (_destinoNav != null) {
      await _pedirOpciones();
    }
  }

  Future<void> _aplicarGps(Lugar lugar, {bool reconocer = false}) async {
    if (_origenManual != null) {
      return;
    }
    final visible = _etiquetaGps.isEmpty ? 'Tu ubicación' : _etiquetaGps;
    _origenNav = Lugar(
      nombre: visible,
      detalle: 'Tu ubicación',
      lng: lugar.lng,
      lat: lugar.lat,
      esAqui: true,
    );
    if (_origenCtrl.text.isEmpty || _origenCtrl.text == _etiquetaGps) {
      _etiquetaGps = visible;
      if (_origenCtrl.text != visible) {
        _escribirCampo(_origenCtrl, visible);
      }
    }
    if (mounted) {
      setState(() {});
    }
    await _mostrarPuck();
    if (reconocer) {
      unawaited(_reconocerCalle(lugar));
    }
  }

  Future<void> _reconocerCalle(Lugar aqui) async {
    if (!tokenMapboxValido(accessToken) || _origenManual != null) {
      return;
    }
    try {
      final lugares = await buscarLugares(
        token: accessToken,
        consulta: '${aqui.lng},${aqui.lat}',
        inverso: true,
      );
      if (!mounted || _origenManual != null || lugares.isEmpty) {
        return;
      }
      if (_origenCtrl.text.isNotEmpty &&
          _etiquetaGps.isNotEmpty &&
          _origenCtrl.text != _etiquetaGps) {
        return;
      }
      final primero = lugares.first;
      final calle = primero.detalle.isNotEmpty
          ? primero.detalle
          : primero.nombre;
      if (calle.isEmpty || calle == _etiquetaGps) {
        return;
      }
      _etiquetaGps = calle;
      _origenNav = Lugar(
        nombre: calle,
        detalle: 'Tu ubicación',
        lng: aqui.lng,
        lat: aqui.lat,
        esAqui: true,
      );
      _escribirCampo(_origenCtrl, calle);
      if (mounted) {
        setState(() {});
      }
    } catch (_) {}
  }

  Future<void> _mostrarPuck() async {
    try {
      await _mapa?.location.updateSettings(
        LocationComponentSettings(enabled: true, pulsingEnabled: true),
      );
    } catch (_) {}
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
    await _fuenteRutas?.updateGeoJSON(
      '{"type":"FeatureCollection","features":[]}',
    );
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
      // Sin límite, en la web se esperaba hasta un día: en un notebook sin GPS
      // «Cómo llegar» quedaba 2 minutos o más sin respuesta. El límite va del
      // lado de Dart porque timeLimit de geolocator_web (4.2.0) confunde
      // microsegundos con milisegundos.
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.medium,
        ),
      ).timeout(esperaMaximaUbicacion);
      final lugar = Lugar(
        nombre: 'Tu ubicación',
        detalle: 'Ubicación del dispositivo',
        lng: pos.longitude,
        lat: pos.latitude,
        esAqui: true,
      );
      await _mostrarPuck();
      return lugar;
    } on TimeoutException {
      // Se usa la última ubicación conocida en esta sesión, si la hay.
      final conocida = ultimaUbicacionConocida(
        viva: _posicionViva,
        origenGps: _origenNav,
      );
      if (conocida == null && mounted) {
        setState(() {
          _errorRuta = 'La ubicación tardó demasiado. Escribe desde dónde sales o inténtalo de nuevo.';
        });
      }
      return conocida;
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
    if (_origenManual == null) {
      await _aplicarGps(
        lugar,
        reconocer: _etiquetaGps.isEmpty || _etiquetaGps == 'Tu ubicación',
      );
    }
    await _volar(lugar.lng, lugar.lat, 15);
  }

  Future<Lugar?> _origenDeLaRuta() async {
    final manual = _origenManual;
    if (manual != null) {
      return manual;
    }
    final fresco = await _ubicacionActual();
    if (_origenManual != null) {
      return _origenManual;
    }
    if (fresco == null) {
      final conocido = _origenNav;
      if (conocido != null && conocido.esAqui) {
        return conocido;
      }
      return null;
    }
    final nombre = _etiquetaGps.isEmpty ? 'Tu ubicación' : _etiquetaGps;
    final lugar = Lugar(
      nombre: nombre,
      detalle: 'Tu ubicación',
      lng: fresco.lng,
      lat: fresco.lat,
      esAqui: true,
    );
    _origenNav = lugar;
    if (_origenCtrl.text.isEmpty) {
      _etiquetaGps = 'Tu ubicación';
      _escribirCampo(_origenCtrl, 'Tu ubicación');
    }
    return lugar;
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
    await _elegirApi();
    final origen = await _origenDeLaRuta();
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
      final respuesta = await http
          .get(uri)
          .timeout(const Duration(seconds: 50));
      final cuerpo = jsonDecode(respuesta.body);
      final opciones = opcionesDesdeJson(cuerpo);
      if (!mounted) {
        return;
      }
      setState(() {
        _opciones = opciones;
        _ventanaRuta = textoVentanaRiesgo(
          cuerpo is Map ? cuerpo['ventana'] : null,
        );
        _seleccionRuta = 0;
        _pasoNav = 0;
        _origenNav = origen;
        _panelInferiorAbierto = true;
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
    await _fuenteIndice?.updateGeoJSON(
      '{"type":"FeatureCollection","features":[]}',
    );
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
      _recalculando = false;
      _lecturasFueraRuta = 0;
      _alertaRiesgoVista = null;
      _zonasRiesgoAvisadas.clear();
      _tramoPanel = null;
      _tramoPanelDentro = false;
      _pasoAnunciado = -1;
      _avisosProximidadPaso.clear();
    });
    _voz.mutada = !_vozActiva;
    await _voz.init();
    await _dibujarRutas();
    final origen = _origenNav;
    if (origen != null) {
      await _volar(origen.lng, origen.lat, 17.2);
    }
    await _anunciarPasoActual(forzar: true);
    await _seguirPosicion();
  }

  Future<void> _salirNavegacion() async {
    await _posicion?.cancel();
    await _voz.silenciar();
    await retirarAlertaRiesgo();
    _ultimaPosicionCamara = null;
    _ultimaCamaraNav = null;
    if (!mounted) {
      return;
    }
    setState(() {
      _navegando = false;
      _recalculando = false;
      _alertaRiesgoVista = null;
      _tramoPanel = null;
      _tramoPanelDentro = false;
      _lecturasFueraRuta = 0;
    });
    await _dibujarRutas();
    await _encuadrarRutas();
  }

  void _alternarVoz() {
    setState(() {
      _vozActiva = !_vozActiva;
      _voz.mutada = !_vozActiva;
    });
    if (!_vozActiva) {
      _voz.silenciar();
    }
  }

  Future<void> _seguirPosicion() async {
    await _posicion?.cancel();
    _ultimaPosicionCamara = null;
    _ultimaCamaraNav = null;
    _posicion =
        geo.Geolocator.getPositionStream(
          locationSettings: const geo.LocationSettings(
            accuracy: geo.LocationAccuracy.high,
            distanceFilter: 8,
          ),
        ).listen((pos) {
          if (!mounted || !_navegando) {
            return;
          }
          setState(() => _posicionViva = pos);
          _actualizarCamaraNavegacion(pos);
          _avanzarPaso(pos.longitude, pos.latitude);
          _avisarProximidadPaso(pos.longitude, pos.latitude);
          _vigilarDesvio(pos.longitude, pos.latitude);
          _vigilarZonaRiesgo(pos.longitude, pos.latitude);
        });
  }

  Future<void> _anunciarPasoActual({bool forzar = false}) async {
    final elegida = _opcionElegida;
    if (elegida == null || elegida.pasos.isEmpty) {
      return;
    }
    final indice = _pasoNav.clamp(0, elegida.pasos.length - 1);
    if (!forzar && indice == _pasoAnunciado) {
      return;
    }
    _pasoAnunciado = indice;
    await _voz.anunciarPaso(elegida.pasos[indice]);
  }

  void _avisarProximidadPaso(double lng, double lat) {
    final elegida = _opcionElegida;
    if (elegida == null || elegida.pasos.isEmpty || _recalculando) {
      return;
    }
    final indice = _pasoNav.clamp(0, elegida.pasos.length - 1);
    final paso = elegida.pasos[indice];
    if (paso.lng == null || paso.lat == null) {
      return;
    }
    final metros = distanciaMetros(lng, lat, paso.lng!, paso.lat!);
    // El umbral más chico que ya se cumplió, para no decir "doscientos metros"
    // cuando el usuario ya está a menos de cincuenta.
    const umbrales = [50.0, 100.0, 200.0];
    for (final umbral in umbrales) {
      if (metros > umbral) {
        continue;
      }
      final clave = '$indice-$umbral';
      if (_avisosProximidadPaso.contains(clave)) {
        return;
      }
      for (final otro in umbrales) {
        if (otro >= umbral) {
          _avisosProximidadPaso.add('$indice-$otro');
        }
      }
      final dist = umbral == 50
          ? 'en cincuenta metros'
          : umbral == 100
          ? 'en cien metros'
          : 'en doscientos metros';
      _voz.decir('$dist, ${frasePaso(paso)}');
      return;
    }
  }

  void _vigilarDesvio(double lng, double lat) {
    final elegida = _opcionElegida;
    if (elegida == null || elegida.tramos.isEmpty || _recalculando) {
      return;
    }
    final distancia = distanciaARutaMetros(lng, lat, elegida.tramos);
    if (fueraDeRuta(distanciaMetros: distancia)) {
      _lecturasFueraRuta += 1;
    } else {
      _lecturasFueraRuta = 0;
      return;
    }
    final ahora = DateTime.now();
    final enfriamiento =
        _ultimoRecalculo != null &&
        ahora.difference(_ultimoRecalculo!).inSeconds < 20;
    if (_lecturasFueraRuta < 3 || enfriamiento) {
      return;
    }
    _recalcularPorDesvio();
  }

  Future<void> _recalcularPorDesvio() async {
    final destino = _destinoNav;
    if (destino == null || _recalculando || !_navegando) {
      return;
    }
    final viva = _posicionViva;
    if (viva == null) {
      return;
    }
    final rolPreferido = _opcionElegida?.rol;
    setState(() {
      _recalculando = true;
      _lecturasFueraRuta = 0;
      _ultimoRecalculo = DateTime.now();
    });
    await _voz.decir(
      'Te saliste de la ruta. Estoy calculando una ruta nueva.',
      forzar: true,
    );
    await _elegirApi();
    try {
      final uri = Uri.parse('$_apiBase/rutas/opciones').replace(
        queryParameters: {
          'origen_lng': viva.longitude.toString(),
          'origen_lat': viva.latitude.toString(),
          'destino_lng': destino.lng.toString(),
          'destino_lat': destino.lat.toString(),
          'perfil': _perfilNav,
        },
      );
      final respuesta = await http
          .get(uri)
          .timeout(const Duration(seconds: 50));
      final cuerpo = jsonDecode(respuesta.body);
      final opciones = opcionesDesdeJson(cuerpo);
      if (!mounted || !_navegando) {
        return;
      }
      var seleccion = 0;
      if (rolPreferido != null) {
        final indice = opciones.indexWhere((o) => o.rol == rolPreferido);
        if (indice >= 0) {
          seleccion = indice;
        }
      }
      setState(() {
        _opciones = opciones;
        _ventanaRuta = textoVentanaRiesgo(
          cuerpo is Map ? cuerpo['ventana'] : null,
        );
        _seleccionRuta = seleccion;
        _pasoNav = 0;
        _pasoAnunciado = -1;
        _avisosProximidadPaso.clear();
        _alertaRiesgoVista = null;
        _zonasRiesgoAvisadas.clear();
        _tramoPanel = null;
        _tramoPanelDentro = false;
        _origenNav = Lugar(
          nombre: 'Tu ubicación',
          detalle: 'Posición actual',
          lng: viva.longitude,
          lat: viva.latitude,
        );
        _recalculando = false;
      });
      await retirarAlertaRiesgo();
      await _dibujarRutas();
      // En el piloto no quedaba claro si la ruta era otra ni cuánto tardaba:
      // se confirma en pantalla y por voz, después de la maniobra.
      final nueva = _opcionElegida;
      final resumen = nueva == null
          ? 'Ruta nueva lista.'
          : 'Ruta nueva lista: llegas en ${textoDuracion(nueva.duracionSegundos)}.';
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(resumen, style: const TextStyle(fontSize: 16)),
              duration: const Duration(seconds: 5),
            ),
          );
      }
      await _anunciarPasoActual(forzar: true);
      await _voz.decir(
        nueva == null
            ? resumen
            : 'Ruta nueva lista. Llegas en ${duracionHablada(nueva.duracionSegundos)}.',
        forzar: true,
        aviso: true,
      );
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() => _recalculando = false);
      await _voz.decir(
        'No pude calcular una ruta nueva. Sigue las indicaciones de la calle.',
        forzar: true,
      );
    }
  }

  /// El panel de zona se actualiza al pasar por un tramo de riesgo medio o
  /// alto; el aviso (banner, notificación y voz) sigue siendo solo para alto.
  void _actualizarTramoPanel(TramoRecorrido? tramo) {
    if (tramo != null) {
      if (_tramoPanel?.indiceTramo != tramo.indiceTramo) {
        setState(() {
          _tramoPanel = tramo;
          _tramoPanelDentro = true;
          // Un tramo nuevo es información nueva, como tocar otra cuadra.
          _panelZonaCerrado = false;
        });
      } else if (!_tramoPanelDentro) {
        setState(() => _tramoPanelDentro = true);
      }
    } else if (_tramoPanelDentro) {
      setState(() => _tramoPanelDentro = false);
    }
  }

  Future<void> _vigilarZonaRiesgo(double lng, double lat) async {
    final elegida = _opcionElegida;
    if (elegida == null || elegida.tramos.isEmpty || _recalculando) {
      return;
    }
    // Avisa con el radio de la zona: 400 m en ciudad, 1,5 km en zona rural y
    // autopista, medido por la ruta y solo hacia adelante.
    final zona = zonaRiesgoAdelante(lng, lat, elegida.tramos);
    if (!mounted) {
      return;
    }
    _actualizarTramoPanel(tramoRiesgoActual(lng, lat, elegida.tramos));
    if (zona == null) {
      if (_alertaRiesgoVista != null) {
        setState(() => _alertaRiesgoVista = null);
        await retirarAlertaRiesgo();
      }
      return;
    }
    final vista = _alertaRiesgoVista;
    if (vista == null ||
        vista.indiceTramo != zona.indiceTramo ||
        vista.nivel != zona.nivel ||
        distanciaZonaRiesgo(vista.distanciaMetros) !=
            distanciaZonaRiesgo(zona.distanciaMetros)) {
      setState(() => _alertaRiesgoVista = zona);
    }
    // Un solo aviso por zona: en el piloto, repetirlo a los 40 s en el mismo
    // tramo molestó y aumentó la tensión.
    if (!_zonasRiesgoAvisadas.add(zona.indiceTramo)) {
      return;
    }
    final mensaje = mensajeAlertaRiesgo(zona.nivel);
    await publicarAlertaRiesgo(
      nivel: zona.nivel,
      titulo: tituloAlertaRiesgo(zona.nivel),
      cuerpo: mensaje,
    );
    await _voz.decir(mensaje, forzar: true, aviso: true);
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

    double? bearing = _rumboASiguientePaso(
      posicion.longitude,
      posicion.latitude,
    );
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
        center: Point(
          coordinates: Position(posicion.longitude, posicion.latitude),
        ),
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
      _anunciarPasoActual(forzar: true);
    }
  }

  String _textoPaso(PasoNav paso) {
    final viva = _posicionViva;
    if (viva != null && paso.lng != null && paso.lat != null) {
      return textoDistancia(
        distanciaMetros(viva.longitude, viva.latitude, paso.lng!, paso.lat!),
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
      body: tokenMapboxValido(accessToken) ? _conMapa() : _sinMapa(),
    );
  }

  Widget _sinMapa() {
    final texto = accessToken.isEmpty
        ? 'La API se puede probar igual. Para ver el mapa mundi, ejecuta la app con --dart-define=ACCESS_TOKEN y tu token público.'
        : 'El token de Mapbox parece de ejemplo o inválido. Reemplaza ACCESS_TOKEN por uno real (pk...) y relanza flutter run.';
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: _tarjeta(),
          ),
          Expanded(
            child: _Aviso(titulo: 'Token de Mapbox no válido', texto: texto),
          ),
        ],
      ),
    );
  }

  Widget _conMapa() {
    final hayRuta = _opciones.isNotEmpty || _cargandoRuta || _errorRuta != null;
    final elegida = _opcionElegida;
    final paso = elegida == null || elegida.pasos.isEmpty
        ? null
        : elegida.pasos[_pasoNav.clamp(0, elegida.pasos.length - 1)];
    final arriba = MediaQuery.viewPaddingOf(context).top;
    final mostrarZona = hayRuta && !_modoIndice && !_panelZonaCerrado;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ubicarBrujula();
      _subirControles();
    });
    return Stack(
      children: [
        Positioned.fill(
          child: KeyedSubtree(key: _mapaKey, child: _mapaWidget()),
        ),
        Positioned(
          left: 12,
          right: 12,
          top: arriba + 8,
          child: KeyedSubtree(
            key: _barraSuperiorKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _navegando && paso != null
                    ? BannerManiobra(
                        paso: paso,
                        distancia: _textoPaso(paso),
                        alertaRiesgo: _alertaRiesgoVista,
                        recalculando: _recalculando,
                      )
                    : BarraBusqueda(
                        controlador: _destinoCtrl,
                        controladorOrigen: _origenCtrl,
                        perfil: _perfilNav,
                        sugerencias: _sugerencias,
                        onCambio: _alEscribirDestino,
                        onCambioOrigen: _alEscribirOrigen,
                        onPerfil: _cambiarPerfil,
                        onLimpiar: _limpiarDestino,
                        onLimpiarOrigen: _limpiarOrigen,
                        onElegir: _elegirDestino,
                        onElegirOrigen: _elegirOrigen,
                        onEnviarOrigen: _enviarOrigen,
                        onFocoOrigen: _focoOrigen,
                        onFocoDestino: _focoDestino,
                        editandoOrigen: _buscandoOrigen,
                        origenEsUbicacion: _origenSigueSiendoGps,
                      ),
                if (_avisoVelocidad != null) ...[
                  const SizedBox(height: 8),
                  AvisoVelocidad(
                    mensaje: _avisoVelocidad!,
                    onCerrar: () => setState(() => _avisoVelocidad = null),
                  ),
                ],
              ],
            ),
          ),
        ),
        Positioned(
          right: 16,
          bottom: _abajoControles,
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
            child: KeyedSubtree(
              key: _panelInferiorKey,
              child: HojaRuta(
                opciones: _opciones,
                seleccion: _seleccionRuta,
                navegando: _navegando,
                cargando: _cargandoRuta,
                error: _errorRuta,
                llegada: _llegada(),
                abierto: _panelInferiorAbierto,
                onAlternar: _alternarPanelInferior,
                onElegir: _elegirOpcion,
                onIniciar: _iniciarRuta,
                onSalir: _salirNavegacion,
                vozActiva: _vozActiva,
                onAlternarVoz: _alternarVoz,
                recalculando: _recalculando,
                panelZona: mostrarZona ? _panelZonaEnHoja() : null,
                ventana: _ventanaRuta,
              ),
            ),
          )
        else
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: KeyedSubtree(key: _panelInferiorKey, child: _barraMarcas()),
          ),
      ],
    );
  }

  void _alternarPanelInferior() {
    setState(() => _panelInferiorAbierto = !_panelInferiorAbierto);
  }

  void _ubicarBrujula() {
    final mapa = _mapa;
    final barra = _barraSuperiorKey.currentContext?.findRenderObject();
    final mapaCaja = _mapaKey.currentContext?.findRenderObject();
    if (!mounted ||
        mapa == null ||
        barra is! RenderBox ||
        !barra.hasSize ||
        mapaCaja is! RenderBox ||
        !mapaCaja.hasSize) {
      return;
    }
    final topeMapa = mapaCaja.localToGlobal(Offset.zero).dy;
    final fondoBarra = barra.localToGlobal(Offset(0, barra.size.height)).dy;
    final margen = fondoBarra - topeMapa + 12;
    if (margen < 0 || (_margenBrujula - margen).abs() < 1) {
      return;
    }
    _margenBrujula = margen;
    unawaited(
      mapa.compass
          .updateSettings(
            CompassSettings(
              enabled: true,
              visibility: true,
              position: OrnamentPosition.TOP_RIGHT,
              marginTop: margen,
              marginRight: 16,
            ),
          )
          .then(
            (_) {},
            onError: (Object _) {
              _margenBrujula = -1;
            },
          ),
    );
  }

  void _subirControles() {
    final panel = _panelInferiorKey.currentContext?.findRenderObject();
    final mapaCaja = _mapaKey.currentContext?.findRenderObject();
    if (!mounted ||
        panel is! RenderBox ||
        !panel.hasSize ||
        mapaCaja is! RenderBox ||
        !mapaCaja.hasSize) {
      return;
    }
    final fondoMapa = mapaCaja
        .localToGlobal(Offset(0, mapaCaja.size.height))
        .dy;
    final topePanel = panel.localToGlobal(Offset.zero).dy;
    final bottom = fondoMapa - topePanel + 12;
    if (bottom < 0 || (_abajoControles - bottom).abs() < 1) {
      return;
    }
    setState(() => _abajoControles = bottom);
  }

  Widget _panelZonaEnHoja() {
    final tramo = _tramoPanel;
    if (_navegando && tramo != null) {
      return PanelZona(
        lineas: lineasPanelTramo(tramo, dentro: _tramoPanelDentro),
        onCerrar: () => setState(() => _panelZonaCerrado = true),
      );
    }
    return PanelZona(
      lineas: _resumenZona?.lineasCortas ?? const [],
      cargando: _cargandoResumenZona,
      error: _errorResumenZona,
      onCerrar: () => setState(() => _panelZonaCerrado = true),
    );
  }

  Widget _mapaWidget() {
    return MapWidget(
      key: const ValueKey('mapa-mundi'),
      styleUri: MapboxStyles.MAPBOX_STREETS,
      viewport: _vistaMundo,
      onMapCreated: (mapa) {
        _mapa = mapa;
        _margenBrujula = -1;
        WidgetsBinding.instance.addPostFrameCallback((_) => _ubicarBrujula());
      },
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
      onCameraChangeListener: _alMoverCamara,
      onMapIdleListener: (_) => _alQuedarQuieto(),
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
        _olvidarVista();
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
                  : 'Riesgo de ${_miles(_indiceDevueltos ?? 0)} tramos en esta vista · ${textoFranja(_franjaIndice)}'
                        '${_tipoIndice == null ? '' : ' · donde más ocurre: ${tiposSiniestro[_tipoIndice]}'}.'))
        : (_errorMarcas ??
              (marcas == null
                  ? 'Cargando siniestros cercanos...'
                  : marcas.aviso ??
                        (marcas.agrupados
                            ? '${_miles(marcas.total)} siniestros en la base. ${_miles(marcas.devueltos)} zonas visibles en esta área.'
                            : '${_miles(marcas.devueltos)} siniestros marcados en esta vista.')));
    final ayuda = _modoIndice
        ? 'Cada tramo se pinta según su riesgo histórico (siniestros de 2022 a 2025) para el tipo de día y el horario elegidos.'
        : (marcas == null
              ? null
              : marcas.agrupados
              ? 'Cada cuadra está pintada hasta las calles. Rosa es Alto, beige es Medio y verde claro no tiene siniestros. El achurado rojo marca cuadras donde más del 70% de los siniestros tienen fallecidos.'
              : 'Cada cuadra está pintada hasta las calles. Rosa es Alto, beige es Medio y verde claro no tiene siniestros. El achurado rojo marca cuadras donde más del 70% de los siniestros tienen fallecidos.');
    return Material(
      elevation: 8,
      shadowColor: const Color(0x330E6B57),
      borderRadius: BorderRadius.circular(22),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AsaPanel(
              abierto: _panelInferiorAbierto,
              onAlternar: _alternarPanelInferior,
            ),
            if (!_panelInferiorAbierto)
              Text(
                texto,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: colorSigisOscuro,
                ),
              )
            else ...[
              Row(
                children: [
                  if ((_modoIndice && _cargandoIndice) ||
                      (!_modoIndice && _cargandoMarcas))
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
                    _MuestraZona(
                      color: Color(0xFFE7B2A6),
                      texto: 'Alto · con fallecidos',
                    ),
                    _MuestraZona(
                      color: Color(0xFFE7B2A6),
                      achurado: true,
                      texto: 'Más del 70% con fallecidos',
                    ),
                    _MuestraZona(
                      color: Color(0xFFE7D3A4),
                      texto: 'Medio · solo lesionados',
                    ),
                    _MuestraZona(
                      color: Color(0xFFD7E7DE),
                      texto: 'Sin siniestros',
                    ),
                  ],
                ),
              ],
              if (_modoIndice && resumenIndice != null) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Chip(
                      label: Text(
                        'Tramos de riesgo muy alto: ${_miles(resumenIndice.muyAlto)}',
                      ),
                    ),
                    Chip(
                      label: Text(
                        'Tramos de riesgo alto: ${_miles(resumenIndice.alto)}',
                      ),
                    ),
                  ],
                ),
              ],
              if (_modoIndice && _errorResumenIndice != null) ...[
                const SizedBox(height: 4),
                Text(
                  _errorResumenIndice!,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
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
                            Expanded(
                              child: Text(
                                'Consultando información de la zona...',
                              ),
                            ),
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
                            Text(resumenZona.textoFrecuencia),
                            Text(
                              'Tipo predominante: ${resumenZona.tipoPredominante}',
                            ),
                            Text(
                              'Causa principal: ${resumenZona.causaPrincipal}',
                            ),
                            Text(
                              resumenZona.horariosMayorRiesgo.isEmpty
                                  ? 'Horarios con más siniestros: sin datos disponibles.'
                                  : 'Horarios con más siniestros: ${resumenZona.horariosMayorRiesgo.join(', ')}',
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ] else if (_seleccionTitulo != null) ...[
                const SizedBox(height: 8),
                Text(
                  _seleccionTitulo!,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (_seleccionDetalle != null && _seleccionDetalle!.isNotEmpty)
                  Text(_seleccionDetalle!),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilterChip(
                    label: Text(
                      _modoIndice ? 'Modo índice' : 'Modo siniestros',
                    ),
                    selected: _modoIndice,
                    onSelected: (activo) {
                      setState(() {
                        _modoIndice = activo;
                      });
                      if (activo) {
                        _cargarIndice();
                        _cargarResumenIndice();
                      } else {
                        _olvidarVista();
                        _cargarSiniestros();
                      }
                    },
                  ),
                  if (_modoIndice)
                    ChoiceChip(
                      label: Text(
                        _tipoDiaIndice == 'laboral'
                            ? 'Día laboral'
                            : 'Fin de semana',
                      ),
                      selected: true,
                      onSelected: (_) {
                        setState(() {
                          _tipoDiaIndice = _tipoDiaIndice == 'laboral'
                              ? 'fin_semana'
                              : 'laboral';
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
                      itemBuilder: (context) => [
                        for (final franja in franjasHorarias.entries)
                          PopupMenuItem(
                            value: franja.key,
                            child: Text(franja.value),
                          ),
                      ],
                      child: Chip(
                        avatar: const Icon(Icons.schedule, size: 18),
                        label: Text(textoFranja(_franjaIndice)),
                      ),
                    ),
                  if (_modoIndice)
                    // Capa por tipo de siniestro predominante (anteproyecto
                    // 4.2): deja solo los tramos donde más ocurre ese tipo.
                    PopupMenuButton<String>(
                      initialValue: _tipoIndice ?? 'todos',
                      onSelected: (valor) {
                        setState(() {
                          _tipoIndice = valor == 'todos' ? null : valor;
                        });
                        _cargarIndice();
                      },
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: 'todos',
                          child: Text('Todos los tipos'),
                        ),
                        for (final tipo in tiposSiniestro.entries)
                          PopupMenuItem(
                            value: tipo.key,
                            child: Text(tipo.value),
                          ),
                      ],
                      child: Chip(
                        avatar: const Icon(Icons.car_crash_outlined, size: 18),
                        label: Text(
                          _tipoIndice == null
                              ? 'Todos los tipos'
                              : tiposSiniestro[_tipoIndice]!,
                        ),
                      ),
                    ),
                  FilledButton(
                    onPressed: () => _volar(-70.67, -33.45, 10.2),
                    child: const Text('Ver Región Metropolitana'),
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

double _rumbo(double lng1, double lat1, double lng2, double lat2) {
  final phi1 = lat1 * math.pi / 180;
  final phi2 = lat2 * math.pi / 180;
  final dlng = (lng2 - lng1) * math.pi / 180;
  final y = math.sin(dlng) * math.cos(phi2);
  final x =
      math.cos(phi1) * math.sin(phi2) -
      math.sin(phi1) * math.cos(phi2) * math.cos(dlng);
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
    final detalle =
        errorRed ??
        salud?.detalle ??
        'Toca «Reintentar» para volver a conectar con el servidor.';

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
                  child: const Text('Reintentar'),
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

class _MuestraZona extends StatelessWidget {
  const _MuestraZona({
    required this.color,
    required this.texto,
    this.achurado = false,
  });

  final Color color;
  final String texto;
  final bool achurado;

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
          CustomPaint(
            size: const Size(18, 12),
            painter: _MuestraPintor(color: color, achurado: achurado),
          ),
          const SizedBox(width: 6),
          Text(texto, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }
}

class _MuestraPintor extends CustomPainter {
  const _MuestraPintor({required this.color, required this.achurado});

  final Color color;
  final bool achurado;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = color);
    if (!achurado) {
      return;
    }
    canvas.save();
    canvas.clipRect(rect);
    final raya = Paint()
      ..color = const Color(0xFFC41E1A)
      ..strokeWidth = 1.2;
    for (var x = -size.height; x < size.width + size.height; x += 4) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), raya);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MuestraPintor oldDelegate) {
    return oldDelegate.color != color || oldDelegate.achurado != achurado;
  }
}

Uint8List _achuradoRojo() {
  const lado = 64;
  final px = Uint8List(lado * lado * 4);
  const rojo = 196;
  const verde = 30;
  const azul = 26;
  const alfa = 235;
  for (var y = 0; y < lado; y++) {
    for (var x = 0; x < lado; x++) {
      final enLinea = ((x - y) % 32 + 32) % 32 < 4;
      if (!enLinea) {
        continue;
      }
      final i = (y * lado + x) * 4;
      px[i] = (rojo * alfa) ~/ 255;
      px[i + 1] = (verde * alfa) ~/ 255;
      px[i + 2] = (azul * alfa) ~/ 255;
      px[i + 3] = alfa;
    }
  }
  return px;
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
