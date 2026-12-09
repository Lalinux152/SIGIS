import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:sigis/rutas.dart';

const colorSigis = Color(0xFF0E6B57);
const colorBajo = Color(0xFF1B7F4E);
const colorMedio = Color(0xFFE39B2B);
const colorAlto = Color(0xFFD4533E);
const colorPapel = Color(0xFFF7F5F0);

class PasoNav {
  const PasoNav({
    required this.instruccion,
    required this.calle,
    required this.distanciaMetros,
    required this.duracionSegundos,
    this.lng,
    this.lat,
  });

  final String instruccion;
  final String calle;
  final double distanciaMetros;
  final double duracionSegundos;
  final double? lng;
  final double? lat;
}

class TramoColor {
  const TramoColor({required this.nivel, required this.coordenadas});

  final String nivel;
  final List<List<double>> coordenadas;
}

class OpcionRuta {
  const OpcionRuta({
    required this.rol,
    required this.etiqueta,
    required this.subtitulo,
    required this.detalle,
    required this.duracionSegundos,
    required this.distanciaMetros,
    required this.riesgo,
    required this.zonasAltas,
    required this.zonasMedias,
    required this.pasos,
    required this.tramos,
  });

  final String rol;
  final String etiqueta;
  final String subtitulo;
  final String detalle;
  final double duracionSegundos;
  final double distanciaMetros;
  final double riesgo;
  final int zonasAltas;
  final int zonasMedias;
  final List<PasoNav> pasos;
  final List<TramoColor> tramos;
}

List<OpcionRuta> opcionesDesdeJson(Object? cuerpo) {
  if (cuerpo is! Map || cuerpo['ok'] != true) {
    final detalle = cuerpo is Map ? cuerpo['detalle']?.toString().trim() : null;
    throw FalloLugar(
      detalle != null && detalle.isNotEmpty
          ? detalle
          : 'No pude calcular las rutas.',
    );
  }
  final crudas = cuerpo['opciones'];
  if (crudas is! List || crudas.isEmpty) {
    throw FalloLugar('No hay caminos entre esos puntos.');
  }
  final opciones = <OpcionRuta>[];
  for (final item in crudas) {
    if (item is! Map) {
      continue;
    }
    final rol = item['rol']?.toString() ?? '';
    final tramos = <TramoColor>[];
    final crudosTramos = item['tramos'];
    if (crudosTramos is List) {
      for (final tramo in crudosTramos) {
        if (tramo is! Map) {
          continue;
        }
        final coords = _coordenadas(tramo['coordinates']);
        if (coords.length < 2) {
          continue;
        }
        tramos.add(
          TramoColor(nivel: tramo['nivel']?.toString() ?? 'bajo', coordenadas: coords),
        );
      }
    }
    if (rol.isEmpty || tramos.isEmpty) {
      continue;
    }
    opciones.add(
      OpcionRuta(
        rol: rol,
        etiqueta: item['etiqueta']?.toString() ?? rol,
        subtitulo: item['subtitulo']?.toString() ?? '',
        detalle: item['detalle']?.toString() ?? '',
        duracionSegundos: _numero(item['duracion_segundos']) ?? 0,
        distanciaMetros: _numero(item['distancia_metros']) ?? 0,
        riesgo: _numero(item['riesgo']) ?? 0,
        zonasAltas: (_numero(item['zonas_altas']) ?? 0).round(),
        zonasMedias: (_numero(item['zonas_medias']) ?? 0).round(),
        pasos: _pasos(item['pasos']),
        tramos: tramos,
      ),
    );
  }
  if (opciones.isEmpty) {
    throw FalloLugar('Las rutas llegaron sin trazo.');
  }
  return opciones;
}

String geojsonDeOpciones(
  List<OpcionRuta> opciones, {
  required String rolSeleccionado,
  bool soloSeleccionada = false,
}) {
  final features = <Map<String, Object?>>[];
  for (final opcion in opciones) {
    if (soloSeleccionada && opcion.rol != rolSeleccionado) {
      continue;
    }
    final seleccionada = opcion.rol == rolSeleccionado ? 1 : 0;
    for (final tramo in opcion.tramos) {
      features.add({
        'type': 'Feature',
        'geometry': {'type': 'LineString', 'coordinates': tramo.coordenadas},
        'properties': {
          'rol': 'tramo',
          'nivel': tramo.nivel,
          'opcion': opcion.rol,
          'seleccionada': seleccionada,
        },
      });
    }
  }
  OpcionRuta? elegida;
  for (final opcion in opciones) {
    if (opcion.rol == rolSeleccionado) {
      elegida = opcion;
    }
  }
  elegida ??= opciones.isEmpty ? null : opciones.first;
  if (elegida != null && elegida.tramos.isNotEmpty) {
    final inicio = elegida.tramos.first.coordenadas.first;
    final fin = elegida.tramos.last.coordenadas.last;
    features.add({
      'type': 'Feature',
      'geometry': {
        'type': 'Point',
        'coordinates': inicio,
      },
      'properties': {'rol': 'origen', 'seleccionada': 1, 'nivel': 'bajo'},
    });
    features.add({
      'type': 'Feature',
      'geometry': {
        'type': 'Point',
        'coordinates': fin,
      },
      'properties': {'rol': 'destino', 'seleccionada': 1, 'nivel': 'bajo'},
    });
  }
  return jsonEncode({'type': 'FeatureCollection', 'features': features});
}

