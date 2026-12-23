import 'package:cloud_firestore/cloud_firestore.dart';

// ============================================================================
// ENUMS Y EXTENSIONES
// ============================================================================
enum TruckTripStatus { pending, inProgress, completed }

extension TruckTripStatusExtension on TruckTripStatus {
  String get code {
    switch (this) {
      case TruckTripStatus.pending:
        return 'pendiente';
      case TruckTripStatus.inProgress:
        return 'en_ruta';
      case TruckTripStatus.completed:
        return 'completado';
    }
  }

  String get label {
    switch (this) {
      case TruckTripStatus.pending:
        return 'Pendiente';
      case TruckTripStatus.inProgress:
        return 'En ruta';
      case TruckTripStatus.completed:
        return 'Completado';
    }
  }

  static TruckTripStatus fromCode(String? value) {
    switch (value?.toLowerCase()) {
      case 'en_ruta':
      case 'in_progress':
        return TruckTripStatus.inProgress;
      case 'completado':
      case 'completed':
        return TruckTripStatus.completed;
      case 'pendiente':
      case 'pending':
      default:
        return TruckTripStatus.pending;
    }
  }
}

enum GastoTruckTipo { gasto, aportacion }

extension GastoTruckTipoExtension on GastoTruckTipo {
  String get code {
    switch (this) {
      case GastoTruckTipo.gasto:
        return 'gasto';
      case GastoTruckTipo.aportacion:
        return 'aportacion';
    }
  }

  String get label {
    switch (this) {
      case GastoTruckTipo.gasto:
        return 'Gasto operativo';
      case GastoTruckTipo.aportacion:
        return 'Aportación / Anticipo';
    }
  }

  static GastoTruckTipo fromCode(String? value) {
    switch (value?.toLowerCase()) {
      case 'aportacion':
        return GastoTruckTipo.aportacion;
      case 'gasto':
      default:
        return GastoTruckTipo.gasto;
    }
  }
}

enum MonitoringIssueStatus { pending, waiting, corrected }

extension MonitoringIssueStatusExtension on MonitoringIssueStatus {
  String get code {
    switch (this) {
      case MonitoringIssueStatus.pending:
        return 'pending';
      case MonitoringIssueStatus.waiting:
        return 'waiting';
      case MonitoringIssueStatus.corrected:
        return 'corrected';
    }
  }

  String get label {
    switch (this) {
      case MonitoringIssueStatus.pending:
        return 'Pendiente';
      case MonitoringIssueStatus.waiting:
        return 'En espera';
      case MonitoringIssueStatus.corrected:
        return 'Corregida';
    }
  }

  static MonitoringIssueStatus fromCode(String? value) {
    switch (value) {
      case 'waiting':
        return MonitoringIssueStatus.waiting;
      case 'corrected':
        return MonitoringIssueStatus.corrected;
      default:
        return MonitoringIssueStatus.pending;
    }
  }
}

// ============================================================================
// SUBMODELO: SEGUIMIENTO DE MONITOREO
// ============================================================================
class MonitoringFollowUp {
  final MonitoringIssueStatus status;
  final String comment;
  final String updatedBy;
  final String updatedById;
  final DateTime? updatedAt;
  final List<Map<String, dynamic>> history;

  const MonitoringFollowUp({
    this.status = MonitoringIssueStatus.pending,
    this.comment = '',
    this.updatedBy = '',
    this.updatedById = '',
    this.updatedAt,
    this.history = const [],
  });

