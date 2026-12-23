import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../models/app_user.dart';
import '../../models/vehicle.dart';
import '../../services/auth_service.dart';

/// Pago capturado en el viaje; si no hay (o es 0), se usa la comisión del viaje
/// y, si tampoco tiene, la comisión base (0.15 = 15%).
double _pagoDeViaje(Map<String, dynamic> data, double comision) {
  final capturado = ((data['pagoChofer'] ?? 0) as num).toDouble();
  if (capturado > 0) return capturado;
  final pct = data['comisionChoferPct'] as num?;
  final tasa = pct != null ? pct / 100 : comision;
  return ((data['ingresoFlete'] ?? 0) as num).toDouble() * tasa;
}

/// Acepta "12500", "12,500.50" o "$12,500". Vacío = 0, inválido = null.
double? _leerMonto(String texto) {
  final limpio = texto.replaceAll(RegExp(r'[\s,$]'), '');
  if (limpio.isEmpty) return 0;
  return double.tryParse(limpio);
}

final List<TextInputFormatter> _decimalFormatters = [
  TextInputFormatter.withFunction((anterior, nuevo) {
    final valido = RegExp(r'^[\d,]*\.?\d{0,2}$').hasMatch(nuevo.text);
    return valido ? nuevo : anterior;
  }),
];

class AdminHomeScreen extends StatefulWidget {
  final AppUser user;
  const AdminHomeScreen({super.key, required this.user});

  @override
  State<AdminHomeScreen> createState() => _AdminHomeScreenState();
}

class _AdminHomeScreenState extends State<AdminHomeScreen> {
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
  CollectionReference<Map<String, dynamic>> get _usersCol =>
      _db.collection('users_truck');