double distanciaMetros(double lng1, double lat1, double lng2, double lat2) {
  const radio = 6371000.0;
  final latA = lat1 * math.pi / 180;
  final latB = lat2 * math.pi / 180;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLng = (lng2 - lng1) * math.pi / 180;
  final h = math.pow(math.sin(dLat / 2), 2) +
      math.cos(latA) * math.cos(latB) * math.pow(math.sin(dLng / 2), 2);
  return 2 * radio * math.asin(math.min(1, math.sqrt(h.toDouble())));
}

class BarraBusqueda extends StatelessWidget {
  const BarraBusqueda({
    super.key,
    required this.controlador,
    required this.perfil,
    required this.sugerencias,
    required this.onCambio,
    required this.onPerfil,
    required this.onLimpiar,
    required this.onElegir,
    this.origen,
  });

  final TextEditingController controlador;
  final String perfil;
  final String? origen;
  final List<Lugar> sugerencias;
  final ValueChanged<String> onCambio;
  final ValueChanged<String> onPerfil;
  final VoidCallback onLimpiar;
  final ValueChanged<Lugar> onElegir;

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 2,
      borderRadius: BorderRadius.circular(22),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const _Marca(),
                const Spacer(),
                _Perfil(
                  activo: perfil,
                  onElegir: onPerfil,
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: controlador,
              onChanged: onCambio,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '¿A dónde vas?',
                prefixIcon: const Icon(Icons.search, color: colorSigis),
                suffixIcon: controlador.text.isEmpty
                    ? null
                    : IconButton(
                        onPressed: onLimpiar,
                        icon: const Icon(Icons.close),
                      ),
                filled: true,
                fillColor: colorPapel,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            if (origen != null) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  origen!,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
            if (sugerencias.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final lugar in sugerencias.take(5))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.place_outlined, color: colorSigis),
                  title: Text(lugar.nombre),
                  subtitle: Text(
                    lugar.detalle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => onElegir(lugar),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class BannerManiobra extends StatelessWidget {
  const BannerManiobra({
    super.key,
    required this.paso,
    required this.distancia,
  });

  final PasoNav paso;
  final String distancia;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: colorSigis,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Row(
          children: [
            Icon(_icono(paso.instruccion), color: Colors.white, size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    distancia,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    paso.instruccion,
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                  ),
                  if (paso.calle.isNotEmpty)
                    Text(
                      paso.calle,
                      style: const TextStyle(color: Color(0xFFD7EFE6)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class HojaRuta extends StatelessWidget {
  const HojaRuta({
    super.key,
    required this.opciones,
    required this.seleccion,
    required this.navegando,
    required this.cargando,
    required this.onElegir,
    required this.onIniciar,
    required this.onSalir,
    this.error,
    this.llegada,
  });

  final List<OpcionRuta> opciones;
  final int seleccion;
  final bool navegando;
  final bool cargando;
  final String? error;
  final String? llegada;
  final ValueChanged<int> onElegir;
  final VoidCallback onIniciar;
  final VoidCallback onSalir;

  @override
  Widget build(BuildContext context) {
    final elegida = opciones.isEmpty
        ? null
        : opciones[seleccion.clamp(0, opciones.length - 1)];
    return Material(
      elevation: 8,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: navegando && elegida != null
            ? _enCurso(context, elegida)
            : _eleccion(context, elegida),
      ),
    );
  }

  Widget _eleccion(BuildContext context, OpcionRuta? elegida) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Elige cómo llegar',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        const LeyendaRiesgo(),
        const SizedBox(height: 10),
        if (cargando)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(child: CircularProgressIndicator(color: colorSigis)),
          )
        else if (error != null)
          Text(error!, style: const TextStyle(color: colorAlto))
        else
          SizedBox(
            height: 132,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: opciones.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, indice) {
                final opcion = opciones[indice];
                return _TarjetaOpcion(
                  opcion: opcion,
                  activa: indice == seleccion,
                  onTap: () => onElegir(indice),
                );
              },
            ),
          ),
        if (!cargando && error == null && elegida != null) ...[
          const SizedBox(height: 8),
          Text(
            elegida.detalle,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          Text(
            'Calculado con el índice dinámico. El riesgo puede cambiar; ninguna ruta lo elimina.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: const Color(0xFF6B675F),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: colorSigis,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: onIniciar,
              icon: const Icon(Icons.navigation),
              label: Text('Iniciar ruta · ${textoDuracion(elegida.duracionSegundos)}'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _enCurso(BuildContext context, OpcionRuta elegida) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              textoDuracion(elegida.duracionSegundos),
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 16),
            Text(textoDistancia(elegida.distanciaMetros)),
            const Spacer(),
            if (llegada != null)
              Text('$llegada llegada', style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        const SizedBox(height: 4),
        Text(elegida.subtitulo, style: const TextStyle(color: colorSigis)),
        if (elegida.zonasAltas > 0) ...[
          const SizedBox(height: 8),
          Text(
            'Tramos con mayor incidencia en el camino · ${elegida.zonasAltas} zona alta.',
            style: const TextStyle(color: colorAlto),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: onSalir,
                child: const Text('Salir'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class LeyendaRiesgo extends StatelessWidget {
  const LeyendaRiesgo({super.key});

  @override
  Widget build(BuildContext context) {
    return const Row(
      children: [
        _PuntoLeyenda(color: colorBajo, texto: 'Bajo'),
        SizedBox(width: 12),
        _PuntoLeyenda(color: colorMedio, texto: 'Medio'),
        SizedBox(width: 12),
        _PuntoLeyenda(color: colorAlto, texto: 'Alto'),
      ],
    );
  }
}

class _TarjetaOpcion extends StatelessWidget {
  const _TarjetaOpcion({
    required this.opcion,
    required this.activa,
    required this.onTap,
  });

  final OpcionRuta opcion;
  final bool activa;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: activa ? const Color(0xFFF3FAF7) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: activa ? colorSigis : const Color(0xFFE4E0D8),
          width: activa ? 2 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          width: 168,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        opcion.etiqueta.toUpperCase(),
                        style: TextStyle(
                          color: activa ? colorSigis : const Color(0xFF6B675F),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                    Icon(
                      activa ? Icons.radio_button_checked : Icons.radio_button_off,
                      size: 18,
                      color: activa ? colorSigis : const Color(0xFFB0AAA2),
                    ),
                  ],
                ),
                const Spacer(),
                Text(
                  textoDuracion(opcion.duracionSegundos),
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
                Text(textoDistancia(opcion.distanciaMetros)),
                Text(
                  opcion.subtitulo,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PuntoLeyenda extends StatelessWidget {
  const _PuntoLeyenda({required this.color, required this.texto});

  final Color color;
  final String texto;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(texto, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

class _Marca extends StatelessWidget {
  const _Marca();

  @override
  Widget build(BuildContext context) {
    return const Row(
      children: [
        CircleAvatar(
          radius: 14,
          backgroundColor: colorSigis,
          child: Icon(Icons.route, color: Colors.white, size: 16),
        ),
        SizedBox(width: 8),
        Text('SIGIS', style: TextStyle(fontWeight: FontWeight.w800)),
      ],
    );
  }
}

class _Perfil extends StatelessWidget {
  const _Perfil({required this.activo, required this.onElegir});

  final String activo;
  final ValueChanged<String> onElegir;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colorPapel,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        children: [
          _ChipPerfil(
            texto: 'A pie',
            activo: activo == 'pie',
            onTap: () => onElegir('pie'),
          ),
          _ChipPerfil(
            texto: 'En auto',
            activo: activo == 'auto',
            onTap: () => onElegir('auto'),
          ),
        ],
      ),
    );
  }
}

class _ChipPerfil extends StatelessWidget {
  const _ChipPerfil({
    required this.texto,
    required this.activo,
    required this.onTap,
  });

  final String texto;
  final bool activo;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: activo ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          texto,
          style: TextStyle(
            fontWeight: activo ? FontWeight.w700 : FontWeight.w500,
            color: activo ? colorSigis : const Color(0xFF5C5852),
          ),
        ),
      ),
    );
  }
}

IconData _icono(String instruccion) {
  final texto = instruccion.toLowerCase();
  if (texto.contains('derecha')) {
    return Icons.turn_right;
  }
  if (texto.contains('izquierda')) {
    return Icons.turn_left;
  }
  if (texto.contains('recto') || texto.contains('contin')) {
    return Icons.straight;
  }
  return Icons.navigation;
}

List<List<double>> _coordenadas(Object? crudas) {
  if (crudas is! List) {
    return const [];
  }
  final coordenadas = <List<double>>[];
  for (final par in crudas) {
    if (par is! List || par.length < 2) {
      continue;
    }
    final coordenada = coordenadaDeNumeros(par[0], par[1]);
    if (coordenada != null) {
      coordenadas.add([coordenada.lng, coordenada.lat]);
    }
  }
  return coordenadas;
}

List<PasoNav> _pasos(Object? crudos) {
  if (crudos is! List) {
    return const [];
  }
  final pasos = <PasoNav>[];
  for (final item in crudos) {
    if (item is! Map) {
      continue;
    }
    final instruccion = item['instruccion']?.toString().trim() ?? '';
    if (instruccion.isEmpty) {
      continue;
    }
    pasos.add(
      PasoNav(
        instruccion: instruccion,
        calle: item['calle']?.toString() ?? '',
        distanciaMetros: _numero(item['distancia_metros']) ?? 0,
        duracionSegundos: _numero(item['duracion_segundos']) ?? 0,
        lng: _numero(item['lng']),
        lat: _numero(item['lat']),
      ),
    );
  }
  return pasos;
}

double? _numero(Object? valor) {
  if (valor is num) {
    return valor.toDouble();
  }
  if (valor is String) {
    return double.tryParse(valor);
  }
  return null;
}