  factory MonitoringFollowUp.fromMap(Map<String, dynamic> data) {
    final timestamp = data['updatedAt'];

    return MonitoringFollowUp(
      status: MonitoringIssueStatusExtension.fromCode(
        data['status'] as String?,
      ),
      comment: data['comment'] as String? ?? '',
      updatedBy: data['updatedBy'] as String? ?? '',
      updatedById: data['updatedById'] as String? ?? '',
      updatedAt: timestamp is Timestamp ? timestamp.toDate() : null,
      history: (data['history'] as List<dynamic>? ?? [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
    );
  }
}

// ============================================================================
// SUBMODELO: SUBCOLECCIÓN viajes_truck/{folio}/gastos_truck
// ============================================================================
class GastoTruck {
  final String id;
  final GastoTruckTipo tipo;
  final String personaPago;
  final String formaPago;
  final String concepto;
  final double monto;
  final String comprobanteUrl;
  final DateTime fecha;
  final String? createdBy;

  const GastoTruck({
    required this.id,
    this.tipo = GastoTruckTipo.gasto,
    required this.personaPago,
    required this.formaPago,
    required this.concepto,
    required this.monto,
    this.comprobanteUrl = '',
    required this.fecha,
    this.createdBy,
  });

  /// Impacto en el total de gastos: gasto suma, aportación/anticipo resta.
  double get deltaGasto => tipo == GastoTruckTipo.aportacion ? -monto : monto;

  Map<String, dynamic> toMap() {
    return {
      'tipo': tipo.code,
      'personaPago': personaPago.trim(),
      'formaPago': formaPago.trim(),
      'concepto': concepto.trim(),
      'monto': monto,
      'comprobanteUrl': comprobanteUrl,
      'fecha': Timestamp.fromDate(fecha),
      if (createdBy != null) 'createdBy': createdBy,
      'createdAt': FieldValue.serverTimestamp(),
    };
  }

  factory GastoTruck.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? {};
    final ts = d['fecha'] as Timestamp?;

    return GastoTruck(
      id: doc.id,
      tipo: GastoTruckTipoExtension.fromCode(d['tipo'] as String?),
      personaPago: (d['personaPago'] ?? '').toString(),
      formaPago: (d['formaPago'] ?? 'Efectivo').toString(),
      concepto: (d['concepto'] ?? '').toString(),
      monto: ((d['monto'] ?? 0) as num).toDouble(),
      comprobanteUrl: (d['comprobanteUrl'] ?? '').toString(),
      fecha: ts?.toDate() ?? DateTime.now(),
      createdBy: d['createdBy']?.toString(),
    );
  }
}

// ============================================================================
// MODELO PRINCIPAL: viajes_truck/{folio} (ej. VJ-001)
// ============================================================================
class ViajeTruck {
  final String id;
  final String folio;
  final int folioSeq;
  final DateTime fecha;
  final String origen;
  final String destino;
  final String origenDestino;
  final String cliente;
  final String driverId;
  final String driverName;
  final String vehicleId;
  final String unidadChofer;
  final double ingresoFlete;
  final double casetas;
  final double totalCobrar;
  final double totalGastos;
  final double utilidadNeta;
  final double comisionChoferPct;
  // false si el documento no guardó comisión (entonces aplica la base).
  final bool tieneComisionPropia;
  final double pagoChofer;
  final bool pagado;
  final TruckTripStatus status;
  final String notasAdmin;
  final String driverNotes;
  final double? odometerStart;
  final double? odometerEnd;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final String fuelEvidenceUrl;
  final String deliveryEvidenceUrl;
  final String? createdBy;
  final DateTime? createdAt;

  // Subcolección viajes_truck/{folio}/gastos_truck (opcional en memoria)
  final List<GastoTruck> gastos;

  // Seguimiento independiente de monitoreo
  final Map<String, MonitoringFollowUp> monitoringFollowUps;

  const ViajeTruck({
    required this.id,
    required this.folio,
    required this.folioSeq,
    required this.fecha,
    required this.origen,
    required this.destino,
    required this.origenDestino,
    required this.cliente,
    required this.driverId,
    required this.driverName,
    required this.vehicleId,
    required this.unidadChofer,
    required this.ingresoFlete,
    required this.casetas,
    required this.totalCobrar,
    required this.totalGastos,
    required this.utilidadNeta,
    required this.comisionChoferPct,
    this.tieneComisionPropia = true,
    required this.pagoChofer,
    required this.pagado,
    this.status = TruckTripStatus.pending,
    required this.notasAdmin,
    this.driverNotes = '',
    this.odometerStart,
    this.odometerEnd,
    this.startedAt,
    this.completedAt,
    this.fuelEvidenceUrl = '',
    this.deliveryEvidenceUrl = '',
    this.createdBy,
    this.createdAt,
    this.gastos = const [],
    this.monitoringFollowUps = const {},
  });

