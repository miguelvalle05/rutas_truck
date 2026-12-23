import 'dart:async';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../models/app_user.dart';
import '../../models/viaje_truck.dart';
import '../../services/auth_service.dart';

final List<TextInputFormatter> _decimalFormatters = [
  TextInputFormatter.withFunction((anterior, nuevo) {
    final valido = RegExp(r'^[\d,]*\.?\d{0,2}$').hasMatch(nuevo.text);
    return valido ? nuevo : anterior;
  }),
];

double? _leerNumero(String texto) =>
    double.tryParse(texto.replaceAll(RegExp(r'[\s,$]'), ''));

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

// ============================================================================
// ETAPAS OPERATIVAS DEL CHOFER
// ============================================================================
enum EtapaOperativa {
  asignado('asignado', 'Asignado', Icons.assignment_ind),
  porCarga('por_carga', 'Por carga / Cargando', Icons.inventory_2),
  ida('ida', 'Trayecto ida', Icons.local_shipping),
  descansoIda('descanso_ida', 'Pausa ida', Icons.pause_circle_filled),
  entrega('entrega', 'Dejando carga', Icons.where_to_vote),
  regreso('regreso', 'Regreso', Icons.keyboard_return),
  descansoRegreso('descanso_regreso', 'Pausa regreso', Icons.pause_circle_filled),
  finalizado('finalizado', 'Finalizado', Icons.check_circle);

  final String code;
  final String label;
  final IconData icon;

  const EtapaOperativa(this.code, this.label, this.icon);

  bool get esPausa => this == descansoIda || this == descansoRegreso;

  static EtapaOperativa fromCode(String? code, TruckTripStatus status) {
    if (status == TruckTripStatus.completed) return EtapaOperativa.finalizado;
    return EtapaOperativa.values.firstWhere(
      (e) => e.code == code,
      orElse: () => status == TruckTripStatus.inProgress
          ? EtapaOperativa.ida
          : EtapaOperativa.asignado,
    );
  }
}

class _ResumenHoras {
  final Duration ida;
  final Duration regreso;
  final Duration descanso;

  const _ResumenHoras({
    required this.ida,
    required this.regreso,
    required this.descanso,
  });

  Duration get total => ida + regreso + descanso;
}

String _fmtHoras(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).abs();
  return '${h}h ${m.toString().padLeft(2, '0')}m';
}

