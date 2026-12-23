import 'dart:async';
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

/// Lee la URL de imagen del comprobante sin importar con qué llave se guardó.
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
// ETAPAS, HORAS Y RENDIMIENTO DE COMBUSTIBLE
// ============================================================================
enum _EtapaAdmin {
  asignado('asignado', 'Asignado', Icons.assignment_ind, Colors.blueGrey),
  porCarga('por_carga', 'Por carga', Icons.inventory_2, Colors.orange),
  ida('ida', 'En ida', Icons.local_shipping, Colors.lightBlueAccent),
  descansoIda('descanso_ida', 'Pausa ida', Icons.pause_circle_filled, Colors.amber),
  entrega('entrega', 'Entrega', Icons.where_to_vote, Colors.cyanAccent),
  regreso('regreso', 'En regreso', Icons.keyboard_return, Colors.greenAccent),
  descansoRegreso('descanso_regreso', 'Pausa regreso', Icons.pause_circle_filled, Colors.amber),
  finalizado('finalizado', 'Finalizado', Icons.check_circle, Colors.greenAccent);

  final String code;
  final String label;
  final IconData icon;
  final Color color;

  const _EtapaAdmin(this.code, this.label, this.icon, this.color);

  bool get esPausa => this == descansoIda || this == descansoRegreso;

  static _EtapaAdmin fromData(Map<String, dynamic> data) {
    final status = (data['status'] ?? 'pendiente').toString().toLowerCase();
    if (status == 'completed' || status == 'completado') {
      return _EtapaAdmin.finalizado;
    }
    final code = (data['etapaActual'] ?? '').toString();
    return _EtapaAdmin.values.firstWhere(
      (e) => e.code == code,
      orElse: () => (status == 'in_progress' || status == 'en_ruta')
          ? _EtapaAdmin.ida
          : _EtapaAdmin.asignado,
    );
  }
}

class _HorasViaje {
  final Duration ida;
  final Duration regreso;
  final Duration descanso;

  const _HorasViaje({
    required this.ida,
    required this.regreso,
    required this.descanso,
  });
}

String _fmtHoras(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).abs();
  return '${h}h ${m.toString().padLeft(2, '0')}m';
}

