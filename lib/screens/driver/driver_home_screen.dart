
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

/// Permite "125,000.50"; rechaza la tecla inválida sin recortar el número.
final List<TextInputFormatter> _decimalFormatters = [
  TextInputFormatter.withFunction((anterior, nuevo) {
    final valido = RegExp(r'^[\d,]*\.?\d{0,2}$').hasMatch(nuevo.text);
    return valido ? nuevo : anterior;
  }),
];

double? _leerNumero(String texto) =>
    double.tryParse(texto.replaceAll(RegExp(r'[\s,$]'), ''));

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
            const Text(
              'Operador • Rutas Truck',
              style: TextStyle(fontSize: 17),
            ),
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

  await ref.putData(
    bytes,
    SettableMetadata(contentType: 'image/jpeg'),
  );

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
      insetPadding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 24,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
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
            child: CircularProgressIndicator(
              color: Color(0xFFF97316),
            ),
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
                  Icon(
                    Icons.check_circle_outline,
                    size: 56,
                    color: Colors.white38,
                  ),
                  SizedBox(height: 12),
                  Text(
                    'No tienes viajes pendientes asignados.',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 16,
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        final viajes = docs.map(ViajeTruck.fromDoc).toList()
          ..sort((a, b) => b.fecha.compareTo(a.fecha));

        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: viajes.length,
          itemBuilder: (context, i) => _ViajeActivoCard(
            key: ValueKey(viajes[i].id),
            viaje: viajes[i],
            viajeRef: widget.viajesCol.doc(viajes[i].id),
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
// TARJETA DE VIAJE
// ============================================================================
class _ViajeActivoCard extends StatelessWidget {
  final ViajeTruck viaje;
  final DocumentReference<Map<String, dynamic>> viajeRef;
  final String driverUid;
  final String driverName;
  final NumberFormat currency;

  const _ViajeActivoCard({
    super.key,
    required this.viaje,
    required this.viajeRef,
    required this.driverUid,
    required this.driverName,
    required this.currency,
  });

  @override
  Widget build(BuildContext context) {
    final bool enRuta = viaje.status == TruckTripStatus.inProgress;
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
                Chip(
                  label: Text(
                    enRuta ? 'EN RUTA' : 'ASIGNADO',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  backgroundColor: enRuta
                      ? Colors.green.shade700
                      : Colors.blueGrey.shade700,
                  visualDensity: VisualDensity.compact,
                ),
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
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
              ),
            ),
            Text(
              'Unidad: ${viaje.unidadChofer}',
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
              ),
            ),
            if (viaje.odometerStart != null)
              Text(
                'Km Inicio: ${viaje.odometerStart} km',
                style: const TextStyle(
                  color: Colors.greenAccent,
                  fontSize: 13,
                ),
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
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Text(
              'Gastos registrados: ${currency.format(viaje.totalGastos)}',
              style: const TextStyle(
                color: Colors.amberAccent,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 14),
            if (!enRuta)
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF97316),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => _mostrarDialogoIniciarViaje(context),
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Iniciar Viaje (Km + Foto Tablero)'),
              )
            else ...[
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFF97316),
                  side: const BorderSide(
                    color: Color(0xFFF97316),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => _mostrarModalAgregarGasto(context),
                icon: const Icon(Icons.receipt_long),
                label: const Text(
                  'Registrar Gasto (Diésel, Comida, Otro)',
                ),
              ),
              const SizedBox(height: 8),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green.shade700,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () => _mostrarDialogoFinalizarViaje(context),
                icon: const Icon(Icons.flag_rounded),
                label: const Text('Finalizar Viaje'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ==========================================================================
  // INICIAR VIAJE
  // ==========================================================================
  void _mostrarDialogoIniciarViaje(BuildContext context) {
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
                      'Iniciar Viaje • ${viaje.folio}',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: guardando
                        ? null
                        : () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: kmCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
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
                  fotoTablero == null
                      ? Icons.camera_alt
                      : Icons.check_circle,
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
                  child: Text(
                    error!,
                    style: const TextStyle(color: Colors.redAccent),
                  ),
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
                          setModalState(
                            () => error = 'Ingresa el kilometraje inicial.',
                          );
                          return;
                        }

                        if (fotoTablero == null) {
                          setModalState(
                            () => error = 'Toma la foto del tablero.',
                          );
                          return;
                        }

                        setModalState(() {
                          guardando = true;
                          error = null;
                        });

                        try {
                          final url = await _subirFotoEvidencia(
                            driverId: driverUid,
                            folio: viaje.folio,
                            nombreArchivo:
                                'inicio_tablero_${DateTime.now().millisecondsSinceEpoch}',
                            file: fotoTablero!,
                          );

                          await viajeRef.update({
                            'status': TruckTripStatus.inProgress.code,
                            'odometerStart': km,
                            'fuelEvidenceUrl': url,
                            'startedAt': FieldValue.serverTimestamp(),
                            'updatedAt': FieldValue.serverTimestamp(),
                          });

                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                          }
                        } catch (e) {
                          if (ctx.mounted) {
                            setModalState(() {
                              guardando = false;
                              error = 'Error: $e';
                            });
                          }
                        }
                      },
                child: Text(
                  guardando ? 'Subiendo...' : 'Confirmar Inicio',
                ),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(kmCtrl.dispose);
  }

  // ==========================================================================
  // REGISTRAR GASTO
  // ==========================================================================
  void _mostrarModalAgregarGasto(BuildContext context) {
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
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: guardando
                        ? null
                        : () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: conceptoTipo,
                items: const [
                  DropdownMenuItem(
                    value: 'Diésel',
                    child: Text('Diésel'),
                  ),
                  DropdownMenuItem(
                    value: 'Comidas',
                    child: Text('Comidas'),
                  ),
                  DropdownMenuItem(
                    value: 'Casetas',
                    child: Text('Casetas'),
                  ),
                  DropdownMenuItem(
                    value: 'Maniobra',
                    child: Text('Maniobra'),
                  ),
                  DropdownMenuItem(
                    value: 'Otro',
                    child: Text('Otro gasto'),
                  ),
                ],
                onChanged: (v) {
                  setModalState(() {
                    conceptoTipo = v ?? 'Diésel';
                  });
                },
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
                        DropdownMenuItem(
                          value: 'Efectivo',
                          child: Text('Efectivo'),
                        ),
                        DropdownMenuItem(
                          value: 'Transferencia/TAG',
                          child: Text('Transferencia/TAG'),
                        ),
                        DropdownMenuItem(
                          value: 'Tarjeta',
                          child: Text('Tarjeta'),
                        ),
                      ],
                      onChanged: (v) {
                        setModalState(() {
                          formaPago = v ?? 'Efectivo';
                        });
                      },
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
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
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
                  fotoTicket == null
                      ? Icons.camera_alt
                      : Icons.check_circle,
                  color: fotoTicket == null
                      ? const Color(0xFFF97316)
                      : Colors.greenAccent,
                ),
                label: Text(
                  fotoTicket == null
                      ? 'Foto del ticket (opcional)'
                      : 'Ticket adjunto',
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error!,
                    style: const TextStyle(color: Colors.redAccent),
                  ),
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
                          setModalState(
                            () => error = 'Ingresa un monto válido.',
                          );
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
                              driverId: driverUid,
                              folio: viaje.folio,
                              nombreArchivo:
                                  'gasto_${DateTime.now().millisecondsSinceEpoch}',
                              file: fotoTicket!,
                            );
                          }

                          final conceptoFinal =
                              detalleCtrl.text.trim().isEmpty
                                  ? conceptoTipo
                                  : '$conceptoTipo - ${detalleCtrl.text.trim()}';

                          final gasto = GastoTruck(
                            id: '',
                            tipo: GastoTruckTipo.gasto,
                            personaPago: driverName,
                            formaPago: formaPago,
                            concepto: conceptoFinal,
                            monto: monto,
                            comprobanteUrl: ticketUrl,
                            fecha: DateTime.now(),
                            createdBy: driverUid,
                          );

                          final batch = FirebaseFirestore.instance.batch();

                          batch.set(
                            viajeRef.collection('gastos_truck').doc(),
                            {
                              ...gasto.toMap(),
                              'driverId': driverUid,
                              'folio': viaje.folio,
                            },
                          );

                          batch.update(viajeRef, {
                            'totalGastos': FieldValue.increment(monto),
                            'utilidadNeta': FieldValue.increment(-monto),
                            'updatedAt': FieldValue.serverTimestamp(),
                          });

                          await batch.commit();

                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                          }
                        } catch (e) {
                          if (ctx.mounted) {
                            setModalState(() {
                              guardando = false;
                              error = 'Error: $e';
                            });
                          }
                        }
                      },
                child: Text(
                  guardando ? 'Guardando...' : 'Guardar Gasto',
                ),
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

  // ==========================================================================
  // FINALIZAR VIAJE
  // ==========================================================================
  void _mostrarDialogoFinalizarViaje(BuildContext context) {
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
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: guardando
                        ? null
                        : () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: kmFinCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: _decimalFormatters,
                decoration: InputDecoration(
                  labelText:
                      'Kilometraje final (Inicio: ${kmInicio ?? 0} km)',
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
                  fotoEntrega == null
                      ? Icons.camera_alt
                      : Icons.check_circle,
                  color: fotoEntrega == null
                      ? const Color(0xFFF97316)
                      : Colors.greenAccent,
                ),
                label: Text(
                  fotoEntrega == null
                      ? 'Foto tablero / entrega (opcional)'
                      : 'Evidencia lista',
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error!,
                    style: const TextStyle(color: Colors.redAccent),
                  ),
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
                              driverId: driverUid,
                              folio: viaje.folio,
                              nombreArchivo:
                                  'fin_entrega_${DateTime.now().millisecondsSinceEpoch}',
                              file: fotoEntrega!,
                            );
                          }

                          await viajeRef.update({
                            'status': TruckTripStatus.completed.code,
                            'odometerEnd': kmFin,
                            'deliveryEvidenceUrl': entregaUrl,
                            'driverNotes': comentariosCtrl.text.trim(),
                            'completedAt': FieldValue.serverTimestamp(),
                            'updatedAt': FieldValue.serverTimestamp(),
                          });

                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                          }
                        } catch (e) {
                          if (ctx.mounted) {
                            setModalState(() {
                              guardando = false;
                              error = 'Error: $e';
                            });
                          }
                        }
                      },
                child: Text(
                  guardando
                      ? 'Finalizando...'
                      : 'Confirmar Fin de Viaje',
                ),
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
            child: CircularProgressIndicator(
              color: Color(0xFFF97316),
            ),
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
            .map(ViajeTruck.fromDoc)
            .where((v) => v.status == TruckTripStatus.completed)
            .toList()
          ..sort((a, b) => b.fecha.compareTo(a.fecha));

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
          itemBuilder: (context, i) {
            final v = completados[i];
            final fechaStr = DateFormat('dd/MM/yyyy').format(v.fecha);

            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                leading: const Icon(
                  Icons.check_circle,
                  color: Colors.greenAccent,
                ),
                title: Text('${v.folio} • ${v.origenDestino}'),
                subtitle: Text(
                  '$fechaStr  •  Cliente: ${v.cliente}\n'
                  'Recorrido: ${v.kmTraveled.toStringAsFixed(1)} km  •  '
                  'Gastos: ${widget.currency.format(v.totalGastos)}',
                ),
                isThreeLine: true,
              ),
            );
          },
        );
      },
    );
  }
}
