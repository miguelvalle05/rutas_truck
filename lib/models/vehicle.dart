import 'package:cloud_firestore/cloud_firestore.dart';

class Vehicle {
  final String id;
  final String brand;            // Marca (ej. Freightliner, Kenworth, Mercedes-Benz)
  final String model;            // Modelo (ej. M2, Torton, Sprinter)
  final String plate;            // Placas (ej. NWM-337-B)
  final String insurancePolicy;  // Póliza de seguro
  final String unitObservations; // Observaciones / referencia o color de la unidad
  final String? eco;             // Económico opcional (ej. Unidad 01)
  final String? assignedDriverId;
  final String? assignedDriverName;
  final bool active;

  Vehicle({
    required this.id,
    required this.brand,
    required this.model,
    required this.plate,
    required this.insurancePolicy,
    required this.unitObservations,
    this.eco,
    this.assignedDriverId,
    this.assignedDriverName,
    this.active = true,
  });

  String get displayName {
    final base = '$brand $model'.trim();
    final ecoPrefix = (eco != null && eco!.trim().isNotEmpty) ? '${eco!.trim()} • ' : '';
    final platePart = plate.trim().isNotEmpty ? ' (${plate.trim()})' : '';
    final result = '$ecoPrefix$base$platePart'.trim();
    return result.isEmpty ? id : result;
  }

  Vehicle copyWith({
    String? id,
    String? brand,
    String? model,
    String? plate,
    String? insurancePolicy,
    String? unitObservations,
    String? eco,
    String? assignedDriverId,
    String? assignedDriverName,
    bool? active,
  }) {
    return Vehicle(
      id: id ?? this.id,
      brand: brand ?? this.brand,
      model: model ?? this.model,
      plate: plate ?? this.plate,
      insurancePolicy: insurancePolicy ?? this.insurancePolicy,
      unitObservations: unitObservations ?? this.unitObservations,
      eco: eco ?? this.eco,
      assignedDriverId: assignedDriverId ?? this.assignedDriverId,
      assignedDriverName: assignedDriverName ?? this.assignedDriverName,
      active: active ?? this.active,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'brand': brand.trim(),
      'model': model.trim(),
      'plate': plate.trim().toUpperCase(),
      'insurancePolicy': insurancePolicy.trim().toUpperCase(),
      'unitObservations': unitObservations.trim(),
      if (eco != null && eco!.trim().isNotEmpty) 'eco': eco!.trim(),
      'assignedDriverId': assignedDriverId,
      'assignedDriverName': assignedDriverName,
      'active': active,
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  factory Vehicle.fromDoc(DocumentSnapshot doc) {
    final d = (doc.data() as Map<String, dynamic>?) ?? {};
    return Vehicle(
      id: doc.id,
      brand: (d['brand'] ?? '').toString(),
      model: (d['model'] ?? d['modelOrUnit'] ?? '').toString(),
      plate: (d['plate'] ?? d['plates'] ?? '').toString(),
      insurancePolicy: (d['insurancePolicy'] ?? '').toString(),
      unitObservations:
          (d['unitObservations'] ?? d['unitDetails'] ?? d['observation'] ?? '')
              .toString(),
      eco: d['eco']?.toString(),
      assignedDriverId: d['assignedDriverId']?.toString(),
      assignedDriverName: d['assignedDriverName']?.toString(),
      active: d['active'] != false,
    );
  }
}