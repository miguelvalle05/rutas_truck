import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/app_user.dart';
import '../../models/vehicle.dart';
import '../../services/auth_service.dart';

String? _urlComprobante(Map<String, dynamic> g) {
  for (final key in [
    'evidenciaUrl',
    'comprobanteUrl',
    'fotoUrl',
    'imageUrl',
    'url',
  ]) {
    final val = g[key];
    if (val is String && val.trim().startsWith('http')) {
      return val.trim();
    }
  }
  return null;
}

void _verImagenCompleta(BuildContext context, String url, String titulo) {
  showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.black,
      insetPadding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppBar(
            backgroundColor: Colors.black87,
            title: Text(titulo, style: const TextStyle(fontSize: 14)),
            leading: IconButton(
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(ctx),
            ),
          ),
          Flexible(
            child: InteractiveViewer(
              maxScale: 4.0,
              child: Image.network(
                url,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'No se pudo cargar la imagen.',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

enum _EtapaMonitoreo {
  asignado('asignado', 'Asignado', Icons.assignment_ind, Colors.blueGrey),
  porCarga('por_carga', 'Por carga', Icons.inventory_2, Colors.orange),
  ida('ida', 'Trayecto ida', Icons.local_shipping, Colors.lightBlueAccent),
  descansoIda('descanso_ida', 'Pausa ida', Icons.pause_circle_filled, Colors.amber),
  entrega('entrega', 'Dejando carga', Icons.where_to_vote, Colors.cyanAccent),
  regreso('regreso', 'Regreso', Icons.keyboard_return, Colors.greenAccent),
  descansoRegreso(
    'descanso_regreso',
    'Pausa regreso',
    Icons.pause_circle_filled,
    Colors.amber,
  ),
  finalizado('finalizado', 'Finalizado', Icons.check_circle, Colors.greenAccent);

  final String code;
  final String label;
  final IconData icon;
  final Color color;

  const _EtapaMonitoreo(this.code, this.label, this.icon, this.color);

  bool get esPausa => this == descansoIda || this == descansoRegreso;

  static _EtapaMonitoreo fromData(Map<String, dynamic> data) {
    final status = (data['status'] ?? 'pendiente').toString().toLowerCase();
    if (status == 'completed' || status == 'completado') {
      return _EtapaMonitoreo.finalizado;
    }
    final code = (data['etapaActual'] ?? '').toString();
    return _EtapaMonitoreo.values.firstWhere(
      (e) => e.code == code,
      orElse: () => (status == 'in_progress' || status == 'en_ruta')
          ? _EtapaMonitoreo.ida
          : _EtapaMonitoreo.asignado,
    );
  }
}

class _HorasMonitoreo {
  final Duration ida;
  final Duration regreso;
  final Duration descanso;
  final Duration tramoActual;

  const _HorasMonitoreo({
    required this.ida,
    required this.regreso,
    required this.descanso,
    required this.tramoActual,
  });
}

String _fmtDuracion(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).abs();
  return '${h}h ${m.toString().padLeft(2, '0')}m';
}

_HorasMonitoreo _calcularHorasMonitoreo(
  Map<String, dynamic> data,
  DateTime ahora,
) {
  Duration ida = Duration.zero;
  Duration regreso = Duration.zero;
  Duration descanso = Duration.zero;
  Duration tramoActual = Duration.zero;

  final rawTramos = data['tramosEtapas'];
  if (rawTramos is List && rawTramos.isNotEmpty) {
    for (final item in rawTramos) {
      if (item is! Map) continue;
      final etapa = (item['etapa'] ?? '').toString();
      final inicioTs = item['inicio'];
      final finTs = item['fin'];
      if (inicioTs is! Timestamp) continue;
      final inicio = inicioTs.toDate();
      final abierto = finTs is! Timestamp;
      final fin = abierto ? ahora : finTs.toDate();
      if (fin.isBefore(inicio)) continue;
      final diff = fin.difference(inicio);

      if (abierto) tramoActual = diff;

      switch (etapa) {
        case 'ida':
          ida += diff;
          break;
        case 'regreso':
          regreso += diff;
          break;
        case 'descanso_ida':
        case 'descanso_regreso':
          descanso += diff;
          break;
      }
    }
    return _HorasMonitoreo(
      ida: ida,
      regreso: regreso,
      descanso: descanso,
      tramoActual: tramoActual,
    );
  }

  return _HorasMonitoreo(
    ida: Duration(minutes: (data['horasIdaMin'] as num?)?.toInt() ?? 0),
    regreso: Duration(minutes: (data['horasRegresoMin'] as num?)?.toInt() ?? 0),
    descanso: Duration(minutes: (data['horasDescansoMin'] as num?)?.toInt() ?? 0),
    tramoActual: Duration.zero,
  );
}

List<String> _detectarTemasViaje(
  Map<String, dynamic> data,
  _HorasMonitoreo horas,
) {
  final temas = <String>[];
  final etapa = _EtapaMonitoreo.fromData(data);

  if (etapa.esPausa && horas.tramoActual >= const Duration(minutes: 90)) {
    temas.add('Pausa prolongada (${_fmtDuracion(horas.tramoActual)})');
  }

  final ingresos = ((data['totalIngresos'] ?? 0) as num).toDouble();
  final gastos = ((data['totalGastos'] ?? 0) as num).toDouble();
  if (gastos > ingresos && gastos > 0) {
    temas.add('Egresos superan anticipos');
  }

  final notasChofer = (data['driverNotes'] ?? '').toString().trim();
  if (notasChofer.isNotEmpty) {
    temas.add('Nota del chofer');
  }

  final followUps = data['monitoringFollowUps'];
  if (followUps is List && followUps.isNotEmpty) {
    final ultimo = followUps.last;
    if (ultimo is Map && ultimo['resolved'] != true) {
      final severidad = (ultimo['severity'] ?? 'alerta').toString().toLowerCase();
      temas.add(
        severidad == 'critico' ? 'Tema crítico abierto' : 'Seguimiento abierto',
      );
    }
  }

  return temas;
}

class MonitoringHomeScreen extends StatefulWidget {
  final AppUser user;
  const MonitoringHomeScreen({super.key, required this.user});

  @override
  State<MonitoringHomeScreen> createState() => _MonitoringHomeScreenState();
}

class _MonitoringHomeScreenState extends State<MonitoringHomeScreen> {
  static const Color _bgDark = Color(0xFF0F172A);
  static const Color _cardDark = Color(0xFF1E293B);
  static const Color _accentOrange = Color(0xFFF97316);

  int _currentIndex = 0;

  final _db = FirebaseFirestore.instance;
  final _currency = NumberFormat.currency(locale: 'es_MX', symbol: '\$');

  CollectionReference<Map<String, dynamic>> get _viajesCol =>
      _db.collection('viajes_truck');
  CollectionReference<Map<String, dynamic>> get _vehiclesCol =>
      _db.collection('vehicles_truck');

  @override
  Widget build(BuildContext context) {
    final pages = [
      _ProgresoChoferesTab(
        viajesCol: _viajesCol,
        user: widget.user,
        currency: _currency,
      ),
      _ViajesPorChoferTab(
        viajesCol: _viajesCol,
        user: widget.user,
        currency: _currency,
      ),
      _UnidadesSoloLecturaTab(vehiclesCol: _vehiclesCol),
    ];

    return Scaffold(
      backgroundColor: _bgDark,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Monitoreo • Rutas Truck', style: TextStyle(fontSize: 17)),
            Text(
              widget.user.name,
              style: const TextStyle(fontSize: 12, color: Colors.white60),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Cerrar sesión',
            icon: const Icon(Icons.logout),
            onPressed: () => AuthService().signOut(),
          ),
        ],
      ),
      body: pages[_currentIndex],
      bottomNavigationBar: NavigationBar(
        backgroundColor: _cardDark,
        indicatorColor: _accentOrange.withValues(alpha: 0.22),
        selectedIndex: _currentIndex,
        onDestinationSelected: (i) => setState(() => _currentIndex = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.radar), label: 'Rutas'),
          NavigationDestination(icon: Icon(Icons.badge_outlined), label: 'Por Chofer'),
          NavigationDestination(
            icon: Icon(Icons.local_shipping_outlined),
            label: 'Unidades',
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 1. PROGRESO DE CHOFERES + TEMAS + SEGUIMIENTO + INGRESOS/EGRESOS/IMÁGENES
// ============================================================================
class _ProgresoChoferesTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final AppUser user;
  final NumberFormat currency;

  const _ProgresoChoferesTab({
    required this.viajesCol,
    required this.user,
    required this.currency,
  });

  @override
  State<_ProgresoChoferesTab> createState() => _ProgresoChoferesTabState();
}

class _ProgresoChoferesTabState extends State<_ProgresoChoferesTab> {
  String _filtro = 'todos'; // todos | activos | pausas | temas
  final _busquedaCtrl = TextEditingController();

  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream =
      widget.viajesCol.orderBy('fecha', descending: true).limit(150).snapshots();

  @override
  void dispose() {
    _busquedaCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(
            child: CircularProgressIndicator(color: Color(0xFFF97316)),
          );
        }
        if (snap.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SelectableText(
                'Error al cargar monitoreo: ${snap.error}',
                style: const TextStyle(color: Colors.redAccent),
              ),
            ),
          );
        }

        final ahora = DateTime.now();
        final allDocs = snap.data?.docs ?? [];
        final query = _busquedaCtrl.text.trim().toLowerCase();

        int activosCount = 0;
        int pausasCount = 0;
        int temasCount = 0;

        final enriched = <({
          QueryDocumentSnapshot<Map<String, dynamic>> doc,
          Map<String, dynamic> data,
          _EtapaMonitoreo etapa,
          _HorasMonitoreo horas,
          List<String> temas,
        })>[];

        for (final doc in allDocs) {
          final data = doc.data();
          final etapa = _EtapaMonitoreo.fromData(data);
          final horas = _calcularHorasMonitoreo(data, ahora);
          final temas = _detectarTemasViaje(data, horas);

          final esActivo = etapa != _EtapaMonitoreo.finalizado;
          if (esActivo) activosCount++;
          if (etapa.esPausa) pausasCount++;
          if (temas.isNotEmpty) temasCount++;

          if (query.isNotEmpty) {
            final texto = [
              data['folio'],
              data['origenDestino'],
              data['driverName'],
              data['unidadChofer'],
              data['cliente'],
            ].join(' ').toLowerCase();
            if (!texto.contains(query)) continue;
          }

          if (_filtro == 'activos' && !esActivo) continue;
          if (_filtro == 'pausas' && !etapa.esPausa) continue;
          if (_filtro == 'temas' && temas.isEmpty) continue;

          enriched.add((
            doc: doc,
            data: data,
            etapa: etapa,
            horas: horas,
            temas: temas,
          ));
        }

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
              child: Row(
                children: [
                  _StatBox(label: 'EN RUTA', value: '$activosCount', color: Colors.greenAccent),
                  const SizedBox(width: 8),
                  _StatBox(label: 'PAUSAS', value: '$pausasCount', color: Colors.amberAccent),
                  const SizedBox(width: 8),
                  _StatBox(label: 'TEMAS', value: '$temasCount', color: Colors.redAccent),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: TextField(
                controller: _busquedaCtrl,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Buscar folio, chofer, unidad o ruta...',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _busquedaCtrl.clear();
                            setState(() {});
                          },
                        ),
                  filled: true,
                  fillColor: const Color(0xFF1E293B),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: [
                  _chipFiltro('todos', 'Todos'),
                  const SizedBox(width: 8),
                  _chipFiltro('activos', 'En ruta'),
                  const SizedBox(width: 8),
                  _chipFiltro('pausas', 'En pausa'),
                  const SizedBox(width: 8),
                  _chipFiltro('temas', 'Con tema'),
                ],
              ),
            ),
            Expanded(
              child: enriched.isEmpty
                  ? const Center(
                      child: Text(
                        'Sin viajes que coincidan con el filtro.',
                        style: TextStyle(color: Colors.white60),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                      itemCount: enriched.length,
                      itemBuilder: (context, i) {
                        final item = enriched[i];
                        return _ViajeMonitoreoCard(
                          key: ValueKey(item.doc.id),
                          doc: item.doc,
                          data: item.data,
                          etapa: item.etapa,
                          horas: item.horas,
                          temas: item.temas,
                          monitorUser: widget.user,
                          currency: widget.currency,
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _chipFiltro(String value, String label) {
    final selected = _filtro == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      selectedColor: const Color(0xFFF97316).withValues(alpha: 0.3),
      onSelected: (_) => setState(() => _filtro = value),
    );
  }
}

// ============================================================================
// 2. TODOS LOS VIAJES DE CHOFERES / FILTRO POR CHOFER
// ============================================================================
class _ViajesPorChoferTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final AppUser user;
  final NumberFormat currency;

  const _ViajesPorChoferTab({
    required this.viajesCol,
    required this.user,
    required this.currency,
  });

  @override
  State<_ViajesPorChoferTab> createState() => _ViajesPorChoferTabState();
}

class _ViajesPorChoferTabState extends State<_ViajesPorChoferTab> {
  String? _choferSeleccionado; // null = todos los choferes

  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream =
      widget.viajesCol.orderBy('fecha', descending: true).limit(250).snapshots();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(
            child: CircularProgressIndicator(color: Color(0xFFF97316)),
          );
        }
        if (snap.hasError) {
          return Center(
            child: Text(
              'Error al cargar viajes por chofer: ${snap.error}',
              style: const TextStyle(color: Colors.redAccent),
            ),
          );
        }

        final docs = snap.data?.docs ?? [];
        final ahora = DateTime.now();

        final porChofer = <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
        for (final doc in docs) {
          final nombre = (doc.data()['driverName'] ?? 'Sin asignar').toString().trim();
          final clave = nombre.isEmpty ? 'Sin asignar' : nombre;
          porChofer.putIfAbsent(clave, () => []).add(doc);
        }

        final choferes = porChofer.keys.toList()..sort();
        final seleccionValida =
            _choferSeleccionado != null && porChofer.containsKey(_choferSeleccionado)
                ? _choferSeleccionado
                : null;

        final choferesVisibles =
            seleccionValida == null ? choferes : [seleccionValida];

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
              child: DropdownButtonFormField<String?>(
                initialValue: seleccionValida,
                dropdownColor: const Color(0xFF1E293B),
                decoration: const InputDecoration(
                  labelText: 'Filtrar por chofer (o ver todos)',
                  prefixIcon: Icon(Icons.person_search, color: Color(0xFFF97316)),
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Todos los choferes'),
                  ),
                  ...choferes.map(
                    (c) => DropdownMenuItem<String?>(
                      value: c,
                      child: Text('$c (${porChofer[c]!.length} viajes)'),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _choferSeleccionado = v),
              ),
            ),
            Expanded(
              child: choferesVisibles.isEmpty
                  ? const Center(
                      child: Text(
                        'Sin viajes de choferes registrados.',
                        style: TextStyle(color: Colors.white60),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                      itemCount: choferesVisibles.length,
                      itemBuilder: (context, i) {
                        final chofer = choferesVisibles[i];
                        final viajes = porChofer[chofer]!;

                        int enRuta = 0;
                        int pausas = 0;
                        int temasTotal = 0;
                        double ingresosSum = 0;
                        double egresosSum = 0;

                        for (final v in viajes) {
                          final d = v.data();
                          final etapa = _EtapaMonitoreo.fromData(d);
                          final horas = _calcularHorasMonitoreo(d, ahora);
                          if (etapa != _EtapaMonitoreo.finalizado) enRuta++;
                          if (etapa.esPausa) pausas++;
                          temasTotal += _detectarTemasViaje(d, horas).length;
                          ingresosSum += ((d['totalIngresos'] ?? 0) as num).toDouble();
                          egresosSum += ((d['totalGastos'] ?? 0) as num).toDouble();
                        }

                        return Card(
                          key: ValueKey('$chofer-${seleccionValida != null}'),
                          color: const Color(0xFF1E293B),
                          margin: const EdgeInsets.only(bottom: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: ExpansionTile(
                            initiallyExpanded: seleccionValida != null,
                            leading: CircleAvatar(
                              backgroundColor: const Color(0xFFF97316).withValues(alpha: 0.2),
                              child: Text(
                                chofer.isNotEmpty ? chofer[0].toUpperCase() : 'C',
                                style: const TextStyle(
                                  color: Color(0xFFF97316),
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            title: Text(
                              chofer,
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            subtitle: Text(
                              'Viajes: ${viajes.length}  •  En ruta: $enRuta  •  Pausas: $pausas  •  Temas: $temasTotal\n'
                              'Ingresos: ${widget.currency.format(ingresosSum)}  •  Egresos: ${widget.currency.format(egresosSum)}',
                              style: const TextStyle(fontSize: 12, color: Colors.white70),
                            ),
                            childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                            children: viajes.map((doc) {
                              final d = doc.data();
                              final etapa = _EtapaMonitoreo.fromData(d);
                              final horas = _calcularHorasMonitoreo(d, ahora);
                              final temas = _detectarTemasViaje(d, horas);
                              return _ViajeMonitoreoCard(
                                key: ValueKey(doc.id),
                                doc: doc,
                                data: d,
                                etapa: etapa,
                                horas: horas,
                                temas: temas,
                                monitorUser: widget.user,
                                currency: widget.currency,
                              );
                            }).toList(),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _StatBox extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _StatBox({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Column(
          children: [
            Text(label, style: const TextStyle(fontSize: 10.5, color: Colors.white60)),
            const SizedBox(height: 2),
            Text(
              value,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

class _ViajeMonitoreoCard extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final Map<String, dynamic> data;
  final _EtapaMonitoreo etapa;
  final _HorasMonitoreo horas;
  final List<String> temas;
  final AppUser monitorUser;
  final NumberFormat currency;

  const _ViajeMonitoreoCard({
    super.key,
    required this.doc,
    required this.data,
    required this.etapa,
    required this.horas,
    required this.temas,
    required this.monitorUser,
    required this.currency,
  });

  @override
  State<_ViajeMonitoreoCard> createState() => _ViajeMonitoreoCardState();
}

class _ViajeMonitoreoCardState extends State<_ViajeMonitoreoCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    )..repeat(reverse: true);
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.data;
    final folio = (d['folio'] ?? widget.doc.id).toString();
    final ruta = (d['origenDestino'] ?? '-').toString();
    final chofer = (d['driverName'] ?? 'Sin asignar').toString();
    final unidad = (d['unidadChofer'] ?? '-').toString();
    final fechaTs = d['fecha'] as Timestamp?;
    final fechaStr = fechaTs != null
        ? DateFormat('dd/MM/yyyy').format(fechaTs.toDate())
        : '-';

    final kmIni = ((d['odometerStart'] ?? 0) as num).toDouble();
    final kmFin = ((d['odometerEnd'] ?? 0) as num).toDouble();
    final kmRec = (kmFin > kmIni && kmIni > 0) ? (kmFin - kmIni) : 0.0;
    final litros = ((d['litrosDiesel'] ?? 0) as num).toDouble();
    final rendStr = (kmRec > 0 && litros > 0)
        ? '${(kmRec / litros).toStringAsFixed(2)} km/L'
        : kmRec > 0
            ? '${kmRec.toStringAsFixed(1)} km'
            : 'Sin km';

    final ingresos = ((d['totalIngresos'] ?? 0) as num).toDouble();
    final gastos = ((d['totalGastos'] ?? 0) as num).toDouble();
    final saldo = ingresos - gastos;

    final inicioUrl = (d['fuelEvidenceUrl'] ?? '').toString().trim();
    final entregaUrl = (d['deliveryEvidenceUrl'] ?? '').toString().trim();

    final tieneTema = widget.temas.isNotEmpty;
    final driverNotes = (d['driverNotes'] ?? '').toString().trim();
    final followUps = (d['monitoringFollowUps'] as List?) ?? const [];

    return Card(
      color: const Color(0xFF0F172A),
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: tieneTema
              ? Colors.redAccent.withValues(alpha: 0.75)
              : widget.etapa.esPausa
                  ? Colors.amberAccent.withValues(alpha: 0.7)
                  : Colors.white12,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '$folio • $ruta',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFFF97316),
                    ),
                  ),
                ),
                AnimatedBuilder(
                  animation: _pulseCtrl,
                  builder: (context, _) {
                    final scale = widget.etapa.esPausa
                        ? (0.96 + _pulseCtrl.value * 0.06)
                        : 1.0;
                    return Transform.scale(
                      scale: scale,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: widget.etapa.color.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: widget.etapa.color),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(widget.etapa.icon, size: 13, color: widget.etapa.color),
                            const SizedBox(width: 4),
                            Text(
                              widget.etapa.label.toUpperCase(),
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: widget.etapa.color,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Chofer: $chofer  •  $fechaStr',
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500),
            ),
            Text(
              'Unidad: $unidad  •  Combustible: $rendStr',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                _MiniTime(label: 'Ida', value: _fmtDuracion(widget.horas.ida), color: Colors.lightBlueAccent),
                const SizedBox(width: 6),
                _MiniTime(label: 'Regreso', value: _fmtDuracion(widget.horas.regreso), color: Colors.greenAccent),
                const SizedBox(width: 6),
                _MiniTime(label: 'Descanso', value: _fmtDuracion(widget.horas.descanso), color: Colors.amberAccent),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                Text(
                  'Ingresos: ${widget.currency.format(ingresos)}',
                  style: const TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                Text(
                  'Egresos: ${widget.currency.format(gastos)}',
                  style: const TextStyle(color: Colors.amberAccent, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                Text(
                  'Saldo: ${widget.currency.format(saldo)}',
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            if (inicioUrl.startsWith('http') || entregaUrl.startsWith('http')) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (inicioUrl.startsWith('http'))
                    _EvidenciaThumb(
                      url: inicioUrl,
                      titulo: '$folio • Tablero inicio',
                    ),
                  if (entregaUrl.startsWith('http'))
                    _EvidenciaThumb(
                      url: entregaUrl,
                      titulo: '$folio • Entrega / cierre',
                    ),
                ],
              ),
            ],
            if (tieneTema) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: widget.temas
                    .map(
                      (t) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.redAccent.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.redAccent.withValues(alpha: 0.6)),
                        ),
                        child: Text(
                          t,
                          style: const TextStyle(
                            color: Colors.redAccent,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
            if (driverNotes.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Nota chofer: $driverNotes',
                style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
              ),
            ],
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 6),
              title: const Text(
                'Ver ingresos, egresos y tickets',
                style: TextStyle(fontSize: 12.5, color: Colors.white70),
              ),
              children: [
                _MovimientosMonitoreo(
                  viajeRef: widget.doc.reference,
                  folio: folio,
                  currency: widget.currency,
                ),
              ],
            ),
            const SizedBox(height: 4),
            OutlinedButton.icon(
              onPressed: () => _abrirDialogoSeguimiento(context, folio),
              icon: const Icon(Icons.add_alert_outlined, size: 17),
              label: Text(
                followUps.isEmpty
                    ? 'Registrar seguimiento / tema'
                    : 'Seguimientos (${followUps.length})',
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFF97316),
                side: const BorderSide(color: Color(0xFFF97316)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _abrirDialogoSeguimiento(BuildContext context, String folio) {
    final notaCtrl = TextEditingController();
    String severidad = 'observacion';
    bool guardando = false;

    final followUps = (widget.data['monitoringFollowUps'] as List?)
            ?.map((e) => Map<String, dynamic>.from(e as Map))
            .toList() ??
        [];

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          title: Text('Monitoreo • $folio'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: severidad,
                    items: const [
                      DropdownMenuItem(value: 'observacion', child: Text('Observación normal')),
                      DropdownMenuItem(value: 'alerta', child: Text('Alerta / Retraso')),
                      DropdownMenuItem(value: 'critico', child: Text('Tema crítico / Falla')),
                    ],
                    onChanged: (v) => setModalState(() => severidad = v ?? 'observacion'),
                    decoration: const InputDecoration(
                      labelText: 'Tipo de reporte',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: notaCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: 'Detalle del seguimiento o incidencia',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (followUps.isNotEmpty) ...[
                    const Text(
                      'Historial de monitoreo',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    ...followUps.reversed.map((item) {
                      final resuelto = item['resolved'] == true;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.black26,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${(item['severity'] ?? 'nota').toString().toUpperCase()} • ${item['byName'] ?? 'Monitoreo'}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: resuelto ? Colors.greenAccent : Colors.amberAccent,
                                    ),
                                  ),
                                  Text(
                                    '${item['note'] ?? ''}',
                                    style: const TextStyle(fontSize: 12.5),
                                  ),
                                ],
                              ),
                            ),
                            if (!resuelto)
                              TextButton(
                                onPressed: () async {
                                  final actualizados = followUps.map((e) {
                                    if (identical(e, item)) {
                                      return {...e, 'resolved': true};
                                    }
                                    return e;
                                  }).toList();
                                  try {
                                    await widget.doc.reference.update({
                                      'monitoringFollowUps': actualizados,
                                      'updatedAt': FieldValue.serverTimestamp(),
                                    });
                                    if (ctx.mounted) Navigator.pop(ctx);
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('No se pudo cerrar: $e')),
                                      );
                                    }
                                  }
                                },
                                child: const Text('Cerrar'),
                              ),
                          ],
                        ),
                      );
                    }),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFF97316),
                foregroundColor: Colors.white,
              ),
              onPressed: guardando
                  ? null
                  : () async {
                      final texto = notaCtrl.text.trim();
                      if (texto.isEmpty) return;
                      setModalState(() => guardando = true);
                      try {
                        final nuevaEntrada = {
                          'note': texto,
                          'severity': severidad,
                          'resolved': severidad == 'observacion',
                          'byUid': widget.monitorUser.uid,
                          'byName': widget.monitorUser.name,
                          'createdAt': Timestamp.now(),
                        };
                        await widget.doc.reference.update({
                          'monitoringFollowUps': FieldValue.arrayUnion([nuevaEntrada]),
                          'updatedAt': FieldValue.serverTimestamp(),
                        });
                        if (ctx.mounted) Navigator.pop(ctx);
                      } catch (e) {
                        if (ctx.mounted) setModalState(() => guardando = false);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('No se pudo guardar: $e')),
                          );
                        }
                      }
                    },
              child: Text(guardando ? 'Guardando...' : 'Guardar'),
            ),
          ],
        ),
      ),
    );
  }
}

