import 'package:cloud_firestore/cloud_firestore.dart';

enum UserRole {
  admin,
  monitoreo,
  chofer,
}

class DriverLicense {
  final String number;
  final String type;
  final DateTime expirationDate;
  final bool verified;
  final DateTime? registeredAt;

  const DriverLicense({
    required this.number,
    required this.type,
    required this.expirationDate,
    this.verified = false,
    this.registeredAt,
  });

  bool get isExpired {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final exp = DateTime(
      expirationDate.year,
      expirationDate.month,
      expirationDate.day,
    );
    return exp.isBefore(today);
  }

  Map<String, dynamic> toMap() => {
        'number': number.trim().toUpperCase(),
        'type': type.trim().toUpperCase(),
        'expirationDate': Timestamp.fromDate(expirationDate),
        'verified': verified,
        if (registeredAt != null)
          'registeredAt': Timestamp.fromDate(registeredAt!),
      };

  factory DriverLicense.fromMap(Map<String, dynamic> map) {
    final expRaw = map['expirationDate'];
    final regRaw = map['registeredAt'];

    return DriverLicense(
      number: (map['number'] ?? '').toString(),
      type: (map['type'] ?? '').toString(),
      expirationDate: expRaw is Timestamp
          ? expRaw.toDate()
          : DateTime.tryParse(expRaw?.toString() ?? '') ?? DateTime.now(),
      verified: map['verified'] == true,
      registeredAt: regRaw is Timestamp ? regRaw.toDate() : null,
    );
  }
}

class AppUser {
  final String uid;
  final String name;
  final String email;
  final String? photoUrl;
  final UserRole role;
  final String registrationCode;
  final String operation;
  final bool active;
  final DateTime? createdAt;
  final DriverLicense? license;

  const AppUser({
    required this.uid,
    required this.name,
    required this.email,
    this.photoUrl,
    required this.role,
    required this.registrationCode,
    this.operation = 'truck',
    this.active = true,
    this.createdAt,
    this.license,
  });

  bool get isAdmin => role == UserRole.admin;
  bool get isMonitoring => role == UserRole.monitoreo;
  bool get isDriver => role == UserRole.chofer;

  static String roleToString(UserRole role) {
    switch (role) {
      case UserRole.admin:
        return 'admin';
      case UserRole.monitoreo:
        return 'monitoreo';
      case UserRole.chofer:
        return 'chofer';
    }
  }

  static UserRole roleFromString(String? value) {
    switch ((value ?? '').toLowerCase().trim()) {
      case 'admin':
        return UserRole.admin;
      case 'monitoreo':
        return UserRole.monitoreo;
      case 'chofer':
      default:
        return UserRole.chofer;
    }
  }

  Map<String, dynamic> toMap() => {
        'name': name,
        'email': email,
        'photoUrl': photoUrl,
        'role': roleToString(role),
        'registrationCode': registrationCode,
        'operation': operation,
        'active': active,
        if (createdAt != null) 'createdAt': Timestamp.fromDate(createdAt!),
        if (license != null) 'license': license!.toMap(),
      };

  factory AppUser.fromMap(String uid, Map<String, dynamic> map) {
    final createdRaw = map['createdAt'];
    final licenseRaw = map['license'];

    return AppUser(
      uid: uid,
      name: (map['name'] ?? 'Usuario').toString(),
      email: (map['email'] ?? '').toString(),
      photoUrl: map['photoUrl']?.toString(),
      role: roleFromString(map['role']?.toString()),
      registrationCode: (map['registrationCode'] ?? '').toString(),
      operation: (map['operation'] ?? 'truck').toString(),
      active: map['active'] != false,
      createdAt: createdRaw is Timestamp ? createdRaw.toDate() : null,
      license: licenseRaw is Map<String, dynamic>
          ? DriverLicense.fromMap(licenseRaw)
          : null,
    );
  }
}