  @override
  Widget build(BuildContext context) {
    final pages = [
      _CrearViajeTab(
        viajesCol: _viajesCol,
        vehiclesCol: _vehiclesCol,
        usersCol: _usersCol,
        adminUid: widget.user.uid,
        currency: _currency,
        onCreated: () => setState(() => _currentIndex = 1),
      ),
      _ConcentradoViajesTab(
        viajesCol: _viajesCol,
        currency: _currency,
      ),
      _PdfLiquidacionTab(
        viajesCol: _viajesCol,
        currency: _currency,
        onGenerateAdminPdf: _exportarPdfAdminDetallado,
        onGenerateDriverPdf: _exportarPdfOperador,
      ),
      _UnidadesCrudTab(vehiclesCol: _vehiclesCol),
      _UsuariosCrudTab(usersCol: _usersCol),
    ];

    return Scaffold(
      backgroundColor: _bgDark,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Admin • Rutas Truck', style: TextStyle(fontSize: 17)),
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
            icon: Icon(Icons.add_road),
            label: 'Asignar',
          ),
          NavigationDestination(
            icon: Icon(Icons.table_chart_outlined),
            label: 'Concentrado',
          ),
          NavigationDestination(
            icon: Icon(Icons.picture_as_pdf_outlined),
            label: 'PDF / Pago',
          ),
          NavigationDestination(
            icon: Icon(Icons.local_shipping_outlined),
            label: 'Unidades',
          ),
          NavigationDestination(
            icon: Icon(Icons.group_outlined),
            label: 'Usuarios',
          ),
        ],
      ),
    );
  }

  Future<Map<String, List<Map<String, dynamic>>>> _cargarGastosPorViaje(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> viajes,
  ) async {
    final entries = await Future.wait(
      viajes.map((doc) async {
        final snap = await doc.reference
            .collection('gastos_truck')
            .orderBy('fecha', descending: false)
            .get();
        return MapEntry(
          doc.id,
          snap.docs.map((g) => {'id': g.id, ...g.data()}).toList(),
        );
      }),
    );
    return Map<String, List<Map<String, dynamic>>>.fromEntries(entries);
  }

  // --------------------------------------------------------------------------
  // PDF 1: REPORTE ADMIN (GASTOS POR VIAJE, UTILIDAD Y RESUMEN EJECUTIVO)
  // --------------------------------------------------------------------------
  Future<void> _exportarPdfAdminDetallado(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> viajes,
    double porcentajeComisionChofer,
  ) async {
    final gastosMap = await _cargarGastosPorViaje(viajes);
    final doc = pw.Document();

    double totalFlete = 0;
    double totalCasetas = 0;
    double totalGastos = 0;
    double totalUtilidad = 0;
    double totalPagosChofer = 0;

    final resumenRows = <List<String>>[];
    final bloquesViaje = <pw.Widget>[];

    for (final d in viajes) {
      final data = d.data();
      final folio = (data['folio'] ?? d.id).toString();
      final fechaTs = data['fecha'] as Timestamp?;
      final fechaStr = fechaTs != null
          ? DateFormat('dd/MM/yyyy').format(fechaTs.toDate())
          : '-';
      final ruta = (data['origenDestino'] ?? '-').toString();
      final cliente = (data['cliente'] ?? '-').toString();
      final chofer = (data['driverName'] ?? 'Sin asignar').toString();
      final flete = ((data['ingresoFlete'] ?? 0) as num).toDouble();
      final casetas = ((data['casetas'] ?? 0) as num).toDouble();
      final gastos = ((data['totalGastos'] ?? 0) as num).toDouble();
      final utilidad = flete - gastos;
      final margen = flete > 0 ? (utilidad / flete) * 100 : 0.0;
      final pagoChofer = _pagoDeViaje(data, porcentajeComisionChofer);

      totalFlete += flete;
      totalCasetas += casetas;
      totalGastos += gastos;
      totalUtilidad += utilidad;
      totalPagosChofer += pagoChofer;

      resumenRows.add([
        folio,
        fechaStr,
        ruta,
        chofer,
        _currency.format(flete),
        _currency.format(gastos),
        _currency.format(utilidad),
        '${margen.toStringAsFixed(1)}%',
      ]);

      final gastosViaje = gastosMap[d.id] ?? const [];
      final detalleRows = gastosViaje.map((g) {
        final tipo = (g['tipo'] ?? 'gasto').toString() == 'aportacion'
            ? 'Aportación'
            : 'Gasto';
        final concepto = (g['concepto'] ?? '-').toString();
        final persona = (g['personaPago'] ?? '-').toString();
        final forma = (g['formaPago'] ?? '-').toString();
        final monto = ((g['monto'] ?? 0) as num).toDouble();
        final signo = tipo == 'Aportación' ? '-' : '+';
        return [
          tipo,
          concepto,
          persona,
          forma,
          '$signo${_currency.format(monto)}',
        ];
      }).toList();

      bloquesViaje.addAll([
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Expanded(
              child: pw.Text(
                '$folio  |  $fechaStr  |  $ruta',
                style: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold,
                  fontSize: 10,
                ),
              ),
            ),
            pw.Text(
              'Utilidad: ${_currency.format(utilidad)} (${margen.toStringAsFixed(1)}%)',
              style: pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                fontSize: 10,
                color: utilidad >= 0
                    ? PdfColors.green800
                    : PdfColors.red800,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          'Cliente: $cliente  |  Operador: $chofer  |  Flete: ${_currency.format(flete)}  |  Casetas: ${_currency.format(casetas)}  |  Gastos netos: ${_currency.format(gastos)}  |  Pago chofer: ${_currency.format(pagoChofer)}',
          style: const pw.TextStyle(
            fontSize: 8.5,
            color: PdfColors.grey800,
          ),
        ),
        if (detalleRows.isNotEmpty) ...[
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            headers: const [
              'Tipo',
              'Concepto',
              'Persona',
              'Forma',
              'Monto',
            ],
            data: detalleRows,
            headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              fontSize: 8,
            ),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellAlignments: {
              4: pw.Alignment.centerRight,
            },
          ),
        ] else ...[
          pw.SizedBox(height: 4),
          pw.Text(
            'Sin movimientos registrados en gastos_truck.',
            style: pw.TextStyle(
              fontSize: 8,
              fontStyle: pw.FontStyle.italic,
              color: PdfColors.grey600,
            ),
          ),
        ],
        pw.Divider(color: PdfColors.grey400, height: 16),
      ]);
    }

    final margenGlobal =
        totalFlete > 0 ? (totalUtilidad / totalFlete) * 100 : 0.0;

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        maxPages: 500,
        margin: const pw.EdgeInsets.all(20),
        build: (context) => [
          pw.Text(
            'REPORTE ADMINISTRATIVO DE UTILIDAD Y GASTOS - RUTAS TRUCK',
            style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            'Generado: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}  |  '
            'Comisión base: ${(porcentajeComisionChofer * 100).toStringAsFixed(1)}%',
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
          ),
          pw.SizedBox(height: 10),
          pw.TableHelper.fromTextArray(
            headers: const [
              'Folio',
              'Fecha',
              'Ruta',
              'Operador',
              'Flete',
              'Gastos',
              'Utilidad',
              'Margen',
            ],
            data: resumenRows,
            headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              fontSize: 8.5,
            ),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellAlignments: {
              4: pw.Alignment.centerRight,
              5: pw.Alignment.centerRight,
              6: pw.Alignment.centerRight,
              7: pw.Alignment.centerRight,
            },
          ),
          pw.SizedBox(height: 12),
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: PdfColors.grey200,
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'Fletes: ${_currency.format(totalFlete)}',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
                ),
                pw.Text(
                  'Casetas: ${_currency.format(totalCasetas)}',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
                ),
                pw.Text(
                  'Gastos: ${_currency.format(totalGastos)}',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
                ),
                pw.Text(
                  'Utilidad: ${_currency.format(totalUtilidad)} (${margenGlobal.toStringAsFixed(1)}%)',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
                ),
                pw.Text(
                  'Pagos Chofer: ${_currency.format(totalPagosChofer)}',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9.5),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 14),
          pw.Text(
            'DESGLOSE DE GASTOS Y APORTACIONES POR VIAJE',
            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 6),
          ...bloquesViaje,
        ],
      ),
    );

    final Uint8List bytes = await doc.save();
    await Printing.sharePdf(
      bytes: bytes,
      filename:
          'admin_utilidad_truck_${DateFormat('yyyyMMdd').format(DateTime.now())}.pdf',
    );
  }

  // --------------------------------------------------------------------------
  // PDF 2: LIQUIDACIÓN / DESGLOSE PARA EL OPERADOR
  // --------------------------------------------------------------------------
  Future<void> _exportarPdfOperador(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> viajes,
    double porcentajeComisionChofer,
    String? driverFilter,
  ) async {
    final filtrados = driverFilter == null
        ? viajes
        : viajes
            .where((d) =>
                (d.data()['driverName'] ?? 'Sin asignar').toString() ==
                driverFilter)
            .toList();

    final gastosMap = await _cargarGastosPorViaje(filtrados);
    final doc = pw.Document();

    double totalComisiones = 0;
    double totalAportaciones = 0;
    double totalGastosOperativos = 0;

    final rows = <List<String>>[];

    for (final d in filtrados) {
      final data = d.data();
      final folio = (data['folio'] ?? d.id).toString();
      final fechaTs = data['fecha'] as Timestamp?;
      final fechaStr = fechaTs != null
          ? DateFormat('dd/MM/yyyy').format(fechaTs.toDate())
          : '-';
      final ruta = (data['origenDestino'] ?? '-').toString();
      final chofer = (data['driverName'] ?? 'Sin asignar').toString();
      final flete = ((data['ingresoFlete'] ?? 0) as num).toDouble();
      final pagoChofer = _pagoDeViaje(data, porcentajeComisionChofer);

      double aportacionesViaje = 0;
      double gastosViaje = 0;
      for (final g in gastosMap[d.id] ?? const []) {
        final monto = ((g['monto'] ?? 0) as num).toDouble();
        if ((g['tipo'] ?? 'gasto').toString() == 'aportacion') {
          aportacionesViaje += monto;
        } else {
          gastosViaje += monto;
        }
      }

      totalComisiones += pagoChofer;
      totalAportaciones += aportacionesViaje;
      totalGastosOperativos += gastosViaje;

      rows.add([
        folio,
        fechaStr,
        ruta,
        if (driverFilter == null) chofer,
        _currency.format(flete),
        _currency.format(pagoChofer),
        _currency.format(aportacionesViaje),
        _currency.format(gastosViaje),
      ]);
    }

    final netoOperador = totalComisiones + totalAportaciones - totalGastosOperativos;
    final tituloChofer = driverFilter ?? 'TODOS LOS OPERADORES';

    final headers = <String>[
      'Folio',
      'Fecha',
      'Ruta',
      if (driverFilter == null) 'Operador',
      'Flete',
      'Comisión/Pago',
      'Anticipos/Ap.',
      'Gastos',
    ];

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.portrait,
        maxPages: 500,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => [
          pw.Text(
            'HOJA DE LIQUIDACIÓN DE OPERADOR - RUTAS TRUCK',
            style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            'Operador: $tituloChofer  |  Fecha: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey700),
          ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: headers,
            data: rows,
            headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              fontSize: 8.5,
            ),
            cellStyle: const pw.TextStyle(fontSize: 8),
          ),
          pw.SizedBox(height: 14),
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey500),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  'RESUMEN DE LIQUIDACIÓN',
                  style: pw.TextStyle(
                    fontWeight: pw.FontWeight.bold,
                    fontSize: 11,
                  ),
                ),
                pw.SizedBox(height: 6),
                pw.Text(
                  'Comisiones / Pagos acordados: ${_currency.format(totalComisiones)}',
                ),
                pw.Text(
                  'Anticipos / Aportaciones recibidas: ${_currency.format(totalAportaciones)}',
                ),
                pw.Text(
                  'Gastos operativos reportados: ${_currency.format(totalGastosOperativos)}',
                ),
                pw.Divider(),
                pw.Text(
                  'NETO A LIQUIDAR: ${_currency.format(netoOperador)}',
                  style: pw.TextStyle(
                    fontWeight: pw.FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 28),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Column(
                children: [
                  pw.Container(width: 180, height: 1, color: PdfColors.black),
                  pw.SizedBox(height: 4),
                  pw.Text('Firma Administración', style: const pw.TextStyle(fontSize: 9)),
                ],
              ),
              pw.Column(
                children: [
                  pw.Container(width: 180, height: 1, color: PdfColors.black),
                  pw.SizedBox(height: 4),
                  pw.Text('Firma Operador (Recibí)', style: const pw.TextStyle(fontSize: 9)),
                ],
              ),
            ],
          ),
        ],
      ),
    );

    final Uint8List bytes = await doc.save();
    final safeName = (driverFilter ?? 'todos')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    await Printing.sharePdf(
      bytes: bytes,
      filename:
          'liquidacion_operador_${safeName}_${DateFormat('yyyyMMdd').format(DateTime.now())}.pdf',
    );
  }
}