  double get kmTraveled {
    if (odometerStart == null || odometerEnd == null) return 0;
    return odometerEnd! >= odometerStart! ? odometerEnd! - odometerStart! : 0;
  }

  double get utilidadCalculada => ingresoFlete - totalGastos;

  double pagoEfectivo(double comisionBase) {
    if (pagoChofer > 0) return pagoChofer;
    final tasa =
        tieneComisionPropia ? comisionChoferPct / 100 : comisionBase;
    return ingresoFlete * tasa;
  }

  ViajeTruck copyWith({
    List<GastoTruck>? gastos,
    double? totalGastos,
    double? utilidadNeta,
    TruckTripStatus? status,
    bool? pagado,
    double? comisionChoferPct,
    double? pagoChofer,
  }) {
    return ViajeTruck(
      id: id,
      folio: folio,
      folioSeq: folioSeq,
      fecha: fecha,
      origen: origen,
      destino: destino,
      origenDestino: origenDestino,
      cliente: cliente,
      driverId: driverId,
      driverName: driverName,
      vehicleId: vehicleId,
      unidadChofer: unidadChofer,
      ingresoFlete: ingresoFlete,
      casetas: casetas,
      totalCobrar: totalCobrar,
      totalGastos: totalGastos ?? this.totalGastos,
      utilidadNeta: utilidadNeta ?? this.utilidadNeta,
      comisionChoferPct: comisionChoferPct ?? this.comisionChoferPct,
      tieneComisionPropia: comisionChoferPct != null || tieneComisionPropia,
      pagoChofer: pagoChofer ?? this.pagoChofer,
      pagado: pagado ?? this.pagado,
      status: status ?? this.status,
      notasAdmin: notasAdmin,
      driverNotes: driverNotes,
      odometerStart: odometerStart,
      odometerEnd: odometerEnd,
      startedAt: startedAt,
      completedAt: completedAt,
      fuelEvidenceUrl: fuelEvidenceUrl,
      deliveryEvidenceUrl: deliveryEvidenceUrl,
      createdBy: createdBy,
      createdAt: createdAt,
      gastos: gastos ?? this.gastos,
      monitoringFollowUps: monitoringFollowUps,
    );
  }

  Map<String, dynamic> toCreateMap() {
    final monthKey =
        '${fecha.year.toString().padLeft(4, '0')}-${fecha.month.toString().padLeft(2, '0')}';
    final period = fecha.day <= 15 ? '1-15' : '16-31';

    return {
      'folio': folio,
      'folioSeq': folioSeq,
      'fecha': Timestamp.fromDate(
        DateTime(fecha.year, fecha.month, fecha.day),
      ),
      'monthKey': monthKey,
      'period': period,
      'origen': origen.trim(),
      'destino': destino.trim(),
      'origenDestino': origenDestino.trim(),
      'cliente': cliente.trim(),
      'driverId': driverId,
      'driverName': driverName.trim(),
      'vehicleId': vehicleId,
      'unidadChofer': unidadChofer.trim(),
      'ingresoFlete': ingresoFlete,
      'casetas': casetas,
      'totalCobrar': totalCobrar,
      'totalGastos': totalGastos,
      'utilidadNeta': utilidadNeta,
      'comisionChoferPct': comisionChoferPct,
      'pagoChofer': pagoChofer,
      'pagado': pagado,
      'status': status.code,
      'notasAdmin': notasAdmin.trim(),
      'driverNotes': driverNotes.trim(),
      'odometerStart': odometerStart,
      'odometerEnd': odometerEnd,
      'startedAt': startedAt != null ? Timestamp.fromDate(startedAt!) : null,
      'completedAt':
          completedAt != null ? Timestamp.fromDate(completedAt!) : null,
      'fuelEvidenceUrl': fuelEvidenceUrl,
      'deliveryEvidenceUrl': deliveryEvidenceUrl,
      if (createdBy != null) 'createdBy': createdBy,
      'createdAt': createdAt != null
          ? Timestamp.fromDate(createdAt!)
          : FieldValue.serverTimestamp(),
    };
  }