_ResumenHoras _calcularHoras(Map<String, dynamic> data, DateTime ahora) {
  final rawTramos = data['tramosEtapas'];
  Duration ida = Duration.zero;
  Duration regreso = Duration.zero;
  Duration descanso = Duration.zero;

  if (rawTramos is List) {
    for (final item in rawTramos) {
      if (item is! Map) continue;
      final etapa = item['etapa'] as String? ?? '';
      final inicioTs = item['inicio'];
      final finTs = item['fin'];
      if (inicioTs is! Timestamp) continue;
      final inicio = inicioTs.toDate();
      final fin = finTs is Timestamp ? finTs.toDate() : ahora;
      if (fin.isBefore(inicio)) continue;
      final diff = fin.difference(inicio);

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
  }
  return _ResumenHoras(ida: ida, regreso: regreso, descanso: descanso);
}

// ============================================================================
// SCREEN PRINCIPAL
// ============================================================================
class DriverHomeScreen extends StatefulWidget {
  final AppUser user;

  const DriverHomeScreen({super.key, required this.user});

  @override
  State<DriverHomeScreen> createState() => _DriverHomeScreenState();
}

class _DriverHomeScreenState extends State<DriverHomeScreen> {
  static const Color _bgDark = Color(0xFF0F172A);
  static const Color _cardDark = Color(0xFF1E293B);
  static const Color _accentOrange = Color(0xFFF97316);

  int _currentIndex = 0;

  final _db = FirebaseFirestore.instance;
  final _currency = NumberFormat.currency(locale: 'es_MX', symbol: '\$');

  CollectionReference<Map<String, dynamic>> get _viajesCol =>
      _db.collection('viajes_truck');

  @override
  Widget build(BuildContext context) {
    final pages = [
      _ViajesActivosTab(
        viajesCol: _viajesCol,
        user: widget.user,
        currency: _currency,
      ),
      _HistorialChoferTab(
        viajesCol: _viajesCol,
        user: widget.user,
        currency: _currency,
      ),
    ];

    return Scaffold(
      backgroundColor: _bgDark,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Operador • Rutas Truck', style: TextStyle(fontSize: 17)),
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
          NavigationDestination(
            icon: Icon(Icons.local_shipping_outlined),
            label: 'Mi Viaje',
          ),
          NavigationDestination(
            icon: Icon(Icons.history),
            label: 'Historial',
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// SUBIR FOTO DE EVIDENCIA
// ============================================================================
Future<String> _subirFotoEvidencia({
  required String driverId,
  required String folio,
  required String nombreArchivo,
  required XFile file,
}) async {
  final Uint8List bytes = await file.readAsBytes();
  final safeFolio = folio.replaceAll(RegExp(r'[^\w\-]'), '_');

  final ref = FirebaseStorage.instance
      .ref()
      .child('evidencias_truck/$driverId/$safeFolio/$nombreArchivo.jpg');

  await ref.putData(bytes, SettableMetadata(contentType: 'image/jpeg'));
  return ref.getDownloadURL();
}

// ============================================================================
// MODAL CENTRADO
// ============================================================================
Future<T?> _mostrarModalCentrado<T>(
  BuildContext context, {
  required Widget child,
}) {
  return showDialog<T>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => Dialog(
      backgroundColor: const Color(0xFF1E293B),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    ),
  );
}

// ============================================================================
// 1. VIAJES ASIGNADOS / EN RUTA
// ============================================================================
class _ViajesActivosTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final AppUser user;
  final NumberFormat currency;

  const _ViajesActivosTab({
    required this.viajesCol,
    required this.user,
    required this.currency,
  });

  @override
  State<_ViajesActivosTab> createState() => _ViajesActivosTabState();
}

class _ViajesActivosTabState extends State<_ViajesActivosTab> {
  late Stream<QuerySnapshot<Map<String, dynamic>>> _stream;

  @override
  void initState() {
    super.initState();
    _stream = _buildStream();
  }

  @override
  void didUpdateWidget(covariant _ViajesActivosTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.user.uid != widget.user.uid ||
        oldWidget.viajesCol != widget.viajesCol) {
      _stream = _buildStream();
    }
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> _buildStream() {
    return widget.viajesCol
        .where('driverId', isEqualTo: widget.user.uid)
        .where(
          'status',
          whereIn: [
            TruckTripStatus.pending.code,
            TruckTripStatus.inProgress.code,
          ],
        )
        .snapshots();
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
                'Error al cargar viajes: ${snap.error}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.redAccent),
              ),
            ),
          );
        }

        final docs = snap.data?.docs ?? [];
        if (docs.isEmpty) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle_outline, size: 56, color: Colors.white38),
                  SizedBox(height: 12),
                  Text(
                    'No tienes viajes pendientes asignados.',
                    style: TextStyle(color: Colors.white70, fontSize: 16),
                  ),
                ],
              ),
            ),
          );
        }

        docs.sort((a, b) {
          final fa = (a.data()['fecha'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
          final fb = (b.data()['fecha'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
          return fb.compareTo(fa);
        });

        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: docs.length,
          itemBuilder: (context, i) => _ViajeActivoCard(
            key: ValueKey(docs[i].id),
            doc: docs[i],
            driverUid: widget.user.uid,
            driverName: widget.user.name,
            currency: widget.currency,
          ),
        );
      },
    );
  }
}

// ============================================================================
// TARJETA DE VIAJE CON ANIMACIÓN DE ETAPA + PAUSA + HORAS
// ============================================================================
class _ViajeActivoCard extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final String driverUid;
  final String driverName;
  final NumberFormat currency;

  const _ViajeActivoCard({
    super.key,
    required this.doc,
    required this.driverUid,
    required this.driverName,
    required this.currency,
  });

  @override
  State<_ViajeActivoCard> createState() => _ViajeActivoCardState();
}