// ============================================================================
// 1. CREAR Y ASIGNAR VIAJE (FOLIO AUTOINCREMENTAL + COMISIÓN EDITABLE)
// ============================================================================
class _CrearViajeTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final CollectionReference<Map<String, dynamic>> vehiclesCol;
  final CollectionReference<Map<String, dynamic>> usersCol;
  final String adminUid;
  final NumberFormat currency;
  final VoidCallback onCreated;

  const _CrearViajeTab({
    required this.viajesCol,
    required this.vehiclesCol,
    required this.usersCol,
    required this.adminUid,
    required this.currency,
    required this.onCreated,
  });

  @override
  State<_CrearViajeTab> createState() => _CrearViajeTabState();
}

class _CrearViajeTabState extends State<_CrearViajeTab> {
  final _origenCtrl = TextEditingController();
  final _destinoCtrl = TextEditingController();
  final _clienteCtrl = TextEditingController();
  final _fleteCtrl = TextEditingController();
  final _casetasCtrl = TextEditingController(text: '0');
  final _comisionPctCtrl = TextEditingController(text: '15');
  final _pagoChoferCtrl = TextEditingController(text: '0');
  final _notasCtrl = TextEditingController();

  DateTime _fecha = DateTime.now();
  String? _selectedDriverId;
  String? _selectedDriverName;
  String? _selectedVehicleId;
  String? _selectedVehicleLabel;
  bool _saving = false;
  bool _pagoManual = false;

  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _counterStream =
      FirebaseFirestore.instance
          .collection('config_truck')
          .doc('counters')
          .snapshots();
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _driversStream =
      widget.usersCol.where('role', isEqualTo: 'chofer').snapshots();
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _vehiclesStream =
      widget.vehiclesCol.snapshots();