class _EvidenciaThumb extends StatelessWidget {
  final String url;
  final String titulo;

  const _EvidenciaThumb({required this.url, required this.titulo});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => _verImagenCompleta(context, url, titulo),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.network(
              url,
              width: 44,
              height: 44,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => const SizedBox(
                width: 44,
                height: 44,
                child: Icon(Icons.broken_image, size: 20),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            titulo.split('•').last.trim(),
            style: const TextStyle(
              fontSize: 11.5,
              color: Color(0xFFF97316),
              decoration: TextDecoration.underline,
            ),
          ),
        ],
      ),
    );
  }
}

class _MovimientosMonitoreo extends StatelessWidget {
  final DocumentReference<Map<String, dynamic>> viajeRef;
  final String folio;
  final NumberFormat currency;

  const _MovimientosMonitoreo({
    required this.viajeRef,
    required this.folio,
    required this.currency,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: viajeRef.collection('gastos_truck').orderBy('fecha', descending: true).snapshots(),
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: LinearProgressIndicator(color: Color(0xFFF97316)),
          );
        }
        final docs = snap.data!.docs;
        if (docs.isEmpty) {
          return const Text(
            'Sin ingresos ni egresos registrados.',
            style: TextStyle(fontSize: 12, color: Colors.white54),
          );
        }