_HorasViaje _calcularHorasAdmin(Map<String, dynamic> data, DateTime ahora) {
  final rawTramos = data['tramosEtapas'];
  if (rawTramos is List && rawTramos.isNotEmpty) {
    Duration ida = Duration.zero;
    Duration regreso = Duration.zero;
    Duration descanso = Duration.zero;

    for (final item in rawTramos) {
      if (item is! Map) continue;
      final etapa = (item['etapa'] ?? '').toString();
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
    return _HorasViaje(ida: ida, regreso: regreso, descanso: descanso);
  }

  return _HorasViaje(
    ida: Duration(minutes: (data['horasIdaMin'] as num?)?.toInt() ?? 0),
    regreso: Duration(minutes: (data['horasRegresoMin'] as num?)?.toInt() ?? 0),
    descanso: Duration(minutes: (data['horasDescansoMin'] as num?)?.toInt() ?? 0),
  );
}

class _RendimientoInfo {
  final double kmRecorridos;
  final double litros;

  const _RendimientoInfo({
    required this.kmRecorridos,
    required this.litros,
  });

  double? get kmPorLitro =>
      (kmRecorridos > 0 && litros > 0) ? (kmRecorridos / litros) : null;
}

double _extraerLitrosDeGastos(List<Map<String, dynamic>> gastos) {
  double total = 0;
  final regexLitros = RegExp(
    r'(\d+(?:[.,]\d+)?)\s*(?:l|lt|lts|litro|litros)\b',
    caseSensitive: false,
  );
  for (final g in gastos) {
    final tipo = (g['tipo'] ?? 'gasto').toString();
    if (tipo == 'aportacion') continue;
    final cap = g['litros'];
    if (cap is num && cap > 0) {
      total += cap.toDouble();
      continue;
    }
    final concepto = (g['concepto'] ?? '').toString();
    if (concepto.toLowerCase().contains('diésel') ||
        concepto.toLowerCase().contains('diesel') ||
        concepto.toLowerCase().contains('combustible')) {
      final match = regexLitros.firstMatch(concepto);
      if (match != null) {
        final val = double.tryParse(match.group(1)!.replaceAll(',', '.'));
        if (val != null && val > 0) total += val;
      }
    }
  }
  return total;
}

_RendimientoInfo _calcularRendimiento(
  Map<String, dynamic> data, {
  List<Map<String, dynamic>> gastos = const [],
}) {
  final kmIni = ((data['odometerStart'] ?? 0) as num).toDouble();
  final kmFin = ((data['odometerEnd'] ?? 0) as num).toDouble();
  final kmRecorridos = (kmFin > kmIni && kmIni > 0) ? (kmFin - kmIni) : 0.0;

  double litros = ((data['litrosDiesel'] ?? data['litros'] ?? 0) as num).toDouble();
  if (litros <= 0 && gastos.isNotEmpty) {
    litros = _extraerLitrosDeGastos(gastos);
  }
  return _RendimientoInfo(kmRecorridos: kmRecorridos, litros: litros);
}

enum _ModoPeriodo { semana, mes, rango }

class _PeriodoFiltro {
  final _ModoPeriodo modo;
  final DateTime inicio;
  final DateTime finExclusivo;

  const _PeriodoFiltro({
    required this.modo,
    required this.inicio,
    required this.finExclusivo,
  });

  factory _PeriodoFiltro.semanaActual() {
    final hoy = DateTime.now();
    final d = DateTime(hoy.year, hoy.month, hoy.day);
    final lun = d.subtract(Duration(days: d.weekday - DateTime.monday));
    return _PeriodoFiltro(
      modo: _ModoPeriodo.semana,
      inicio: lun,
      finExclusivo: lun.add(const Duration(days: 7)),
    );
  }

  factory _PeriodoFiltro.mesActual() {
    final hoy = DateTime.now();
    final ini = DateTime(hoy.year, hoy.month, 1);
    final fin = DateTime(hoy.year, hoy.month + 1, 1);
    return _PeriodoFiltro(
      modo: _ModoPeriodo.mes,
      inicio: ini,
      finExclusivo: fin,
    );
  }

  _PeriodoFiltro anterior() {
    if (modo == _ModoPeriodo.semana) {
      final lun = inicio.subtract(const Duration(days: 7));
      return _PeriodoFiltro(
        modo: modo,
        inicio: lun,
        finExclusivo: lun.add(const Duration(days: 7)),
      );
    }
    if (modo == _ModoPeriodo.mes) {
      final ini = DateTime(inicio.year, inicio.month - 1, 1);
      return _PeriodoFiltro(
        modo: modo,
        inicio: ini,
        finExclusivo: DateTime(ini.year, ini.month + 1, 1),
      );
    }
    final dias = finExclusivo.difference(inicio).inDays.clamp(1, 3650).toInt();
    return _PeriodoFiltro(
      modo: modo,
      inicio: inicio.subtract(Duration(days: dias)),
      finExclusivo: inicio,
    );
  }

  _PeriodoFiltro siguiente() {
    if (modo == _ModoPeriodo.semana) {
      final lun = inicio.add(const Duration(days: 7));
      return _PeriodoFiltro(
        modo: modo,
        inicio: lun,
        finExclusivo: lun.add(const Duration(days: 7)),
      );
    }
    if (modo == _ModoPeriodo.mes) {
      final ini = DateTime(inicio.year, inicio.month + 1, 1);
      return _PeriodoFiltro(
        modo: modo,
        inicio: ini,
        finExclusivo: DateTime(ini.year, ini.month + 1, 1),
      );
    }
    final dias = finExclusivo.difference(inicio).inDays.clamp(1, 3650).toInt();
    return _PeriodoFiltro(
      modo: modo,
      inicio: finExclusivo,
      finExclusivo: finExclusivo.add(Duration(days: dias)),
    );
  }

  String get etiqueta {
    final f = DateFormat('dd/MM/yyyy');
    final finInclusive = finExclusivo.subtract(const Duration(days: 1));
    if (modo == _ModoPeriodo.mes) {
      const meses = [
        'ENERO', 'FEBRERO', 'MARZO', 'ABRIL', 'MAYO', 'JUNIO',
        'JULIO', 'AGOSTO', 'SEPTIEMBRE', 'OCTUBRE', 'NOVIEMBRE', 'DICIEMBRE',
      ];
      return '${meses[inicio.month - 1]} ${inicio.year}';
    }
    return '${f.format(inicio)} - ${f.format(finInclusive)}';
  }

  String get nombreArchivo {
    final f = DateFormat('yyyyMMdd');
    final finInclusive = finExclusivo.subtract(const Duration(days: 1));
    return '${f.format(inicio)}_${f.format(finInclusive)}';
  }
}

final List<TextInputFormatter> _decimalFormatters = [
  TextInputFormatter.withFunction((anterior, nuevo) {
    final valido = RegExp(r'^[\d,]*\.?\d{0,2}$').hasMatch(nuevo.text);
    return valido ? nuevo : anterior;
  }),
];

void _verImagenCompleta(BuildContext context, String url, String titulo) {
  showDialog(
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

// ============================================================================
// FOTOS DEL VIAJE (TABLERO AL INICIAR CARGA Y AL FINALIZAR)
// ============================================================================
class _FotosViaje extends StatelessWidget {
  final Map<String, dynamic> data;
  final bool mostrarVacio;

  const _FotosViaje({required this.data, this.mostrarVacio = false});

  @override
  Widget build(BuildContext context) {
    const campos = {
      'fuelEvidenceUrl': 'Tablero de carga (inicio)',
      'deliveryEvidenceUrl': 'Entrega / tablero final',
    };
    final fotos = <MapEntry<String, String>>[];
    campos.forEach((campo, titulo) {
      final url = (data[campo] ?? '').toString().trim();
      if (url.startsWith('http')) fotos.add(MapEntry(titulo, url));
    });

    if (fotos.isEmpty) {
      if (!mostrarVacio) return const SizedBox.shrink();
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 6),
        child: Text('Este viaje no tiene fotos de tablero ni de entrega.',
            style: TextStyle(color: Colors.white54, fontSize: 12)),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: fotos.map((foto) {
          return GestureDetector(
            onTap: () => _verImagenCompleta(context, foto.value, foto.key),
            child: SizedBox(
              width: 130,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.network(
                      foto.value,
                      width: 130,
                      height: 95,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        width: 130,
                        height: 95,
                        color: Colors.black26,
                        child: const Icon(Icons.broken_image, color: Colors.white54),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(foto.key,
                      style: const TextStyle(fontSize: 10.5, color: Colors.white70)),
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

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
      _HistorialViajesTab(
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
          NavigationDestination(icon: Icon(Icons.add_road), label: 'Asignar'),
          NavigationDestination(icon: Icon(Icons.table_chart_outlined), label: 'Concentrado'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Historial'),
          NavigationDestination(icon: Icon(Icons.picture_as_pdf_outlined), label: 'PDF'),
          NavigationDestination(icon: Icon(Icons.local_shipping_outlined), label: 'Unidades'),
          NavigationDestination(icon: Icon(Icons.group_outlined), label: 'Usuarios'),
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
          snap.docs.map((g) => <String, dynamic>{'id': g.id, ...g.data()}).toList(),
        );
      }),
    );
    return Map<String, List<Map<String, dynamic>>>.fromEntries(entries);
  }

  // --------------------------------------------------------------------------
  // PDF 1: REPORTE ADMIN (INCLUYE HORAS + RENDIMIENTO DE COMBUSTIBLE)
  // --------------------------------------------------------------------------
  Future<void> _exportarPdfAdminDetallado(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> viajes,
    double porcentajeComisionChofer,
    _PeriodoFiltro periodo,
  ) async {
    final gastosMap = await _cargarGastosPorViaje(viajes);
    final doc = pw.Document();

    double totalFlete = 0;
    double totalCasetas = 0;
    double totalGastos = 0;
    double totalIngresosChofer = 0;
    double totalUtilidad = 0;
    double totalPagosChofer = 0;
    double totalKm = 0;
    double totalLitros = 0;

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
      final pagoChofer = _pagoDeViaje(data, porcentajeComisionChofer);

      final gastosViaje = gastosMap[d.id] ?? const [];
      final rend = _calcularRendimiento(data, gastos: gastosViaje);
      final horas = _calcularHorasAdmin(data, DateTime.now());
      final rendStr = rend.kmPorLitro != null
          ? '${rend.kmPorLitro!.toStringAsFixed(2)} km/L'
          : '-';

      double ingresosViaje = 0;
      double egresosViaje = 0;

      final detalleRows = gastosViaje.map((g) {
        final esIngreso = (g['tipo'] ?? 'gasto').toString() == 'aportacion';
        final monto = ((g['monto'] ?? 0) as num).toDouble();
        if (esIngreso) {
          ingresosViaje += monto;
        } else {
          egresosViaje += monto;
        }
        return [
          esIngreso ? 'Ingreso/Anticipo' : 'Egreso/Gasto',
          (g['concepto'] ?? '-').toString(),
          (g['personaPago'] ?? '-').toString(),
          (g['formaPago'] ?? '-').toString(),
          '${esIngreso ? '+' : '-'}${_currency.format(monto)}',
        ];
      }).toList();

      final utilidad = flete - egresosViaje;
      final margen = flete > 0 ? (utilidad / flete) * 100 : 0.0;

      totalFlete += flete;
      totalCasetas += casetas;
      totalGastos += egresosViaje;
      totalIngresosChofer += ingresosViaje;
      totalUtilidad += utilidad;
      totalPagosChofer += pagoChofer;
      totalKm += rend.kmRecorridos;
      totalLitros += rend.litros;

      resumenRows.add([
        folio,
        fechaStr,
        ruta,
        chofer,
        rendStr,
        _currency.format(flete),
        _currency.format(egresosViaje),
        _currency.format(utilidad),
        '${margen.toStringAsFixed(1)}%',
      ]);

      bloquesViaje.addAll([
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Expanded(
              child: pw.Text(
                '$folio  |  $fechaStr  |  $ruta',
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
              ),
            ),
            pw.Text(
              'Utilidad: ${_currency.format(utilidad)} (${margen.toStringAsFixed(1)}%)',
              style: pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                fontSize: 10,
                color: utilidad >= 0 ? PdfColors.green800 : PdfColors.red800,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          'Cliente: $cliente  |  Operador: $chofer  |  Km: ${rend.kmRecorridos.toStringAsFixed(1)}  |  Litros: ${rend.litros.toStringAsFixed(1)}  |  Rend: $rendStr  |  Horas (Ida/Reg/Desc): ${_fmtHoras(horas.ida)} / ${_fmtHoras(horas.regreso)} / ${_fmtHoras(horas.descanso)}',
          style: const pw.TextStyle(fontSize: 8.0, color: PdfColors.grey800),
        ),
        pw.Text(
          'Flete: ${_currency.format(flete)}  |  Casetas: ${_currency.format(casetas)}  |  Ingresos ch.: ${_currency.format(ingresosViaje)}  |  Egresos: ${_currency.format(egresosViaje)}  |  Comisión: ${_currency.format(pagoChofer)}',
          style: const pw.TextStyle(fontSize: 8.0, color: PdfColors.grey700),
        ),
        if (detalleRows.isNotEmpty) ...[
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            headers: const ['Tipo', 'Concepto', 'Persona', 'Forma', 'Monto'],
            data: detalleRows,
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellAlignments: {4: pw.Alignment.centerRight},
          ),
        ] else ...[
          pw.SizedBox(height: 4),
          pw.Text(
            'Sin movimientos registrados.',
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
    final rendGlobal =
        (totalKm > 0 && totalLitros > 0) ? '${(totalKm / totalLitros).toStringAsFixed(2)} km/L' : '-';

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.landscape,
        maxPages: 500,
        margin: const pw.EdgeInsets.all(20),
        build: (context) => [
          pw.Text(
            'REPORTE ADMINISTRATIVO - RUTAS TRUCK',
            style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            'Periodo: ${periodo.etiqueta}  |  Generado: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
          ),
          pw.SizedBox(height: 10),
          pw.TableHelper.fromTextArray(
            headers: const [
              'Folio',
              'Fecha',
              'Ruta',
              'Operador',
              'Rend.',
              'Flete',
              'Egresos',
              'Utilidad',
              'Margen',
            ],
            data: resumenRows,
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellAlignments: {
              4: pw.Alignment.centerRight,
              5: pw.Alignment.centerRight,
              6: pw.Alignment.centerRight,
              7: pw.Alignment.centerRight,
              8: pw.Alignment.centerRight,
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
                pw.Text('Fletes: ${_currency.format(totalFlete)}',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5)),
                pw.Text('Casetas: ${_currency.format(totalCasetas)}',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5)),
                pw.Text('Egresos: ${_currency.format(totalGastos)}',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5)),
                pw.Text('Utilidad: ${_currency.format(totalUtilidad)} (${margenGlobal.toStringAsFixed(1)}%)',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5)),
                pw.Text('Comisiones: ${_currency.format(totalPagosChofer)}',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5)),
                pw.Text('Rend. global: $rendGlobal',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5)),
              ],
            ),
          ),
          pw.SizedBox(height: 14),
          pw.Text(
            'DESGLOSE DE INGRESOS, EGRESOS, HORAS Y RENDIMIENTO POR VIAJE',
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
      filename: 'admin_${periodo.nombreArchivo}.pdf',
    );
  }

  // --------------------------------------------------------------------------
  // PDF 2: LIQUIDACIÓN OPERADOR
  // --------------------------------------------------------------------------
  Future<void> _exportarPdfOperador(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> viajes,
    double porcentajeComisionChofer,
    String? driverFilter,
    _PeriodoFiltro periodo,
  ) async {
    final filtrados = driverFilter == null
        ? viajes
        : viajes
            .where((d) =>
                (d.data()['driverName'] ?? 'Sin asignar').toString() == driverFilter)
            .toList();

    final gastosMap = await _cargarGastosPorViaje(filtrados);
    final doc = pw.Document();

    double totalComisiones = 0;
    double totalIngresos = 0;
    double totalEgresos = 0;

    final bloquesViaje = <pw.Widget>[];

    for (final d in filtrados) {
      final data = d.data();
      final folio = (data['folio'] ?? d.id).toString();
      final fechaTs = data['fecha'] as Timestamp?;
      final fechaStr = fechaTs != null
          ? DateFormat('dd/MM/yyyy').format(fechaTs.toDate())
          : '-';
      final ruta = (data['origenDestino'] ?? '-').toString();
      final chofer = (data['driverName'] ?? 'Sin asignar').toString();
      final pagoChofer = _pagoDeViaje(data, porcentajeComisionChofer);
      final horas = _calcularHorasAdmin(data, DateTime.now());

      double ingresosViaje = 0;
      double egresosViaje = 0;
      final detalleRows = <List<String>>[];

      for (final g in gastosMap[d.id] ?? const []) {
        final monto = ((g['monto'] ?? 0) as num).toDouble();
        final esIngreso = (g['tipo'] ?? 'gasto').toString() == 'aportacion';
        if (esIngreso) {
          ingresosViaje += monto;
        } else {
          egresosViaje += monto;
        }
        detalleRows.add([
          esIngreso ? 'Ingreso/Anticipo' : 'Egreso/Gasto',
          (g['concepto'] ?? '-').toString(),
          (g['formaPago'] ?? '-').toString(),
          '${esIngreso ? '+' : '-'}${_currency.format(monto)}',
        ]);
      }

      totalComisiones += pagoChofer;
      totalIngresos += ingresosViaje;
      totalEgresos += egresosViaje;

      final saldoComprobar = ingresosViaje - egresosViaje;

      bloquesViaje.addAll([
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Expanded(
              child: pw.Text(
                '$folio  |  $fechaStr  |  $ruta${driverFilter == null ? ' ($chofer)' : ''}',
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
              ),
            ),
            pw.Text(
              'Comisión: ${_currency.format(pagoChofer)}',
              style: pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                fontSize: 10,
                color: PdfColors.orange900,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          'Ingresos: ${_currency.format(ingresosViaje)}  |  Egresos: ${_currency.format(egresosViaje)}  |  Saldo: ${_currency.format(saldoComprobar)}  |  Horas (Ida/Reg/Desc): ${_fmtHoras(horas.ida)} / ${_fmtHoras(horas.regreso)} / ${_fmtHoras(horas.descanso)}',
          style: const pw.TextStyle(fontSize: 8.2, color: PdfColors.grey800),
        ),
        if (detalleRows.isNotEmpty) ...[
          pw.SizedBox(height: 5),
          pw.TableHelper.fromTextArray(
            headers: const ['Tipo', 'Concepto', 'Forma', 'Monto'],
            data: detalleRows,
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellAlignments: {3: pw.Alignment.centerRight},
          ),
        ] else ...[
          pw.SizedBox(height: 3),
          pw.Text(
            'Sin ingresos ni egresos registrados en este viaje.',
            style: pw.TextStyle(
              fontSize: 8,
              fontStyle: pw.FontStyle.italic,
              color: PdfColors.grey600,
            ),
          ),
        ],
        pw.Divider(color: PdfColors.grey400, height: 14),
      ]);
    }

    final saldoGastos = totalIngresos - totalEgresos;
    final netoOperador = totalComisiones - saldoGastos;
    final tituloChofer = driverFilter ?? 'TODOS LOS OPERADORES';

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter.portrait,
        maxPages: 500,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => [
          pw.Text(
            'HOJA DE LIQUIDACIÓN - OPERADOR',
            style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            'Operador: $tituloChofer  |  Periodo: ${periodo.etiqueta}',
            style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.grey700),
          ),
          pw.Text(
            'Generado: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey600),
          ),
          pw.SizedBox(height: 12),
          ...bloquesViaje,
          pw.SizedBox(height: 8),
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey500),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('RESUMEN DE LIQUIDACIÓN',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
                pw.SizedBox(height: 6),
                pw.Text('Comisiones del periodo: ${_currency.format(totalComisiones)}'),
                pw.Text('Total ingresos/anticipos recibidos: ${_currency.format(totalIngresos)}'),
                pw.Text('Total egresos/gastos comprobados: ${_currency.format(totalEgresos)}'),
                pw.Text('Saldo de anticipos (Ingresos - Egresos): ${_currency.format(saldoGastos)}'),
                pw.Divider(),
                pw.Text(
                  'NETO A LIQUIDAR AL OPERADOR: ${_currency.format(netoOperador)}',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 12),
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
      filename: 'operador_${safeName}_${periodo.nombreArchivo}.pdf',
    );
  }
}

// ============================================================================
// CHIP ANIMADO DE ESTADO + HORAS + RENDIMIENTO (REUTILIZABLE)
// ============================================================================
class _ResumenOperativoChip extends StatefulWidget {
  final Map<String, dynamic> data;
  final List<Map<String, dynamic>>? gastos;

  const _ResumenOperativoChip({
    required this.data,
    this.gastos,
  });

  @override
  State<_ResumenOperativoChip> createState() => _ResumenOperativoChipState();
}

class _ResumenOperativoChipState extends State<_ResumenOperativoChip>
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
    final etapa = _EtapaAdmin.fromData(widget.data);
    final horas = _calcularHorasAdmin(widget.data, DateTime.now());
    final rend = _calcularRendimiento(
      widget.data,
      gastos: widget.gastos ?? const [],
    );

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        AnimatedBuilder(
          animation: _pulseCtrl,
          builder: (context, _) {
            final scale = etapa.esPausa ? (0.96 + _pulseCtrl.value * 0.06) : 1.0;
            return Transform.scale(
              scale: scale,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: etapa.color.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: etapa.color.withValues(alpha: etapa.esPausa ? 0.9 : 0.5),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(etapa.icon, size: 12, color: etapa.color),
                    const SizedBox(width: 4),
                    Text(
                      etapa.label.toUpperCase(),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: etapa.color,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        _miniTag(
          Icons.schedule,
          'Ida ${_fmtHoras(horas.ida)} • Reg ${_fmtHoras(horas.regreso)} • Desc ${_fmtHoras(horas.descanso)}',
          Colors.white70,
        ),
        if (rend.kmRecorridos > 0 || rend.litros > 0)
          _miniTag(
            Icons.local_gas_station,
            rend.kmPorLitro != null
                ? '${rend.kmPorLitro!.toStringAsFixed(2)} km/L (${rend.kmRecorridos.toStringAsFixed(0)} km / ${rend.litros.toStringAsFixed(1)} L)'
                : '${rend.kmRecorridos.toStringAsFixed(0)} km • ${rend.litros.toStringAsFixed(1)} L',
            rend.kmPorLitro != null ? Colors.greenAccent : Colors.amberAccent,
          ),
      ],
    );
  }

  Widget _miniTag(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black26,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              style: TextStyle(fontSize: 10.5, color: color, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// SELECTOR REUTILIZABLE: SEMANA / MES / RANGO
// ============================================================================
class _PeriodoSelectorBar extends StatelessWidget {
  final _PeriodoFiltro periodo;
  final ValueChanged<_PeriodoFiltro> onChanged;

  const _PeriodoSelectorBar({
    required this.periodo,
    required this.onChanged,
  });

  Future<void> _elegirRango(BuildContext context) async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2023),
      lastDate: DateTime(2035),
      initialDateRange: DateTimeRange(
        start: periodo.inicio,
        end: periodo.finExclusivo.subtract(const Duration(days: 1)),
      ),
    );
    if (picked == null) return;
    final ini = DateTime(picked.start.year, picked.start.month, picked.start.day);
    final fin = DateTime(picked.end.year, picked.end.month, picked.end.day)
        .add(const Duration(days: 1));
    onChanged(
      _PeriodoFiltro(modo: _ModoPeriodo.rango, inicio: ini, finExclusivo: fin),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: ChoiceChip(
                  label: const Center(child: Text('Semana')),
                  selected: periodo.modo == _ModoPeriodo.semana,
                  selectedColor: const Color(0xFFF97316).withValues(alpha: 0.35),
                  onSelected: (_) => onChanged(_PeriodoFiltro.semanaActual()),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: ChoiceChip(
                  label: const Center(child: Text('Mes')),
                  selected: periodo.modo == _ModoPeriodo.mes,
                  selectedColor: const Color(0xFFF97316).withValues(alpha: 0.35),
                  onSelected: (_) => onChanged(_PeriodoFiltro.mesActual()),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: ChoiceChip(
                  label: const Center(child: Text('Rango')),
                  selected: periodo.modo == _ModoPeriodo.rango,
                  selectedColor: const Color(0xFFF97316).withValues(alpha: 0.35),
                  onSelected: (_) => _elegirRango(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              IconButton(
                tooltip: 'Anterior',
                icon: const Icon(Icons.chevron_left),
                onPressed: () => onChanged(periodo.anterior()),
              ),
              Expanded(
                child: InkWell(
                  onTap: () => _elegirRango(context),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        periodo.etiqueta,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                      ),
                      const Text(
                        'Toca para elegir rango de fechas',
                        style: TextStyle(fontSize: 10.5, color: Colors.white54),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Siguiente',
                icon: const Icon(Icons.chevron_right),
                onPressed: () => onChanged(periodo.siguiente()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// 1. CREAR Y ASIGNAR VIAJE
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
      FirebaseFirestore.instance.collection('config_truck').doc('counters').snapshots();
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
        const SnackBar(content: Text('Completa origen, destino, chofer y unidad.')),
      );
      return;
    }
    if (flete == null ||
        casetas == null ||
        comisionPct == null ||
        pagoChofer == null ||
        flete <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Revisa los montos: Ingreso Flete debe ser mayor a 0.')),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final db = FirebaseFirestore.instance;
      final counterRef = db.collection('config_truck').doc('counters');

      final folio = await db.runTransaction<String>((tx) async {
        final counterSnap = await tx.get(counterRef);
        final last = ((counterSnap.data()?['lastViajeSeq'] ?? 0) as num).toInt();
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
          {'lastViajeSeq': next, 'updatedAt': FieldValue.serverTimestamp()},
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
          'unidadChofer': '${_selectedVehicleLabel ?? ''} - ${_selectedDriverName ?? ''}',
          'ingresoFlete': flete,
          'casetas': casetas,
          'totalCobrar': flete + casetas,
          'totalIngresos': 0.0,
          'totalGastos': 0.0,
          'utilidadNeta': flete,
          'comisionChoferPct': comisionPct,
          'pagoChofer': pagoChofer,
          'pagado': false,
          'status': 'pendiente',
          'etapaActual': 'asignado',
          'tramosEtapas': [],
          'horasIdaMin': 0,
          'horasRegresoMin': 0,
          'horasDescansoMin': 0,
          'litrosDiesel': 0.0,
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
                    final last = ((snap.data?.data()?['lastViajeSeq'] ?? 0) as num).toInt();
                    final nextFolio = 'VJ-${(last + 1).toString().padLeft(3, '0')}';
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
              final vehicles = docs.map(Vehicle.fromDoc).where((v) => v.active).toList();
              return DropdownButtonFormField<String>(
                initialValue: vehicles.any((v) => v.id == _selectedVehicleId)
                    ? _selectedVehicleId
                    : null,
                decoration: const InputDecoration(
                  labelText: 'Asignar Unidad (Activas)',
                  border: OutlineInputBorder(),
                ),
                items: vehicles
                    .map((v) => DropdownMenuItem(value: v.id, child: Text(v.displayName)))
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
                  decoration: const InputDecoration(labelText: 'Origen', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _destinoCtrl,
                  decoration: const InputDecoration(labelText: 'Destino', border: OutlineInputBorder()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _clienteCtrl,
            decoration: const InputDecoration(labelText: 'Cliente', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _fleteCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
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
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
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
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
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
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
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
// 2. CONCENTRADO (ETAPA + HORAS + RENDIMIENTO + EDITAR LITROS)
// ============================================================================
class _ConcentradoViajesTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final NumberFormat currency;

  const _ConcentradoViajesTab({
    required this.viajesCol,
    required this.currency,
  });

  @override
  State<_ConcentradoViajesTab> createState() => _ConcentradoViajesTabState();
}

class _ConcentradoViajesTabState extends State<_ConcentradoViajesTab> {
  _PeriodoFiltro _periodo = _PeriodoFiltro.semanaActual();
  late Stream<QuerySnapshot<Map<String, dynamic>>> _stream =
      _crearStream(_periodo);

  Stream<QuerySnapshot<Map<String, dynamic>>> _crearStream(_PeriodoFiltro p) {
    return widget.viajesCol
        .where('fecha', isGreaterThanOrEqualTo: Timestamp.fromDate(p.inicio))
        .where('fecha', isLessThan: Timestamp.fromDate(p.finExclusivo))
        .orderBy('fecha', descending: true)
        .snapshots();
  }

  void _cambiarPeriodo(_PeriodoFiltro nuevo) {
    setState(() {
      _periodo = nuevo;
      _stream = _crearStream(nuevo);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _PeriodoSelectorBar(periodo: _periodo, onChanged: _cambiarPeriodo),
        Expanded(
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _stream,
            builder: (context, snap) {
              if (snap.hasError) {
                return Center(child: Text('Error al cargar viajes: ${snap.error}'));
              }
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final docs = snap.data!.docs;
              double totalFlete = 0;
              double cobrado = 0;
              double faltante = 0;

              for (final d in docs) {
                final data = d.data();
                final total =
                    ((data['totalCobrar'] ?? data['ingresoFlete'] ?? 0) as num).toDouble();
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
                        _KpiCard(title: 'TOTALES', value: widget.currency.format(totalFlete)),
                        const SizedBox(width: 8),
                        _KpiCard(
                          title: 'COBRADO',
                          value: widget.currency.format(cobrado),
                          color: Colors.greenAccent,
                        ),
                        const SizedBox(width: 8),
                        _KpiCard(
                          title: 'FALTANTE',
                          value: widget.currency.format(faltante),
                          color: const Color(0xFFF97316),
                        ),
                      ],
                    ),
                  ),
                  if (docs.isEmpty)
                    const Expanded(
                      child: Center(
                        child: Text('Sin viajes en este periodo.',
                            style: TextStyle(color: Colors.white60)),
                      ),
                    )
                  else
                    Expanded(
                      child: ListView.builder(
                        itemCount: docs.length,
                        itemBuilder: (context, i) {
                          final doc = docs[i];
                          final d = doc.data();
                          final folio = (d['folio'] ?? doc.id).toString();
                          final ruta = (d['origenDestino'] ?? '-').toString();
                          final fechaTs = d['fecha'] as Timestamp?;
                          final fechaStr = fechaTs != null
                              ? DateFormat('dd/MM/yyyy').format(fechaTs.toDate())
                              : '-';
                          final flete = ((d['ingresoFlete'] ?? 0) as num).toDouble();
                          final casetas = ((d['casetas'] ?? 0) as num).toDouble();
                          final ingresos = ((d['totalIngresos'] ?? 0) as num).toDouble();
                          final gastos = ((d['totalGastos'] ?? 0) as num).toDouble();
                          final saldoPorComprobar = ingresos - gastos;
                          final pagoChofer = _pagoDeViaje(d, 0.15);
                          final utilidad = flete - gastos;
                          final pagado = d['pagado'] == true;

                          return Card(
                            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => _abrirDialogoMovimientos(context, doc),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '$folio • $ruta',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 15,
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'Editar casetas / comisión / litros',
                                          icon: const Icon(Icons.edit_note, color: Color(0xFFF97316)),
                                          onPressed: () => _editarViajeFinanzas(context, doc),
                                        ),
                                        Switch(
                                          value: pagado,
                                          activeThumbColor: const Color(0xFFF97316),
                                          onChanged: (v) => doc.reference.update({'pagado': v}),
                                        ),
                                      ],
                                    ),
                                    _ResumenOperativoChip(data: d),
                                    _FotosViaje(data: d),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Fecha: $fechaStr | Cliente: ${d['cliente'] ?? '-'} | Chofer: ${d['driverName'] ?? '-'}\n'
                                      'Flete: ${widget.currency.format(flete)} | Casetas: ${widget.currency.format(casetas)} | '
                                      'Utilidad: ${widget.currency.format(utilidad)}\n'
                                      'Ingresos ch.: ${widget.currency.format(ingresos)} | Egresos: ${widget.currency.format(gastos)} | '
                                      'Saldo: ${widget.currency.format(saldoPorComprobar)} | Chofer: ${widget.currency.format(pagoChofer)}',
                                      style: const TextStyle(fontSize: 12, color: Colors.white70),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  void _editarViajeFinanzas(
    BuildContext context,
    QueryDocumentSnapshot<Map<String, dynamic>> viajeDoc,
  ) {
    final d = viajeDoc.data();
    final flete = ((d['ingresoFlete'] ?? 0) as num).toDouble();
    final casetasCtrl = TextEditingController(
      text: ((d['casetas'] ?? 0) as num).toStringAsFixed(2),
    );
    final pctCtrl = TextEditingController(
      text: ((d['comisionChoferPct'] ?? 15) as num).toString(),
    );
    final pagoCtrl = TextEditingController(
      text: _pagoDeViaje(d, 0.15).toStringAsFixed(2),
    );
    final litrosCtrl = TextEditingController(
      text: ((d['litrosDiesel'] ?? 0) as num).toString(),
    );

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: Text('Editar Viaje • ${viajeDoc.id}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Flete: ${widget.currency.format(flete)}'),
              const SizedBox(height: 10),
              TextField(
                controller: casetasCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: _decimalFormatters,
                decoration: const InputDecoration(
                  labelText: 'Casetas (\$)',
                  prefixText: '\$ ',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pctCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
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
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: _decimalFormatters,
                decoration: const InputDecoration(
                  labelText: 'Pago Chofer (\$)',
                  prefixText: '\$ ',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: litrosCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: _decimalFormatters,
                decoration: const InputDecoration(
                  labelText: 'Litros diésel cargados (para km/L)',
                  suffixText: 'L',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFF97316),
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              final casetas = _leerMonto(casetasCtrl.text);
              final pct = _leerMonto(pctCtrl.text);
              final pago = _leerMonto(pagoCtrl.text);
              final litros = _leerMonto(litrosCtrl.text);
              if (casetas == null || pct == null || pago == null || litros == null || pct > 100) {
                return;
              }
              try {
                await viajeDoc.reference.update({
                  'casetas': casetas,
                  'totalCobrar': flete + casetas,
                  'comisionChoferPct': pct,
                  'pagoChofer': pago,
                  'litrosDiesel': litros,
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

  void _abrirDialogoMovimientos(
    BuildContext context,
    QueryDocumentSnapshot<Map<String, dynamic>> viajeDoc,
  ) {
    final viajeData = viajeDoc.data();
    final choferDefault = (viajeData['driverName'] ?? 'Operador').toString();
    final conceptoCtrl = TextEditingController();
    final personaCtrl = TextEditingController(text: choferDefault);
    final montoCtrl = TextEditingController();
    String formaPago = 'Transferencia';
    String tipo = 'aportacion';
    bool guardando = false;
    final movimientosStream = viajeDoc.reference
        .collection('gastos_truck')
        .orderBy('fecha', descending: true)
        .snapshots();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          title: Text('Ingresos / Egresos • ${viajeDoc.id}'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: tipo,
                    items: const [
                      DropdownMenuItem(value: 'aportacion', child: Text('Ingreso / Anticipo al chofer')),
                      DropdownMenuItem(value: 'gasto', child: Text('Egreso / Gasto comprobado')),
                    ],
                    onChanged: (v) => setModalState(() => tipo = v ?? 'aportacion'),
                    decoration: const InputDecoration(
                      labelText: 'Tipo de movimiento',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: personaCtrl,
                          decoration: const InputDecoration(labelText: 'Persona', border: OutlineInputBorder()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: formaPago,
                          items: const [
                            DropdownMenuItem(value: 'Transferencia', child: Text('Transferencia')),
                            DropdownMenuItem(value: 'Efectivo', child: Text('Efectivo')),
                            DropdownMenuItem(value: 'Tarjeta / TAG', child: Text('Tarjeta / TAG')),
                          ],
                          onChanged: (v) => setModalState(() => formaPago = v ?? 'Transferencia'),
                          decoration: const InputDecoration(labelText: 'Forma', border: OutlineInputBorder()),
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
                            labelText: 'Concepto (ej. Diésel 120 L)',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 120,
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
                  const SizedBox(height: 14),
                  SizedBox(
                    height: 210,
                    child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: movimientosStream,
                      builder: (context, snap) {
                        final gDocs = snap.data?.docs ?? [];
                        double sumIngresos = 0;
                        double sumEgresos = 0;
                        for (final g in gDocs) {
                          final gd = g.data();
                          final m = ((gd['monto'] ?? 0) as num).toDouble();
                          if ((gd['tipo'] ?? 'gasto').toString() == 'aportacion') {
                            sumIngresos += m;
                          } else {
                            sumEgresos += m;
                          }
                        }
                        final saldo = sumIngresos - sumEgresos;

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: Colors.black26,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text('Ing: ${widget.currency.format(sumIngresos)}',
                                      style: const TextStyle(fontSize: 11.5, color: Colors.greenAccent, fontWeight: FontWeight.w600)),
                                  Text('Egr: ${widget.currency.format(sumEgresos)}',
                                      style: const TextStyle(fontSize: 11.5, color: Colors.amberAccent, fontWeight: FontWeight.w600)),
                                  Text('Saldo: ${widget.currency.format(saldo)}',
                                      style: const TextStyle(fontSize: 11.5, color: Colors.white, fontWeight: FontWeight.bold)),
                                ],
                              ),
                            ),
                            const SizedBox(height: 6),
                            Expanded(
                              child: gDocs.isEmpty
                                  ? const Center(
                                      child: Text('Sin movimientos registrados.',
                                          style: TextStyle(color: Colors.white54)),
                                    )
                                  : ListView.builder(
                                      itemCount: gDocs.length,
                                      itemBuilder: (_, idx) {
                                        final gd = gDocs[idx].data();
                                        final esIngreso = (gd['tipo'] ?? 'gasto').toString() == 'aportacion';
                                        final monto = ((gd['monto'] ?? 0) as num).toDouble();
                                        final imgUrl = _urlComprobante(gd);
                                        return ListTile(
                                          dense: true,
                                          contentPadding: EdgeInsets.zero,
                                          leading: imgUrl != null
                                              ? GestureDetector(
                                                  onTap: () => _verImagenCompleta(
                                                    context,
                                                    imgUrl,
                                                    '${gd['concepto'] ?? 'Comprobante'}',
                                                  ),
                                                  child: ClipRRect(
                                                    borderRadius: BorderRadius.circular(6),
                                                    child: Image.network(
                                                      imgUrl,
                                                      width: 40,
                                                      height: 40,
                                                      fit: BoxFit.cover,
                                                      errorBuilder: (_, __, ___) => const Icon(Icons.broken_image),
                                                    ),
                                                  ),
                                                )
                                              : Icon(
                                                  esIngreso ? Icons.arrow_downward : Icons.arrow_upward,
                                                  size: 20,
                                                  color: esIngreso ? Colors.greenAccent : const Color(0xFFF97316),
                                                ),
                                          title: Text('${gd['concepto'] ?? '-'} (${gd['formaPago'] ?? '-'})',
                                              style: const TextStyle(fontSize: 13)),
                                          subtitle: Text(
                                            '${esIngreso ? 'Ingreso/Anticipo' : 'Egreso'} • ${gd['personaPago'] ?? '-'}',
                                            style: const TextStyle(fontSize: 11),
                                          ),
                                          trailing: Text(
                                            '${esIngreso ? '+' : '-'}${widget.currency.format(monto)}',
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              color: esIngreso ? Colors.greenAccent : Colors.amberAccent,
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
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
                      final monto = _leerMonto(montoCtrl.text) ?? 0;
                      if (conceptoCtrl.text.trim().isEmpty || monto <= 0) return;
                      setModalState(() => guardando = true);
                      final db = FirebaseFirestore.instance;
                      try {
                        await db.runTransaction((tx) async {
                          final snap = await tx.get(viajeDoc.reference);
                          final data = snap.data() ?? {};
                          final ingresoFlete = ((data['ingresoFlete'] ?? 0) as num).toDouble();
                          final ingresosActuales = ((data['totalIngresos'] ?? 0) as num).toDouble();
                          final gastosActuales = ((data['totalGastos'] ?? 0) as num).toDouble();

                          final nuevosIngresos = tipo == 'aportacion'
                              ? ingresosActuales + monto
                              : ingresosActuales;
                          final nuevosGastos = tipo == 'gasto'
                              ? gastosActuales + monto
                              : gastosActuales;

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
                            'totalIngresos': nuevosIngresos,
                            'totalGastos': nuevosGastos,
                            'utilidadNeta': ingresoFlete - nuevosGastos,
                          });
                        });
                        if (ctx.mounted) {
                          conceptoCtrl.clear();
                          montoCtrl.clear();
                          setModalState(() => guardando = false);
                        }
                      } catch (e) {
                        if (ctx.mounted) setModalState(() => guardando = false);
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

// ============================================================================
// 2B. HISTORIAL (ETAPA + HORAS + RENDIMIENTO + COMPROBANTES)
// ============================================================================
class _HistorialViajesTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final NumberFormat currency;

  const _HistorialViajesTab({
    required this.viajesCol,
    required this.currency,
  });

  @override
  State<_HistorialViajesTab> createState() => _HistorialViajesTabState();
}

class _HistorialViajesTabState extends State<_HistorialViajesTab> {
  _PeriodoFiltro _periodo = _PeriodoFiltro.mesActual();
  late Stream<QuerySnapshot<Map<String, dynamic>>> _stream =
      _crearStream(_periodo);

  Stream<QuerySnapshot<Map<String, dynamic>>> _crearStream(_PeriodoFiltro p) {
    return widget.viajesCol
        .where('fecha', isGreaterThanOrEqualTo: Timestamp.fromDate(p.inicio))
        .where('fecha', isLessThan: Timestamp.fromDate(p.finExclusivo))
        .orderBy('fecha', descending: true)
        .snapshots();
  }

  void _cambiarPeriodo(_PeriodoFiltro nuevo) {
    setState(() {
      _periodo = nuevo;
      _stream = _crearStream(nuevo);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _PeriodoSelectorBar(periodo: _periodo, onChanged: _cambiarPeriodo),
        Expanded(
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _stream,
            builder: (context, snap) {
              if (snap.hasError) {
                return Center(child: Text('Error al cargar historial: ${snap.error}'));
              }
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final docs = snap.data!.docs;
              if (docs.isEmpty) {
                return const Center(
                  child: Text('No hay viajes en este periodo.', style: TextStyle(color: Colors.white60)),
                );
              }
              return ListView.builder(
                padding: const EdgeInsets.only(bottom: 16),
                itemCount: docs.length,
                itemBuilder: (context, i) {
                  final doc = docs[i];
                  final d = doc.data();
                  final folio = (d['folio'] ?? doc.id).toString();
                  final ruta = (d['origenDestino'] ?? '-').toString();
                  final fechaTs = d['fecha'] as Timestamp?;
                  final fechaStr = fechaTs != null
                      ? DateFormat('dd/MM/yyyy').format(fechaTs.toDate())
                      : '-';
                  final cliente = (d['cliente'] ?? '-').toString();
                  final chofer = (d['driverName'] ?? 'Sin asignar').toString();
                  final flete = ((d['ingresoFlete'] ?? 0) as num).toDouble();
                  final casetas = ((d['casetas'] ?? 0) as num).toDouble();
                  final ingresos = ((d['totalIngresos'] ?? 0) as num).toDouble();
                  final gastos = ((d['totalGastos'] ?? 0) as num).toDouble();
                  final utilidad = flete - gastos;
                  final pagado = d['pagado'] == true;

                  return Card(
                    color: const Color(0xFF1E293B),
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    child: ExpansionTile(
                      leading: CircleAvatar(
                        backgroundColor: pagado
                            ? Colors.green.withValues(alpha: 0.2)
                            : const Color(0xFFF97316).withValues(alpha: 0.2),
                        child: Icon(
                          pagado ? Icons.check_circle : Icons.local_shipping,
                          color: pagado ? Colors.greenAccent : const Color(0xFFF97316),
                        ),
                      ),
                      title: Text('$folio • $ruta', style: const TextStyle(fontWeight: FontWeight.bold)),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$fechaStr | $chofer | Cliente: $cliente\n'
                            'Flete: ${widget.currency.format(flete)} | Casetas: ${widget.currency.format(casetas)} | '
                            'Utilidad: ${widget.currency.format(utilidad)}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          const SizedBox(height: 6),
                          _ResumenOperativoChip(data: d),
                        ],
                      ),
                      childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      children: [
                        const Divider(),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('Ingresos ch.: ${widget.currency.format(ingresos)}',
                                style: const TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.w600)),
                            Text('Egresos: ${widget.currency.format(gastos)}',
                                style: const TextStyle(color: Colors.amberAccent, fontSize: 12, fontWeight: FontWeight.w600)),
                            Text('Saldo: ${widget.currency.format(ingresos - gastos)}',
                                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        _FotosViaje(data: d, mostrarVacio: true),
                        _ListaComprobantesViaje(
                          viajeRef: doc.reference,
                          viajeData: d,
                          currency: widget.currency,
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ListaComprobantesViaje extends StatelessWidget {
  final DocumentReference<Map<String, dynamic>> viajeRef;
  final Map<String, dynamic> viajeData;
  final NumberFormat currency;

  const _ListaComprobantesViaje({
    required this.viajeRef,
    required this.viajeData,
    required this.currency,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: viajeRef.collection('gastos_truck').orderBy('fecha', descending: true).snapshots(),
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator());
        }
        final docs = snap.data!.docs;
        final gastosMaps = docs.map((d) => d.data()).toList();
        final rend = _calcularRendimiento(viajeData, gastos: gastosMaps);

        if (docs.isEmpty) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text('Sin movimientos ni comprobantes en este viaje.',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (rend.kmRecorridos > 0 && rend.litros > 0)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.35)),
                ),
                child: Text(
                  'Rendimiento real: ${rend.kmPorLitro!.toStringAsFixed(2)} km/L  •  ${rend.kmRecorridos.toStringAsFixed(1)} km / ${rend.litros.toStringAsFixed(1)} L diésel',
                  style: const TextStyle(color: Colors.greenAccent, fontSize: 11.5, fontWeight: FontWeight.bold),
                ),
              ),
            ...docs.map((d) {
              final gd = d.data();
              final esIngreso = (gd['tipo'] ?? 'gasto').toString() == 'aportacion';
              final monto = ((gd['monto'] ?? 0) as num).toDouble();
              final imgUrl = _urlComprobante(gd);

              return Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black26,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    if (imgUrl != null)
                      GestureDetector(
                        onTap: () => _verImagenCompleta(
                          context,
                          imgUrl,
                          '${gd['concepto'] ?? 'Comprobante'}',
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.network(
                            imgUrl,
                            width: 48,
                            height: 48,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => const SizedBox(
                              width: 48,
                              height: 48,
                              child: Icon(Icons.broken_image),
                            ),
                          ),
                        ),
                      )
                    else
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: esIngreso
                              ? Colors.green.withValues(alpha: 0.15)
                              : Colors.orange.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(
                          esIngreso ? Icons.arrow_downward : Icons.receipt_long,
                          color: esIngreso ? Colors.greenAccent : const Color(0xFFF97316),
                        ),
                      ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${gd['concepto'] ?? '-'}',
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                          Text(
                            '${esIngreso ? 'Ingreso / Anticipo' : 'Egreso comprobado'} • ${gd['formaPago'] ?? '-'} • ${gd['personaPago'] ?? '-'}',
                            style: const TextStyle(fontSize: 11, color: Colors.white60),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      '${esIngreso ? '+' : '-'}${currency.format(monto)}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: esIngreso ? Colors.greenAccent : Colors.amberAccent,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        );
      },
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final Color color;
  const _KpiCard({required this.title, required this.value, this.color = Colors.white});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              Text(title, style: const TextStyle(fontSize: 11, color: Colors.white60)),
              const SizedBox(height: 4),
              Text(value, style: TextStyle(fontWeight: FontWeight.bold, color: color)),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// 3. PDF (POR SEMANA / MES / RANGO)
// ============================================================================
class _PdfLiquidacionTab extends StatefulWidget {
  final CollectionReference<Map<String, dynamic>> viajesCol;
  final NumberFormat currency;
  final Future<void> Function(
    List<QueryDocumentSnapshot<Map<String, dynamic>>>,
    double,
    _PeriodoFiltro periodo,
  ) onGenerateAdminPdf;
  final Future<void> Function(
    List<QueryDocumentSnapshot<Map<String, dynamic>>>,
    double,
    String? driverFilter,
    _PeriodoFiltro periodo,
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
  _PeriodoFiltro _periodo = _PeriodoFiltro.semanaActual();
  late Stream<QuerySnapshot<Map<String, dynamic>>> _viajesStream = _crearStream(_periodo);

  Stream<QuerySnapshot<Map<String, dynamic>>> _crearStream(_PeriodoFiltro p) {
    return widget.viajesCol
        .where('fecha', isGreaterThanOrEqualTo: Timestamp.fromDate(p.inicio))
        .where('fecha', isLessThan: Timestamp.fromDate(p.finExclusivo))
        .orderBy('fecha', descending: true)
        .snapshots();
  }

  void _cambiarPeriodo(_PeriodoFiltro nuevo) {
    setState(() {
      _periodo = nuevo;
      _selectedDriver = null;
      _viajesStream = _crearStream(nuevo);
    });
  }

  void _avisarErrorPdf(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('No se pudo generar el PDF: $e')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _PeriodoSelectorBar(periodo: _periodo, onChanged: _cambiarPeriodo),
        Expanded(
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _viajesStream,
            builder: (context, snap) {
              final docs = snap.data?.docs ?? [];
              final drivers = {
                for (final d in docs) (d.data()['driverName'] ?? 'Sin asignar').toString(),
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
                            Text(
                              'RESUMEN • ${_periodo.etiqueta}',
                              style: const TextStyle(color: Colors.white60, fontSize: 12),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: [
                                Column(
                                  children: [
                                    const Text('Utilidad',
                                        style: TextStyle(fontSize: 12, color: Colors.white60)),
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
                                    const Text('Choferes',
                                        style: TextStyle(fontSize: 12, color: Colors.white60)),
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
                              label: 'Comisión base: ${(_comision * 100).toStringAsFixed(0)}%',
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
                                await widget.onGenerateAdminPdf(docs, _comision, _periodo);
                              } catch (e) {
                                _avisarErrorPdf(e);
                              } finally {
                                if (mounted) setState(() => _exportando = false);
                              }
                            },
                      icon: const Icon(Icons.assessment_outlined),
                      label: const Text('PDF Admin (Ingresos, Egresos, Horas y Rend.)'),
                    ),
                    const SizedBox(height: 18),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('Liquidación para Operador',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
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
                                  (name) => DropdownMenuItem<String?>(value: name, child: Text(name)),
                                ),
                              ],
                              onChanged: (val) => setState(() => _selectedDriver = val),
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
                                          _periodo,
                                        );
                                      } catch (e) {
                                        _avisarErrorPdf(e);
                                      } finally {
                                        if (mounted) setState(() => _exportando = false);
                                      }
                                    },
                              icon: const Icon(Icons.receipt_long),
                              label: const Text('PDF Operador (Comisión y Gastos)'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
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
            return Center(child: Text('Error al cargar unidades: ${snap.error}'));
          }
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final docs = snap.data!.docs;
          if (docs.isEmpty) {
            return const Center(child: Text('Sin unidades. Toca + para agregar.'));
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
    final policyCtrl = TextEditingController(text: vehicle?.insurancePolicy ?? '');
    final obsCtrl = TextEditingController(text: vehicle?.unitObservations ?? '');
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
              TextField(controller: ecoCtrl, decoration: const InputDecoration(labelText: 'Económico (opcional, ej. Unidad 01)')),
              TextField(controller: brandCtrl, decoration: const InputDecoration(labelText: 'Marca (ej. Freightliner)')),
              TextField(controller: modelCtrl, decoration: const InputDecoration(labelText: 'Modelo (ej. M2 / Torton)')),
              TextField(controller: plateCtrl, decoration: const InputDecoration(labelText: 'Placas')),
              TextField(controller: policyCtrl, decoration: const InputDecoration(labelText: 'Póliza de seguro')),
              TextField(controller: obsCtrl, decoration: const InputDecoration(labelText: 'Observaciones / Color')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () async {
              if (guardando) return;
              if (plateCtrl.text.trim().isEmpty) {
                showDialog(
                  context: ctx,
                  builder: (_) => const AlertDialog(content: Text('Captura las placas.')),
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
// 5. USUARIOS CRUD (EDITAR NOMBRE Y ROL + ACTIVAR / DESACTIVAR)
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
                    IconButton(
                      tooltip: 'Editar usuario',
                      icon: const Icon(Icons.edit),
                      onPressed: () => _editarUsuario(context, doc),
                    ),
                    Switch(
                      value: active,
                      activeThumbColor: const Color(0xFFF97316),
                      onChanged: (v) => doc.reference.update({'active': v}),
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

  void _editarUsuario(
    BuildContext context,
    QueryDocumentSnapshot<Map<String, dynamic>> userDoc,
  ) {
    final d = userDoc.data();
    final nameCtrl = TextEditingController(text: (d['name'] ?? '').toString());
    String role = (d['role'] ?? 'chofer').toString();
    bool guardando = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          title: const Text('Editar Usuario'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Nombre', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: role,
                decoration: const InputDecoration(labelText: 'Rol', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'admin', child: Text('Admin')),
                  DropdownMenuItem(value: 'monitoreo', child: Text('Monitoreo')),
                  DropdownMenuItem(value: 'chofer', child: Text('Chofer')),
                ],
                onChanged: (v) => setModalState(() => role = v ?? 'chofer'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFF97316),
                foregroundColor: Colors.white,
              ),
              onPressed: guardando
                  ? null
                  : () async {
                      final name = nameCtrl.text.trim();
                      if (name.isEmpty) return;
                      setModalState(() => guardando = true);
                      try {
                        await userDoc.reference.update({'name': name, 'role': role});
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