  @override
  void dispose() {
    _origenCtrl.dispose();
    _destinoCtrl.dispose();
    _clienteCtrl.dispose();
    _fleteCtrl.dispose();
    _casetasCtrl.dispose();
    _comisionPctCtrl.dispose();
    _pagoChoferCtrl.dispose();
    _notasCtrl.dispose();
    super.dispose();
  }

  void _recalcularPagoChofer() {
    if (_pagoManual) return;
    final flete = _leerMonto(_fleteCtrl.text) ?? 0;
    final pct = _leerMonto(_comisionPctCtrl.text) ?? 0;
    final pago = flete * (pct / 100);
    _pagoChoferCtrl.text = pago > 0 ? pago.toStringAsFixed(2) : '0';
  }

  Future<void> _guardarViaje() async {
    final origen = _origenCtrl.text.trim();
    final destino = _destinoCtrl.text.trim();
    final cliente = _clienteCtrl.text.trim();
    final flete = _leerMonto(_fleteCtrl.text);
    final casetas = _leerMonto(_casetasCtrl.text);
    final comisionPct = _leerMonto(_comisionPctCtrl.text);
    final pagoChofer = _leerMonto(_pagoChoferCtrl.text);

    if (origen.isEmpty ||
        destino.isEmpty ||
        _selectedDriverId == null ||
        _selectedVehicleId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Completa origen, destino, chofer y unidad.'),
        ),
      );
      return;
    }

    if (flete == null ||
        casetas == null ||
        comisionPct == null ||
        pagoChofer == null ||
        flete <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Revisa los montos: Ingreso Flete debe ser mayor a 0.'),
        ),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final db = FirebaseFirestore.instance;
      final counterRef = db.collection('config_truck').doc('counters');

      final folio = await db.runTransaction<String>((tx) async {
        final counterSnap = await tx.get(counterRef);
        final last =
            ((counterSnap.data()?['lastViajeSeq'] ?? 0) as num).toInt();
        var next = last;
        late String nuevoFolio;
        late DocumentReference<Map<String, dynamic>> viajeRef;
        do {
          next++;
          nuevoFolio = 'VJ-${next.toString().padLeft(3, '0')}';
          viajeRef = widget.viajesCol.doc(nuevoFolio);
        } while ((await tx.get(viajeRef)).exists);

        tx.set(
          counterRef,
          {
            'lastViajeSeq': next,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        tx.set(viajeRef, {
          'folio': nuevoFolio,
          'folioSeq': next,
          'fecha': Timestamp.fromDate(_fecha),
          'origen': origen,
          'destino': destino,
          'origenDestino': '$origen - $destino',
          'cliente': cliente,
          'driverId': _selectedDriverId,
          'driverName': _selectedDriverName ?? '',
          'vehicleId': _selectedVehicleId,
          'unidadChofer':
              '${_selectedVehicleLabel ?? ''} - ${_selectedDriverName ?? ''}',
          'ingresoFlete': flete,
          'casetas': casetas,
          'totalCobrar': flete + casetas,
          'totalGastos': 0.0,
          'utilidadNeta': flete,
          'comisionChoferPct': comisionPct,
          'pagoChofer': pagoChofer,
          'pagado': false,
          'status': 'pendiente',
          'notasAdmin': _notasCtrl.text.trim(),
          'createdBy': widget.adminUid,
          'createdAt': FieldValue.serverTimestamp(),
        });

        return nuevoFolio;
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Viaje $folio asignado correctamente.')),
      );
      widget.onCreated();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo guardar: $e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final flete = _leerMonto(_fleteCtrl.text) ?? 0;
    final casetas = _leerMonto(_casetasCtrl.text) ?? 0;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Crear y Asignar Viaje (Torton)',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                  stream: _counterStream,
                  builder: (context, snap) {
                    final last =
                        ((snap.data?.data()?['lastViajeSeq'] ?? 0) as num)
                            .toInt();
                    final nextFolio =
                        'VJ-${(last + 1).toString().padLeft(3, '0')}';
                    return InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Próximo Folio (Auto)',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.tag, color: Color(0xFFF97316)),
                      ),
                      child: Text(
                        nextFolio,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Color(0xFFF97316),
                          fontSize: 16,
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _fecha,
                    firstDate: DateTime(2024),
                    lastDate: DateTime(2032),
                  );
                  if (picked != null) setState(() => _fecha = picked);
                },
                icon: const Icon(Icons.calendar_today),
                label: Text(DateFormat('dd/MM/yyyy').format(_fecha)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _driversStream,
            builder: (context, snap) {
              final docs = (snap.data?.docs ?? [])
                  .where((d) => d.data()['active'] != false)
                  .toList();
              return DropdownButtonFormField<String>(
                initialValue: docs.any((d) => d.id == _selectedDriverId)
                    ? _selectedDriverId
                    : null,
                decoration: const InputDecoration(
                  labelText: 'Asignar Chofer',
                  border: OutlineInputBorder(),
                ),
                items: docs.map((d) {
                  final name = (d.data()['name'] ?? 'Chofer').toString();
                  return DropdownMenuItem(value: d.id, child: Text(name));
                }).toList(),
                onChanged: (val) {
                  if (val == null) return;
                  final doc = docs.firstWhere((e) => e.id == val);
                  setState(() {
                    _selectedDriverId = val;
                    _selectedDriverName = (doc.data()['name'] ?? '').toString();
                  });
                },
              );
            },
          ),
          const SizedBox(height: 12),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _vehiclesStream,
            builder: (context, snap) {
              final docs = snap.data?.docs ?? [];
              final vehicles = docs
                  .map(Vehicle.fromDoc)
                  .where((v) => v.active)
                  .toList();
              return DropdownButtonFormField<String>(
                initialValue: vehicles.any((v) => v.id == _selectedVehicleId)
                    ? _selectedVehicleId
                    : null,
                decoration: const InputDecoration(
                  labelText: 'Asignar Unidad (Activas)',
                  border: OutlineInputBorder(),
                ),
                items: vehicles
                    .map(
                      (v) => DropdownMenuItem(
                        value: v.id,
                        child: Text(v.displayName),
                      ),
                    )
                    .toList(),
                onChanged: (val) {
                  if (val == null) return;
                  final v = vehicles.firstWhere((e) => e.id == val);
                  setState(() {
                    _selectedVehicleId = v.id;
                    _selectedVehicleLabel = v.displayName;
                  });
                },
              );
            },
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _origenCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Origen',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _destinoCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Destino',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _clienteCtrl,
            decoration: const InputDecoration(
              labelText: 'Cliente',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _fleteCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: _decimalFormatters,
                  onChanged: (_) => setState(_recalcularPagoChofer),
                  decoration: const InputDecoration(
                    labelText: 'Ingreso Flete',
                    prefixText: '\$ ',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _casetasCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: _decimalFormatters,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Casetas',
                    prefixText: '\$ ',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Total a cobrar (Flete + Casetas): ${widget.currency.format(flete + casetas)}',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              SizedBox(
                width: 130,
                child: TextField(
                  controller: _comisionPctCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: _decimalFormatters,
                  onChanged: (_) {
                    setState(() {
                      _pagoManual = false;
                      _recalcularPagoChofer();
                    });
                  },
                  decoration: const InputDecoration(
                    labelText: 'Comisión %',
                    suffixText: '%',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _pagoChoferCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: _decimalFormatters,
                  onChanged: (_) => _pagoManual = true,
                  decoration: const InputDecoration(
                    labelText: 'Pago Chofer (editable)',
                    prefixText: '\$ ',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _notasCtrl,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'Indicaciones / Carga',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: _saving ? null : _guardarViaje,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFF97316),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            icon: const Icon(Icons.save),
            label: Text(_saving ? 'Guardando...' : 'Guardar y Asignar Viaje'),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 2. CONCENTRADO (DIÁLOGO CENTRADO PARA GASTOS + COMISIÓN EDITABLE)
// ============================================================================
class _ConcentradoViajesTab extends StatelessWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final NumberFormat currency;

  const _ConcentradoViajesTab({
    required this.viajesCol,
    required this.currency,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: viajesCol.orderBy('fecha', descending: true).snapshots(),
      builder: (context, snap) {
        final docs = snap.data?.docs ?? [];
        double totalFlete = 0;
        double cobrado = 0;
        double faltante = 0;

        for (final d in docs) {
          final data = d.data();
          final total =
              ((data['totalCobrar'] ?? data['ingresoFlete'] ?? 0) as num)
                  .toDouble();
          totalFlete += total;
          if (data['pagado'] == true) {
            cobrado += total;
          } else {
            faltante += total;
          }
        }

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  _KpiCard(title: 'TOTALES', value: currency.format(totalFlete)),
                  const SizedBox(width: 8),
                  _KpiCard(
                    title: 'COBRADO',
                    value: currency.format(cobrado),
                    color: Colors.greenAccent,
                  ),
                  const SizedBox(width: 8),
                  _KpiCard(
                    title: 'FALTANTE',
                    value: currency.format(faltante),
                    color: const Color(0xFFF97316),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: docs.length,
                itemBuilder: (context, i) {
                  final doc = docs[i];
                  final d = doc.data();
                  final folio = (d['folio'] ?? doc.id).toString();
                  final ruta = (d['origenDestino'] ?? '-').toString();
                  final status = (d['status'] ?? 'pendiente').toString();
                  final flete = ((d['ingresoFlete'] ?? 0) as num).toDouble();
                  final gastos = ((d['totalGastos'] ?? 0) as num).toDouble();
                  final pagoChofer = _pagoDeViaje(d, 0.15);
                  final utilidad = flete - gastos;
                  final pagado = d['pagado'] == true;

                  return Card(
                    margin:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    child: ListTile(
                      title: Text('$folio • $ruta'),
                      subtitle: Text(
                        'Cliente: ${d['cliente'] ?? '-'} | Estado: ${status.toUpperCase()}\n'
                        'Flete: ${currency.format(flete)} | Gastos: ${currency.format(gastos)} | '
                        'Utilidad: ${currency.format(utilidad)} | Chofer: ${currency.format(pagoChofer)}',
                      ),
                      isThreeLine: true,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Editar comisión / pago chofer',
                            icon: const Icon(
                              Icons.edit_note,
                              color: Color(0xFFF97316),
                            ),
                            onPressed: () =>
                                _editarComisionChofer(context, doc),
                          ),
                          Switch(
                            value: pagado,
                            activeThumbColor: const Color(0xFFF97316),
                            onChanged: (v) =>
                                doc.reference.update({'pagado': v}),
                          ),
                        ],
                      ),
                      onTap: () => _abrirDialogoGastosYEvidencias(context, doc),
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

  void _editarComisionChofer(
    BuildContext context,
    QueryDocumentSnapshot<Map<String, dynamic>> viajeDoc,
  ) {
    final d = viajeDoc.data();
    final flete = ((d['ingresoFlete'] ?? 0) as num).toDouble();
    final pctCtrl = TextEditingController(
      text: ((d['comisionChoferPct'] ?? 15) as num).toString(),
    );
    final pagoCtrl = TextEditingController(
      text: _pagoDeViaje(d, 0.15).toStringAsFixed(2),
    );

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: Text('Comisión Chofer • ${viajeDoc.id}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Flete: ${currency.format(flete)}'),
            const SizedBox(height: 10),
            TextField(
              controller: pctCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: _decimalFormatters,
              decoration: const InputDecoration(
                labelText: 'Comisión (%)',
                suffixText: '%',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) {
                final pct = _leerMonto(v) ?? 0;
                pagoCtrl.text = (flete * (pct / 100)).toStringAsFixed(2);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: pagoCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: _decimalFormatters,
              decoration: const InputDecoration(
                labelText: 'Pago Chofer (\$)',
                prefixText: '\$ ',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFF97316),
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final pct = _leerMonto(pctCtrl.text);
              final pago = _leerMonto(pagoCtrl.text);
              if (pct == null || pago == null || pct > 100) return;
              try {
                await viajeDoc.reference.update({
                  'comisionChoferPct': pct,
                  'pagoChofer': pago,
                });
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('No se pudo guardar: $e')),
                  );
                }
              }
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }

  void _abrirDialogoGastosYEvidencias(
    BuildContext context,
    QueryDocumentSnapshot<Map<String, dynamic>> viajeDoc,
  ) {
    final viajeData = viajeDoc.data();
    final choferDefault = (viajeData['driverName'] ?? 'Operador').toString();
    final conceptoCtrl = TextEditingController();
    final personaCtrl = TextEditingController(text: choferDefault);
    final montoCtrl = TextEditingController();
    String formaPago = 'Efectivo';
    String tipo = 'gasto';
    bool guardando = false;
    // Fuera del builder: no reabrir el listener en cada setModalState.
    final movimientosStream = viajeDoc.reference
        .collection('gastos_truck')
        .orderBy('fecha', descending: true)
        .snapshots();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          title: Text('Gastos / Aportaciones • ${viajeDoc.id}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: tipo,
                    items: const [
                      DropdownMenuItem(
                        value: 'gasto',
                        child: Text('Gasto operativo'),
                      ),
                      DropdownMenuItem(
                        value: 'aportacion',
                        child: Text('Aportación / Anticipo'),
                      ),
                    ],
                    onChanged: (v) =>
                        setModalState(() => tipo = v ?? 'gasto'),
                    decoration: const InputDecoration(
                      labelText: 'Tipo',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: personaCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Persona',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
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
                          onChanged: (v) => setModalState(
                            () => formaPago = v ?? 'Efectivo',
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Forma',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: conceptoCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Concepto (Diésel, Casetas...)',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 120,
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
                  const SizedBox(height: 14),
                  const Text(
                    'Movimientos registrados',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 150,
                    child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: movimientosStream,
                      builder: (context, snap) {
                        final gDocs = snap.data?.docs ?? [];
                        if (gDocs.isEmpty) {
                          return const Center(
                            child: Text(
                              'Sin gastos registrados.',
                              style: TextStyle(color: Colors.white54),
                            ),
                          );
                        }
                        return ListView.builder(
                          itemCount: gDocs.length,
                          itemBuilder: (_, idx) {
                            final gd = gDocs[idx].data();
                            final esAp =
                                (gd['tipo'] ?? 'gasto').toString() ==
                                    'aportacion';
                            final monto =
                                ((gd['monto'] ?? 0) as num).toDouble();
                            return ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                esAp
                                    ? Icons.arrow_downward
                                    : Icons.arrow_upward,
                                size: 18,
                                color: esAp
                                    ? Colors.greenAccent
                                    : const Color(0xFFF97316),
                              ),
                              title: Text(
                                '${gd['concepto'] ?? '-'} (${gd['formaPago'] ?? '-'})',
                                style: const TextStyle(fontSize: 13),
                              ),
                              subtitle: Text(
                                '${gd['personaPago'] ?? '-'}',
                                style: const TextStyle(fontSize: 11),
                              ),
                              trailing: Text(
                                '${esAp ? '-' : '+'}${currency.format(monto)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: esAp
                                      ? Colors.greenAccent
                                      : Colors.amberAccent,
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cerrar'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFF97316),
                foregroundColor: Colors.white,
              ),
              onPressed: guardando
                  ? null
                  : () async {
                      final monto = _leerMonto(montoCtrl.text) ?? 0;
                      if (conceptoCtrl.text.trim().isEmpty || monto <= 0) {
                        return;
                      }
                      setModalState(() => guardando = true);
                      final db = FirebaseFirestore.instance;
                      try {
                        await db.runTransaction((tx) async {
                          final snap = await tx.get(viajeDoc.reference);
                          final data = snap.data() ?? {};
                          final ingreso =
                              ((data['ingresoFlete'] ?? 0) as num).toDouble();
                          final gastosActuales =
                              ((data['totalGastos'] ?? 0) as num).toDouble();
                          final delta = tipo == 'aportacion' ? -monto : monto;
                          final nuevosGastos = (gastosActuales + delta)
                              .clamp(0.0, double.infinity);

                          tx.set(
                            viajeDoc.reference.collection('gastos_truck').doc(),
                            {
                              'tipo': tipo,
                              'personaPago': personaCtrl.text.trim(),
                              'formaPago': formaPago,
                              'concepto': conceptoCtrl.text.trim(),
                              'monto': monto,
                              'fecha': FieldValue.serverTimestamp(),
                            },
                          );
                          tx.update(viajeDoc.reference, {
                            'totalGastos': nuevosGastos,
                            'utilidadNeta': ingreso - nuevosGastos,
                          });
                        });
                        if (ctx.mounted) {
                          conceptoCtrl.clear();
                          montoCtrl.clear();
                          setModalState(() => guardando = false);
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setModalState(() => guardando = false);
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('No se pudo registrar: $e')),
                          );
                        }
                      }
                    },
              child: Text(guardando ? 'Guardando...' : 'Registrar'),
            ),
          ],
        ),
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final Color color;
  const _KpiCard({
    required this.title,
    required this.value,
    this.color = Colors.white,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              Text(
                title,
                style: const TextStyle(fontSize: 11, color: Colors.white60),
              ),
              const SizedBox(height: 4),
              Text(
                value,
                style: TextStyle(fontWeight: FontWeight.bold, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// 3. PDF ADMIN (UTILIDAD Y GASTOS) + PDF OPERADOR (LIQUIDACIÓN)
// ============================================================================
class _PdfLiquidacionTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final NumberFormat currency;
  final Future<void> Function(
    List<QueryDocumentSnapshot<Map<String, dynamic>>>,
    double,
  ) onGenerateAdminPdf;
  final Future<void> Function(
    List<QueryDocumentSnapshot<Map<String, dynamic>>>,
    double,
    String? driverFilter,
  ) onGenerateDriverPdf;

  const _PdfLiquidacionTab({
    required this.viajesCol,
    required this.currency,
    required this.onGenerateAdminPdf,
    required this.onGenerateDriverPdf,
  });

  @override
  State<_PdfLiquidacionTab> createState() => _PdfLiquidacionTabState();
}

class _PdfLiquidacionTabState extends State<_PdfLiquidacionTab> {
  double _comision = 0.15;
  String? _selectedDriver;
  bool _exportando = false;

  late final Stream<QuerySnapshot<Map<String, dynamic>>> _viajesStream =
      widget.viajesCol.orderBy('fecha', descending: true).snapshots();

  void _avisarErrorPdf(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('No se pudo generar el PDF: $e')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _viajesStream,
      builder: (context, snap) {
        final docs = snap.data?.docs ?? [];
        final drivers = {
          for (final d in docs)
            (d.data()['driverName'] ?? 'Sin asignar').toString(),
        }.toList()
          ..sort();

        double totalPagar = 0;
        double totalUtilidad = 0;
        for (final d in docs) {
          final data = d.data();
          final flete = ((data['ingresoFlete'] ?? 0) as num).toDouble();
          final gastos = ((data['totalGastos'] ?? 0) as num).toDouble();
          totalUtilidad += flete - gastos;
          totalPagar += _pagoDeViaje(data, _comision);
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      const Text(
                        'UTILIDAD ESTIMADA  |  PAGOS CHOFERES',
                        style: TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          Column(
                            children: [
                              const Text(
                                'Utilidad',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.white60,
                                ),
                              ),
                              Text(
                                widget.currency.format(totalUtilidad),
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.greenAccent,
                                ),
                              ),
                            ],
                          ),
                          Column(
                            children: [
                              const Text(
                                'Choferes',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.white60,
                                ),
                              ),
                              Text(
                                widget.currency.format(totalPagar),
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFFF97316),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Slider(
                        value: _comision,
                        min: 0.05,
                        max: 0.35,
                        divisions: 30,
                        activeColor: const Color(0xFFF97316),
                        label:
                            'Comisión base: ${(_comision * 100).toStringAsFixed(0)}%',
                        onChanged: (v) => setState(() => _comision = v),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFF97316),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: docs.isEmpty || _exportando
                    ? null
                    : () async {
                        setState(() => _exportando = true);
                        try {
                          await widget.onGenerateAdminPdf(docs, _comision);
                        } catch (e) {
                          _avisarErrorPdf(e);
                        } finally {
                          if (mounted) setState(() => _exportando = false);
                        }
                      },
                icon: const Icon(Icons.assessment_outlined),
                label: const Text(
                  'PDF Admin: Gastos por Viaje y Utilidad',
                ),
              ),
              const SizedBox(height: 18),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Liquidación para Operador',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String?>(
                        initialValue: _selectedDriver,
                        decoration: const InputDecoration(
                          labelText: 'Operador (o todos)',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('Todos los operadores'),
                          ),
                          ...drivers.map(
                            (name) => DropdownMenuItem<String?>(
                              value: name,
                              child: Text(name),
                            ),
                          ),
                        ],
                        onChanged: (val) =>
                            setState(() => _selectedDriver = val),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.greenAccent,
                          side: const BorderSide(color: Colors.greenAccent),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                        ),
                        onPressed: docs.isEmpty || _exportando
                            ? null
                            : () async {
                                setState(() => _exportando = true);
                                try {
                                  await widget.onGenerateDriverPdf(
                                    docs,
                                    _comision,
                                    _selectedDriver,
                                  );
                                } catch (e) {
                                  _avisarErrorPdf(e);
                                } finally {
                                  if (mounted) {
                                    setState(() => _exportando = false);
                                  }
                                }
                              },
                        icon: const Icon(Icons.receipt_long),
                        label: const Text(
                          'PDF Operador: Desglose y Liquidación',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ============================================================================
// 4. UNIDADES (ACTIVAR / DESACTIVAR + EDITAR, SIN BORRAR)
// ============================================================================
class _UnidadesCrudTab extends StatelessWidget {
  final CollectionReference<Map<String, dynamic>> vehiclesCol;
  const _UnidadesCrudTab({required this.vehiclesCol});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton(
        backgroundColor: const Color(0xFFF97316),
        onPressed: () => _openForm(context),
        child: const Icon(Icons.add, color: Colors.white),
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: vehiclesCol.snapshots(),
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(
              child: Text('Error al cargar unidades: ${snap.error}'),
            );
          }
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final docs = snap.data!.docs;
          if (docs.isEmpty) {
            return const Center(
              child: Text('Sin unidades. Toca + para agregar.'),
            );
          }
          final vehicles = docs.map(Vehicle.fromDoc).toList();
          return ListView.builder(
            itemCount: vehicles.length,
            itemBuilder: (context, i) {
              final v = vehicles[i];
              final docRef = docs[i].reference;
              final seguro = v.insurancePolicy.isNotEmpty
                  ? 'Póliza: ${v.insurancePolicy}'
                  : 'Sin póliza';
              final obs = v.unitObservations.isNotEmpty
                  ? ' • ${v.unitObservations}'
                  : '';
              final estado = v.active ? 'ACTIVA' : 'INACTIVA';

              return Card(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: ListTile(
                  leading: Icon(
                    Icons.local_shipping,
                    color: v.active ? const Color(0xFFF97316) : Colors.grey,
                  ),
                  title: Text('${v.displayName}  [$estado]'),
                  subtitle: Text('$seguro$obs'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Editar unidad',
                        icon: const Icon(Icons.edit),
                        onPressed: () => _openForm(context, vehicle: v),
                      ),
                      Switch(
                        value: v.active,
                        activeThumbColor: const Color(0xFFF97316),
                        onChanged: (val) => docRef.update({'active': val}),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  void _openForm(BuildContext context, {Vehicle? vehicle}) {
    final ecoCtrl = TextEditingController(text: vehicle?.eco ?? '');
    final brandCtrl = TextEditingController(text: vehicle?.brand ?? '');
    final modelCtrl = TextEditingController(text: vehicle?.model ?? '');
    final plateCtrl = TextEditingController(text: vehicle?.plate ?? '');
    final policyCtrl =
        TextEditingController(text: vehicle?.insurancePolicy ?? '');
    final obsCtrl =
        TextEditingController(text: vehicle?.unitObservations ?? '');
    bool guardando = false;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: Text(vehicle == null ? 'Nueva Unidad' : 'Editar Unidad'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ecoCtrl,
                decoration: const InputDecoration(
                  labelText: 'Económico (opcional, ej. Unidad 01)',
                ),
              ),
              TextField(
                controller: brandCtrl,
                decoration: const InputDecoration(
                  labelText: 'Marca (ej. Freightliner)',
                ),
              ),
              TextField(
                controller: modelCtrl,
                decoration: const InputDecoration(
                  labelText: 'Modelo (ej. M2 / Torton)',
                ),
              ),
              TextField(
                controller: plateCtrl,
                decoration: const InputDecoration(labelText: 'Placas'),
              ),
              TextField(
                controller: policyCtrl,
                decoration: const InputDecoration(labelText: 'Póliza de seguro'),
              ),
              TextField(
                controller: obsCtrl,
                decoration: const InputDecoration(
                  labelText: 'Observaciones / Color',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () async {
              if (guardando) return;
              if (plateCtrl.text.trim().isEmpty) {
                showDialog(
                  context: ctx,
                  builder: (_) => const AlertDialog(
                    content: Text('Captura las placas.'),
                  ),
                );
                return;
              }
              final ecoText = ecoCtrl.text.trim();
              final payload = Vehicle(
                id: vehicle?.id ?? '',
                brand: brandCtrl.text.trim(),
                model: modelCtrl.text.trim(),
                plate: plateCtrl.text.trim().toUpperCase(),
                insurancePolicy: policyCtrl.text.trim().toUpperCase(),
                unitObservations: obsCtrl.text.trim(),
                eco: ecoText.isEmpty ? null : ecoText,
                assignedDriverId: vehicle?.assignedDriverId,
                assignedDriverName: vehicle?.assignedDriverName,
                active: vehicle?.active ?? true,
              ).toMap();

              guardando = true;
              try {
                if (vehicle == null) {
                  await vehiclesCol.add(payload);
                } else {
                  await vehiclesCol.doc(vehicle.id).update(payload);
                }
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                guardando = false;
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('No se pudo guardar: $e')),
                  );
                }
              }
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 5. USUARIOS CRUD
// ============================================================================
class _UsuariosCrudTab extends StatelessWidget {
  final CollectionReference<Map<String, dynamic>> usersCol;
  const _UsuariosCrudTab({required this.usersCol});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: usersCol.snapshots(),
      builder: (context, snap) {
        final docs = snap.data?.docs ?? [];
        return ListView.builder(
          itemCount: docs.length,
          itemBuilder: (context, i) {
            final doc = docs[i];
            final d = doc.data();
            final active = d['active'] != false;
            final role = (d['role'] ?? 'chofer').toString();

            return Card(
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: ListTile(
                title: Text('${d['name'] ?? 'Usuario'} (${role.toUpperCase()})'),
                subtitle: Text('${d['email'] ?? ''}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Switch(
                      value: active,
                      activeThumbColor: const Color(0xFFF97316),
                      onChanged: (v) => doc.reference.update({'active': v}),
                    ),
                    PopupMenuButton<String>(
                      onSelected: (newRole) =>
                          doc.reference.update({'role': newRole}),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'admin', child: Text('Hacer Admin')),
                        PopupMenuItem(
                          value: 'monitoreo',
                          child: Text('Hacer Monitoreo'),
                        ),
                        PopupMenuItem(
                          value: 'chofer',
                          child: Text('Hacer Chofer'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}