        return Column(
          children: docs.map((d) {
            final gd = d.data();
            final esIngreso = (gd['tipo'] ?? 'gasto').toString() == 'aportacion';
            final monto = ((gd['monto'] ?? 0) as num).toDouble();
            final url = _urlComprobante(gd);
            final concepto = (gd['concepto'] ?? '-').toString();

            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  if (url != null)
                    GestureDetector(
                      onTap: () => _verImagenCompleta(context, url, '$folio • $concepto'),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.network(
                          url,
                          width: 40,
                          height: 40,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const Icon(Icons.broken_image, size: 20),
                        ),
                      ),
                    )
                  else
                    Icon(
                      esIngreso ? Icons.arrow_downward : Icons.receipt_long,
                      size: 20,
                      color: esIngreso ? Colors.greenAccent : Colors.amberAccent,
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(concepto, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                        Text(
                          '${esIngreso ? 'Ingreso/Anticipo' : 'Egreso'} • ${gd['formaPago'] ?? '-'} • ${gd['personaPago'] ?? '-'}',
                          style: const TextStyle(fontSize: 10.5, color: Colors.white60),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '${esIngreso ? '+' : '-'}${currency.format(monto)}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: esIngreso ? Colors.greenAccent : Colors.amberAccent,
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        );
      },
    );
  }
}

class _MiniTime extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MiniTime({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            Text(label, style: const TextStyle(fontSize: 10, color: Colors.white54)),
            Text(
              value,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================================
// 3. UNIDADES (SOLO LECTURA — SIN EDITAR NI BORRAR)
// ============================================================================
class _UnidadesSoloLecturaTab extends StatelessWidget {
  final CollectionReference<Map<String, dynamic>> vehiclesCol;

  const _UnidadesSoloLecturaTab({required this.vehiclesCol});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: vehiclesCol.snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(child: Text('Error al cargar unidades: ${snap.error}'));
        }
        if (!snap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final docs = snap.data!.docs;
        if (docs.isEmpty) {
          return const Center(
            child: Text('No hay unidades registradas.', style: TextStyle(color: Colors.white60)),
          );
        }

        final vehicles = docs.map(Vehicle.fromDoc).toList();
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: vehicles.length,
          itemBuilder: (context, i) {
            final v = vehicles[i];
            final poliza = v.insurancePolicy.isNotEmpty ? 'Póliza: ${v.insurancePolicy}' : 'Sin póliza';
            final refNote = v.unitObservations.isNotEmpty ? ' • Ref: ${v.unitObservations}' : '';
            final chofer = (v.assignedDriverName ?? '').isNotEmpty
                ? ' • Chofer: ${v.assignedDriverName}'
                : '';

            return Card(
              color: const Color(0xFF1E293B),
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(
                  Icons.local_shipping,
                  color: v.active ? Colors.greenAccent : Colors.white38,
                ),
                title: Text(
                  v.displayName,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  '$poliza$refNote$chofer',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
                trailing: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: v.active
                        ? Colors.green.withValues(alpha: 0.18)
                        : Colors.white12,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    v.active ? 'ACTIVA' : 'INACTIVA',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.bold,
                      color: v.active ? Colors.greenAccent : Colors.white54,
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}