  factory ViajeTruck.fromDoc(
    DocumentSnapshot<Map<String, dynamic>> doc, {
    List<GastoTruck> gastos = const [],
  }) {
    final d = doc.data() ?? {};
    final ts = d['fecha'] as Timestamp?;
    final createdTs = d['createdAt'] as Timestamp?;
    final startedTs = d['startedAt'] as Timestamp?;
    final completedTs = d['completedAt'] as Timestamp?;

    final folio = (d['folio'] ?? doc.id).toString();
    final seqRaw = d['folioSeq'];
    final seq = seqRaw is num
        ? seqRaw.toInt()
        : (int.tryParse(folio.split('-').last) ?? 0);

    final ingreso = ((d['ingresoFlete'] ?? 0) as num).toDouble();
    final casetas = ((d['casetas'] ?? 0) as num).toDouble();
    final gastosTotal = ((d['totalGastos'] ?? 0) as num).toDouble();

    final rawFollowUps =
        d['monitoringFollowUps'] as Map<String, dynamic>? ?? {};
    final followUps = <String, MonitoringFollowUp>{};
    rawFollowUps.forEach((key, value) {
      if (value is Map) {
        followUps[key] = MonitoringFollowUp.fromMap(
          Map<String, dynamic>.from(value),
        );
      }
    });

    return ViajeTruck(
      id: doc.id,
      folio: folio,
      folioSeq: seq,
      fecha: ts?.toDate() ?? DateTime.now(),
      origen: (d['origen'] ?? '').toString(),
      destino: (d['destino'] ?? '').toString(),
      origenDestino: (d['origenDestino'] ?? '-').toString(),
      cliente: (d['cliente'] ?? '-').toString(),
      driverId: (d['driverId'] ?? '').toString(),
      driverName: (d['driverName'] ?? 'Sin asignar').toString(),
      vehicleId: (d['vehicleId'] ?? '').toString(),
      unidadChofer: (d['unidadChofer'] ?? '').toString(),
      ingresoFlete: ingreso,
      casetas: casetas,
      totalCobrar:
          ((d['totalCobrar'] ?? (ingreso + casetas)) as num).toDouble(),
      totalGastos: gastosTotal,
      utilidadNeta:
          ((d['utilidadNeta'] ?? (ingreso - gastosTotal)) as num).toDouble(),
      comisionChoferPct: ((d['comisionChoferPct'] ?? 15) as num).toDouble(),
      tieneComisionPropia: d['comisionChoferPct'] != null,
      pagoChofer: ((d['pagoChofer'] ?? 0) as num).toDouble(),
      pagado: d['pagado'] == true,
      status: TruckTripStatusExtension.fromCode(d['status'] as String?),
      notasAdmin: (d['notasAdmin'] ?? '').toString(),
      driverNotes: (d['driverNotes'] ?? '').toString(),
      odometerStart: (d['odometerStart'] as num?)?.toDouble(),
      odometerEnd: (d['odometerEnd'] as num?)?.toDouble(),
      startedAt: startedTs?.toDate(),
      completedAt: completedTs?.toDate(),
      fuelEvidenceUrl: (d['fuelEvidenceUrl'] ?? '').toString(),
      deliveryEvidenceUrl: (d['deliveryEvidenceUrl'] ?? '').toString(),
      createdBy: d['createdBy']?.toString(),
      createdAt: createdTs?.toDate(),
      gastos: gastos,
      monitoringFollowUps: followUps,
    );
  }
}