class _ViajeActivoCardState extends State<_ViajeActivoCard>
    with SingleTickerProviderStateMixin {
  Timer? _ticker;
  late final AnimationController _pulseCtrl;
  bool _actualizandoEtapa = false;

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

  Future<void> _cambiarEtapa(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data,
    EtapaOperativa nuevaEtapa,
  ) async {
    if (_actualizandoEtapa) return;
    setState(() => _actualizandoEtapa = true);

    try {
      final ahora = Timestamp.now();
      final tramos = List<Map<String, dynamic>>.from(
        (data['tramosEtapas'] as List?)?.map((e) => Map<String, dynamic>.from(e as Map)) ?? [],
      );

      if (tramos.isNotEmpty && tramos.last['fin'] == null) {
        tramos.last['fin'] = ahora;
      }

      tramos.add({
        'etapa': nuevaEtapa.code,
        'inicio': ahora,
        'fin': null,
      });

      await ref.update({
        'status': TruckTripStatus.inProgress.code,
        'etapaActual': nuevaEtapa.code,
        'tramosEtapas': tramos,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo cambiar la etapa: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _actualizandoEtapa = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.doc.data();
    final viaje = ViajeTruck.fromDoc(widget.doc);
    final ref = widget.doc.reference;

    final bool enRuta = viaje.status == TruckTripStatus.inProgress;
    final etapa = EtapaOperativa.fromCode(
      data['etapaActual'] as String?,
      viaje.status,
    );
    final horas = _calcularHoras(data, DateTime.now());
    final fechaStr = DateFormat('dd/MM/yyyy').format(viaje.fecha);

    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  viaje.folio,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFFF97316),
                  ),
                ),
                _BadgeEtapaAnimado(etapa: etapa, pulse: _pulseCtrl),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              viaje.origenDestino,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Fecha: $fechaStr  •  Cliente: ${viaje.cliente}',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
            Text(
              'Unidad: ${viaje.unidadChofer}',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
            if (viaje.odometerStart != null)
              Text(
                'Km Inicio: ${viaje.odometerStart} km',
                style: const TextStyle(color: Colors.greenAccent, fontSize: 13),
              ),
            if (viaje.notasAdmin.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Indicaciones: ${viaje.notasAdmin}',
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ),
            ],
            const SizedBox(height: 12),
            _StepperEtapasAnimado(etapaActual: etapa, pulse: _pulseCtrl),
            const SizedBox(height: 12),
            _PanelHoras(horas: horas),
            const SizedBox(height: 10),
            _MovimientosViaje(viajeRef: ref, currency: widget.currency),
            const SizedBox(height: 14),

            if (!enRuta)
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF97316),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => _mostrarDialogoIniciarViaje(context, viaje, ref),
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Tomar Viaje / Ir por Carga (Km + Foto)'),
              )
            else ...[
              _BotonesTransicionEtapa(
                etapa: etapa,
                cargando: _actualizandoEtapa,
                onCambiar: (nueva) => _cambiarEtapa(ref, data, nueva),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFF97316),
                  side: const BorderSide(color: Color(0xFFF97316)),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => _mostrarModalAgregarGasto(context, viaje, ref),
                icon: const Icon(Icons.receipt_long),
                label: const Text('Registrar Gasto (Diésel, Comida, Otro)'),
              ),
              const SizedBox(height: 8),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green.shade700,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => _mostrarDialogoFinalizarViaje(
                  context,
                  viaje,
                  ref,
                  data,
                ),
                icon: const Icon(Icons.flag_rounded),
                label: const Text('Finalizar Viaje'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _mostrarDialogoIniciarViaje(
    BuildContext context,
    ViajeTruck viaje,
    DocumentReference<Map<String, dynamic>> ref,
  ) {
    final kmCtrl = TextEditingController();
    XFile? fotoTablero;
    bool guardando = false;
    String? error;

    _mostrarModalCentrado(
      context,
      child: StatefulBuilder(
        builder: (ctx, setModalState) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Tomar Viaje • ${viaje.folio}',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: guardando ? null : () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: kmCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: _decimalFormatters,
                decoration: const InputDecoration(
                  labelText: 'Kilometraje de inicio',
                  suffixText: 'km',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.speed),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: guardando
                    ? null
                    : () async {
                        final img = await ImagePicker().pickImage(
                          source: ImageSource.camera,
                          imageQuality: 70,
                        );
                        if (img != null && ctx.mounted) {
                          setModalState(() => fotoTablero = img);
                        }
                      },
                icon: Icon(
                  fotoTablero == null ? Icons.camera_alt : Icons.check_circle,
                  color: fotoTablero == null
                      ? const Color(0xFFF97316)
                      : Colors.greenAccent,
                ),
                label: Text(
                  fotoTablero == null
                      ? 'Tomar foto de tablero'
                      : 'Foto capturada: ${fotoTablero!.name}',
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(error!, style: const TextStyle(color: Colors.redAccent)),
                ),
              const SizedBox(height: 16),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF97316),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: guardando
                    ? null
                    : () async {
                        final km = _leerNumero(kmCtrl.text);
                        if (km == null || km <= 0) {
                          setModalState(() => error = 'Ingresa el kilometraje inicial.');
                          return;
                        }
                        if (fotoTablero == null) {
                          setModalState(() => error = 'Toma la foto del tablero.');
                          return;
                        }

                        setModalState(() {
                          guardando = true;
                          error = null;
                        });

                        try {
                          final url = await _subirFotoEvidencia(
                            driverId: widget.driverUid,
                            folio: viaje.folio,
                            nombreArchivo:
                                'inicio_tablero_${DateTime.now().millisecondsSinceEpoch}',
                            file: fotoTablero!,
                          );

                          final ahora = Timestamp.now();
                          await ref.update({
                            'status': TruckTripStatus.inProgress.code,
                            'etapaActual': EtapaOperativa.porCarga.code,
                            'tramosEtapas': [
                              {
                                'etapa': EtapaOperativa.porCarga.code,
                                'inicio': ahora,
                                'fin': null,
                              }
                            ],
                            'odometerStart': km,
                            'fuelEvidenceUrl': url,
                            'startedAt': FieldValue.serverTimestamp(),
                            'updatedAt': FieldValue.serverTimestamp(),
                          });

                          if (ctx.mounted) Navigator.pop(ctx);
                        } catch (e) {
                          if (ctx.mounted) {
                            setModalState(() {
                              guardando = false;
                              error = 'Error: $e';
                            });
                          }
                        }
                      },
                child: Text(guardando ? 'Subiendo...' : 'Iniciar (Ir por carga)'),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(kmCtrl.dispose);
  }

  void _mostrarModalAgregarGasto(
    BuildContext context,
    ViajeTruck viaje,
    DocumentReference<Map<String, dynamic>> ref,
  ) {
    String conceptoTipo = 'Diésel';
    String formaPago = 'Efectivo';
    final detalleCtrl = TextEditingController();
    final montoCtrl = TextEditingController();
    XFile? fotoTicket;
    bool guardando = false;
    String? error;

    _mostrarModalCentrado(
      context,
      child: StatefulBuilder(
        builder: (ctx, setModalState) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Registrar Gasto • ${viaje.folio}',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: guardando ? null : () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: conceptoTipo,
                items: const [
                  DropdownMenuItem(value: 'Diésel', child: Text('Diésel')),
                  DropdownMenuItem(value: 'Comidas', child: Text('Comidas')),
                  DropdownMenuItem(value: 'Casetas', child: Text('Casetas')),
                  DropdownMenuItem(value: 'Maniobra', child: Text('Maniobra')),
                  DropdownMenuItem(value: 'Otro', child: Text('Otro gasto')),
                ],
                onChanged: (v) => setModalState(() => conceptoTipo = v ?? 'Diésel'),
                decoration: const InputDecoration(
                  labelText: 'Tipo de gasto',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: formaPago,
                      items: const [
                        DropdownMenuItem(value: 'Efectivo', child: Text('Efectivo')),
                        DropdownMenuItem(value: 'Transferencia', child: Text('Transferencia')),
                        DropdownMenuItem(value: 'Tarjeta / TAG', child: Text('Tarjeta / TAG')),
                      ],
                      isExpanded: true,
                      onChanged: (v) => setModalState(() => formaPago = v ?? 'Efectivo'),
                      decoration: const InputDecoration(
                        labelText: 'Forma de pago',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 124,
                    child: TextField(
                      controller: montoCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: _decimalFormatters,
                      decoration: const InputDecoration(
                        labelText: 'Monto',
                        prefixText: '\$ ',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: detalleCtrl,
                decoration: const InputDecoration(
                  labelText: 'Descripción / Nota (litros, lugar...)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: guardando
                    ? null
                    : () async {
                        final img = await ImagePicker().pickImage(
                          source: ImageSource.camera,
                          imageQuality: 65,
                        );
                        if (img != null && ctx.mounted) {
                          setModalState(() => fotoTicket = img);
                        }
                      },
                icon: Icon(
                  fotoTicket == null ? Icons.camera_alt : Icons.check_circle,
                  color: fotoTicket == null
                      ? const Color(0xFFF97316)
                      : Colors.greenAccent,
                ),
                label: Text(
                  fotoTicket == null ? 'Foto del ticket (opcional)' : 'Ticket adjunto',
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(error!, style: const TextStyle(color: Colors.redAccent)),
                ),
              const SizedBox(height: 14),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF97316),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: guardando
                    ? null
                    : () async {
                        final monto = _leerNumero(montoCtrl.text);
                        if (monto == null || monto <= 0) {
                          setModalState(() => error = 'Ingresa un monto válido.');
                          return;
                        }
                        setModalState(() {
                          guardando = true;
                          error = null;
                        });
                        try {
                          String ticketUrl = '';
                          if (fotoTicket != null) {
                            ticketUrl = await _subirFotoEvidencia(
                              driverId: widget.driverUid,
                              folio: viaje.folio,
                              nombreArchivo:
                                  'gasto_${DateTime.now().millisecondsSinceEpoch}',
                              file: fotoTicket!,
                            );
                          }
                          final conceptoFinal = detalleCtrl.text.trim().isEmpty
                              ? conceptoTipo
                              : '$conceptoTipo - ${detalleCtrl.text.trim()}';

                          final gasto = GastoTruck(
                            id: '',
                            tipo: GastoTruckTipo.gasto,
                            personaPago: widget.driverName,
                            formaPago: formaPago,
                            concepto: conceptoFinal,
                            monto: monto,
                            comprobanteUrl: ticketUrl,
                            fecha: DateTime.now(),
                            createdBy: widget.driverUid,
                          );

                          final batch = FirebaseFirestore.instance.batch();
                          batch.set(ref.collection('gastos_truck').doc(), {
                            ...gasto.toMap(),
                            'driverId': widget.driverUid,
                            'folio': viaje.folio,
                          });
                          batch.update(ref, {
                            'totalGastos': FieldValue.increment(monto),
                            'utilidadNeta': FieldValue.increment(-monto),
                            'updatedAt': FieldValue.serverTimestamp(),
                          });
                          await batch.commit();
                          if (ctx.mounted) Navigator.pop(ctx);
                        } catch (e) {
                          if (ctx.mounted) {
                            setModalState(() {
                              guardando = false;
                              error = 'Error: $e';
                            });
                          }
                        }
                      },
                child: Text(guardando ? 'Guardando...' : 'Guardar Gasto'),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      detalleCtrl.dispose();
      montoCtrl.dispose();
    });
  }

  void _mostrarDialogoFinalizarViaje(
    BuildContext context,
    ViajeTruck viaje,
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data,
  ) {
    final kmFinCtrl = TextEditingController();
    final comentariosCtrl = TextEditingController();
    XFile? fotoEntrega;
    bool guardando = false;
    String? error;
    final double? kmInicio = viaje.odometerStart;

    _mostrarModalCentrado(
      context,
      child: StatefulBuilder(
        builder: (ctx, setModalState) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Finalizar Viaje • ${viaje.folio}',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: guardando ? null : () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: kmFinCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: _decimalFormatters,
                decoration: InputDecoration(
                  labelText: 'Kilometraje final (Inicio: ${kmInicio ?? 0} km)',
                  suffixText: 'km',
                  border: const OutlineInputBorder(),
                  prefixIcon: const Icon(Icons.speed),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: comentariosCtrl,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Comentarios / Incidencias de la entrega',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: guardando
                    ? null
                    : () async {
                        final img = await ImagePicker().pickImage(
                          source: ImageSource.camera,
                          imageQuality: 70,
                        );
                        if (img != null && ctx.mounted) {
                          setModalState(() => fotoEntrega = img);
                        }
                      },
                icon: Icon(
                  fotoEntrega == null ? Icons.camera_alt : Icons.check_circle,
                  color: fotoEntrega == null
                      ? const Color(0xFFF97316)
                      : Colors.greenAccent,
                ),
                label: Text(
                  fotoEntrega == null ? 'Foto tablero / entrega (opcional)' : 'Evidencia lista',
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(error!, style: const TextStyle(color: Colors.redAccent)),
                ),
              const SizedBox(height: 14),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green.shade700,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: guardando
                    ? null
                    : () async {
                        final kmFin = _leerNumero(kmFinCtrl.text);
                        if (kmFin == null ||
                            kmFin <= 0 ||
                            (kmInicio != null && kmFin < kmInicio)) {
                          setModalState(
                            () => error =
                                'El kilometraje final debe ser mayor o igual al inicial.',
                          );
                          return;
                        }
                        setModalState(() {
                          guardando = true;
                          error = null;
                        });
                        try {
                          String entregaUrl = '';
                          if (fotoEntrega != null) {
                            entregaUrl = await _subirFotoEvidencia(
                              driverId: widget.driverUid,
                              folio: viaje.folio,
                              nombreArchivo:
                                  'fin_entrega_${DateTime.now().millisecondsSinceEpoch}',
                              file: fotoEntrega!,
                            );
                          }

                          final ahora = Timestamp.now();
                          final tramos = List<Map<String, dynamic>>.from(
                            (data['tramosEtapas'] as List?)
                                    ?.map((e) => Map<String, dynamic>.from(e as Map)) ??
                                [],
                          );
                          if (tramos.isNotEmpty && tramos.last['fin'] == null) {
                            tramos.last['fin'] = ahora;
                          }
                          final horas = _calcularHoras(data, ahora.toDate());

                          await ref.update({
                            'status': TruckTripStatus.completed.code,
                            'etapaActual': EtapaOperativa.finalizado.code,
                            'tramosEtapas': tramos,
                            'horasIdaMin': horas.ida.inMinutes,
                            'horasRegresoMin': horas.regreso.inMinutes,
                            'horasDescansoMin': horas.descanso.inMinutes,
                            'odometerEnd': kmFin,
                            'deliveryEvidenceUrl': entregaUrl,
                            'driverNotes': comentariosCtrl.text.trim(),
                            'completedAt': FieldValue.serverTimestamp(),
                            'updatedAt': FieldValue.serverTimestamp(),
                          });

                          if (ctx.mounted) Navigator.pop(ctx);
                        } catch (e) {
                          if (ctx.mounted) {
                            setModalState(() {
                              guardando = false;
                              error = 'Error: $e';
                            });
                          }
                        }
                      },
                child: Text(guardando ? 'Finalizando...' : 'Confirmar Fin de Viaje'),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      kmFinCtrl.dispose();
      comentariosCtrl.dispose();
    });
  }
}

// ============================================================================
// BADGE ANIMADO (MARCA PAUSA EN TRAYECTO)
// ============================================================================
class _BadgeEtapaAnimado extends StatelessWidget {
  final EtapaOperativa etapa;
  final AnimationController pulse;

  const _BadgeEtapaAnimado({required this.etapa, required this.pulse});

  @override
  Widget build(BuildContext context) {
    final esPausa = etapa.esPausa;
    final bg = esPausa
        ? Colors.amber.shade800
        : etapa == EtapaOperativa.asignado
            ? Colors.blueGrey.shade700
            : Colors.green.shade700;

    return AnimatedBuilder(
      animation: pulse,
      builder: (context, child) {
        final scale = esPausa ? (0.97 + pulse.value * 0.05) : 1.0;
        return Transform.scale(
          scale: scale,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(20),
              border: esPausa
                  ? Border.all(color: Colors.amberAccent, width: 1.4)
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(etapa.icon, size: 14, color: Colors.white),
                const SizedBox(width: 5),
                Text(
                  etapa.label.toUpperCase(),
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ============================================================================
// STEPPER ANIMADO DE ETAPAS
// ============================================================================
class _StepperEtapasAnimado extends StatelessWidget {
  final EtapaOperativa etapaActual;
  final AnimationController pulse;

  const _StepperEtapasAnimado({
    required this.etapaActual,
    required this.pulse,
  });

  static const _orden = [
    EtapaOperativa.porCarga,
    EtapaOperativa.ida,
    EtapaOperativa.entrega,
    EtapaOperativa.regreso,
    EtapaOperativa.finalizado,
  ];

  int _indiceVisual() {
    switch (etapaActual) {
      case EtapaOperativa.asignado:
        return -1;
      case EtapaOperativa.porCarga:
        return 0;
      case EtapaOperativa.ida:
      case EtapaOperativa.descansoIda:
        return 1;
      case EtapaOperativa.entrega:
        return 2;
      case EtapaOperativa.regreso:
      case EtapaOperativa.descansoRegreso:
        return 3;
      case EtapaOperativa.finalizado:
        return 4;
    }
  }

  @override
  Widget build(BuildContext context) {
    final idx = _indiceVisual();
    final enPausa = etapaActual.esPausa;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: enPausa ? Colors.amberAccent.withValues(alpha: 0.7) : Colors.white12,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: List.generate(_orden.length, (i) {
              final e = _orden[i];
              final activa = i == idx;
              final completada = i < idx;

              return Expanded(
                child: Column(
                  children: [
                    AnimatedBuilder(
                      animation: pulse,
                      builder: (context, _) {
                        final glow = activa ? (0.35 + pulse.value * 0.45) : 0.0;
                        final color = activa
                            ? (enPausa ? Colors.amber : const Color(0xFFF97316))
                            : completada
                                ? Colors.greenAccent
                                : Colors.white24;
                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 280),
                          width: activa ? 30 : 24,
                          height: activa ? 30 : 24,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: color.withValues(alpha: activa ? 0.22 : 0.14),
                            border: Border.all(color: color, width: activa ? 2 : 1),
                            boxShadow: activa
                                ? [
                                    BoxShadow(
                                      color: color.withValues(alpha: glow),
                                      blurRadius: 10,
                                      spreadRadius: 1,
                                    ),
                                  ]
                                : null,
                          ),
                          child: Icon(
                            activa && enPausa ? Icons.pause : e.icon,
                            size: activa ? 16 : 13,
                            color: color,
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 4),
                    Text(
                      e == EtapaOperativa.porCarga
                          ? 'Carga'
                          : e == EtapaOperativa.ida
                              ? 'Ida'
                              : e == EtapaOperativa.entrega
                                  ? 'Entrega'
                                  : e == EtapaOperativa.regreso
                                      ? 'Regreso'
                                      : 'Fin',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: activa ? FontWeight.bold : FontWeight.normal,
                        color: activa ? Colors.white : Colors.white54,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ),
          if (enPausa) ...[
            const SizedBox(height: 8),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Text(
                'En descanso / pausa en trayecto — cronómetro de conducción pausado',
                key: ValueKey(etapaActual.code),
                style: const TextStyle(
                  color: Colors.amberAccent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ============================================================================
// PANEL DE HORAS (IDA / REGRESO / DESCANSO)
// ============================================================================
class _PanelHoras extends StatelessWidget {
  final _ResumenHoras horas;

  const _PanelHoras({required this.horas});

  @override
  Widget build(BuildContext context) {
    Widget chip(String titulo, Duration d, Color color) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
          decoration: BoxDecoration(
            color: const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Column(
            children: [
              Text(titulo, style: const TextStyle(fontSize: 10.5, color: Colors.white60)),
              const SizedBox(height: 2),
              Text(
                _fmtHoras(d),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        chip('Ida', horas.ida, Colors.lightBlueAccent),
        const SizedBox(width: 6),
        chip('Regreso', horas.regreso, Colors.greenAccent),
        const SizedBox(width: 6),
        chip('Descanso', horas.descanso, Colors.amberAccent),
      ],
    );
  }
}

// ============================================================================
// BOTONES DE AVANCE / PAUSA POR ETAPA
// ============================================================================
class _BotonesTransicionEtapa extends StatelessWidget {
  final EtapaOperativa etapa;
  final bool cargando;
  final ValueChanged<EtapaOperativa> onCambiar;

  const _BotonesTransicionEtapa({
    required this.etapa,
    required this.cargando,
    required this.onCambiar,
  });

  @override
  Widget build(BuildContext context) {
    final List<Widget> btns = [];

    switch (etapa) {
      case EtapaOperativa.porCarga:
        btns.add(
          _btn('Iniciar trayecto de ida', Icons.alt_route, const Color(0xFFF97316),
              () => onCambiar(EtapaOperativa.ida)),
        );
        break;
      case EtapaOperativa.ida:
        btns.add(
          _btn('Pausar / Descanso en ida', Icons.pause_circle, Colors.amber.shade700,
              () => onCambiar(EtapaOperativa.descansoIda)),
        );
        btns.add(
          _btn('Llegué a dejar carga', Icons.where_to_vote, Colors.blue.shade700,
              () => onCambiar(EtapaOperativa.entrega)),
        );
        break;
      case EtapaOperativa.descansoIda:
        btns.add(
          _btn('Reanudar trayecto de ida', Icons.play_arrow, Colors.green.shade700,
              () => onCambiar(EtapaOperativa.ida)),
        );
        break;
      case EtapaOperativa.entrega:
        btns.add(
          _btn('Iniciar regreso', Icons.keyboard_return, const Color(0xFFF97316),
              () => onCambiar(EtapaOperativa.regreso)),
        );
        break;
      case EtapaOperativa.regreso:
        btns.add(
          _btn('Pausar / Descanso en regreso', Icons.pause_circle, Colors.amber.shade700,
              () => onCambiar(EtapaOperativa.descansoRegreso)),
        );
        break;
      case EtapaOperativa.descansoRegreso:
        btns.add(
          _btn('Reanudar regreso', Icons.play_arrow, Colors.green.shade700,
              () => onCambiar(EtapaOperativa.regreso)),
        );
        break;
      case EtapaOperativa.asignado:
      case EtapaOperativa.finalizado:
        break;
    }

    if (btns.isEmpty) return const SizedBox.shrink();

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: btns,
    );
  }

  Widget _btn(String label, IconData icon, Color bg, VoidCallback onTap) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 11),
        ),
        onPressed: cargando ? null : onTap,
        icon: Icon(icon),
        label: Text(cargando ? 'Actualizando...' : label),
      ),
    );
  }
}

// ============================================================================
// 2. HISTORIAL DE VIAJES DEL CHOFER
// ============================================================================
class _HistorialChoferTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final AppUser user;
  final NumberFormat currency;

  const _HistorialChoferTab({
    required this.viajesCol,
    required this.user,
    required this.currency,
  });

  @override
  State<_HistorialChoferTab> createState() => _HistorialChoferTabState();
}

class _HistorialChoferTabState extends State<_HistorialChoferTab> {
  late Stream<QuerySnapshot<Map<String, dynamic>>> _stream;

  @override
  void initState() {
    super.initState();
    _stream = _buildStream();
  }

  @override
  void didUpdateWidget(covariant _HistorialChoferTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.user.uid != widget.user.uid ||
        oldWidget.viajesCol != widget.viajesCol) {
      _stream = _buildStream();
    }
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> _buildStream() {
    return widget.viajesCol
        .where('driverId', isEqualTo: widget.user.uid)
        .snapshots();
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
                'Error al cargar historial: ${snap.error}',
                style: const TextStyle(color: Colors.redAccent),
              ),
            ),
          );
        }

        final docs = snap.data?.docs ?? [];
        final completados = docs
            .where((d) => ViajeTruck.fromDoc(d).status == TruckTripStatus.completed)
            .toList()
          ..sort((a, b) {
            final fa = (a.data()['fecha'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
            final fb = (b.data()['fecha'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
            return fb.compareTo(fa);
          });

        if (completados.isEmpty) {
          return const Center(
            child: Text(
              'Aún no tienes viajes finalizados.',
              style: TextStyle(color: Colors.white60),
            ),
          );
        }

        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: completados.length,
          itemBuilder: (context, i) => _ViajeHistorialCard(
            key: ValueKey(completados[i].id),
            doc: completados[i],
            currency: widget.currency,
          ),
        );
      },
    );
  }
}

class _ViajeHistorialCard extends StatelessWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final NumberFormat currency;

  const _ViajeHistorialCard({
    super.key,
    required this.doc,
    required this.currency,
  });

  @override
  Widget build(BuildContext context) {
    final data = doc.data();
    final viaje = ViajeTruck.fromDoc(doc);
    final fechaStr = DateFormat('dd/MM/yyyy').format(viaje.fecha);

    final horas = _ResumenHoras(
      ida: Duration(minutes: (data['horasIdaMin'] as num?)?.toInt() ?? 0),
      regreso: Duration(minutes: (data['horasRegresoMin'] as num?)?.toInt() ?? 0),
      descanso: Duration(minutes: (data['horasDescansoMin'] as num?)?.toInt() ?? 0),
    );

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading: const Icon(Icons.check_circle, color: Colors.greenAccent),
        title: Text(
          '${viaje.folio} • ${viaje.origenDestino}',
          style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
        ),
        subtitle: Text(
          '$fechaStr  •  Cliente: ${viaje.cliente}\n'
          'Km: ${viaje.kmTraveled.toStringAsFixed(1)}  •  '
          'Ida: ${_fmtHoras(horas.ida)}  •  Regreso: ${_fmtHoras(horas.regreso)}  •  '
          'Descanso: ${_fmtHoras(horas.descanso)}',
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
        children: [
          const Divider(color: Colors.white12),
          _PanelHoras(horas: horas),
          const SizedBox(height: 10),
          _MovimientosViaje(viajeRef: doc.reference, currency: currency),
        ],
      ),
    );
  }
}

// ============================================================================
// MOVIMIENTOS DEL VIAJE (mismos tipos que el admin: 'aportacion' / 'gasto')
// ============================================================================
class _MovimientosViaje extends StatefulWidget {
  final DocumentReference<Map<String, dynamic>> viajeRef;
  final NumberFormat currency;

  const _MovimientosViaje({required this.viajeRef, required this.currency});

  @override
  State<_MovimientosViaje> createState() => _MovimientosViajeState();
}

class _MovimientosViajeState extends State<_MovimientosViaje> {
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream = widget
      .viajeRef
      .collection('gastos_truck')
      .orderBy('fecha', descending: true)
      .snapshots();

  void _mostrarComprobante(String url, String titulo) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      titulo,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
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
                    child: Icon(Icons.broken_image, color: Colors.white54, size: 48),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.hasError) {
          return Text(
            'Error al cargar movimientos: ${snap.error}',
            style: const TextStyle(color: Colors.redAccent, fontSize: 12),
          );
        }
        if (!snap.hasData) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator(color: Color(0xFFF97316)),
          );
        }

        final movimientos = snap.data!.docs.map((d) => d.data()).toList();
        if (movimientos.isEmpty) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'Sin movimientos registrados en este viaje.',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
          );
        }

        double ingresos = 0;
        double egresos = 0;
        for (final g in movimientos) {
          final monto = ((g['monto'] ?? 0) as num).toDouble();
          if (g['tipo'] == 'aportacion') {
            ingresos += monto;
          } else {
            egresos += monto;
          }
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  'Anticipos: ${widget.currency.format(ingresos)}',
                  style: const TextStyle(
                    color: Colors.greenAccent,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
                Text(
                  'Gastos: ${widget.currency.format(egresos)}',
                  style: const TextStyle(
                    color: Colors.amberAccent,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
                Text(
                  'Saldo: ${widget.currency.format(ingresos - egresos)}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ...movimientos.map(_fila),
          ],
        );
      },
    );
  }

  Widget _fila(Map<String, dynamic> g) {
    final esIngreso = g['tipo'] == 'aportacion';
    final color = esIngreso ? Colors.greenAccent : Colors.amberAccent;
    final monto = ((g['monto'] ?? 0) as num).toDouble();
    final fecha = g['fecha'];
    final fechaStr = fecha is Timestamp
        ? DateFormat('dd/MM HH:mm').format(fecha.toDate())
        : '-';
    final concepto = '${g['concepto'] ?? '-'}';
    final url = _urlComprobante(g);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            esIngreso ? Icons.arrow_downward : Icons.receipt_long,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  concepto,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${esIngreso ? 'Anticipo' : 'Gasto'}  •  '
                  '${g['formaPago'] ?? '-'}  •  $fechaStr',
                  style: const TextStyle(color: Colors.white60, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${esIngreso ? '+' : '-'}${widget.currency.format(monto)}',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              if (url != null)
                InkWell(
                  onTap: () => _mostrarComprobante(url, concepto),
                  child: const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text(
                      'Ver ticket',
                      style: TextStyle(
                        color: Color(0xFFF97316),
                        fontSize: 11,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}