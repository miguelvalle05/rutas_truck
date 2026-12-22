import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:google_sign_in/google_sign_in.dart';

import '../models/app_user.dart';

class AuthService {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final GoogleSignIn _googleSignIn = GoogleSignIn();

  // Colección exclusiva para transporte pesado (torton)
  static const String _usersCollection = 'users_truck';

  Stream<User?> get authStateChanges => _auth.authStateChanges();

  User? get currentUser => _auth.currentUser;

  /// Iniciar sesión con Google.
  /// Web utiliza Popup y móvil utiliza GoogleSignIn.
  Future<UserCredential?> signInWithGoogle() async {
    if (kIsWeb) {
      try {
        final GoogleAuthProvider googleProvider = GoogleAuthProvider();
        googleProvider.addScope('email');
        googleProvider.addScope('profile');
        googleProvider.setCustomParameters({'prompt': 'select_account'});

        return await _auth.signInWithPopup(googleProvider);
      } on FirebaseAuthException catch (e) {
        if (e.code == 'popup-closed-by-user') {
          return null;
        }
        if (e.code == 'popup-blocked') {
          throw Exception(
            'El navegador bloqueó la ventana emergente. '
            'Permite popups para este sitio.',
          );
        }
        rethrow;
      }
    }

    final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();
    if (googleUser == null) return null;

    final GoogleSignInAuthentication googleAuth =
        await googleUser.authentication;

    final OAuthCredential credential = GoogleAuthProvider.credential(
      accessToken: googleAuth.accessToken,
      idToken: googleAuth.idToken,
    );

    return await _auth.signInWithCredential(credential);
  }

  /// Escuchar el perfil del usuario en users_truck.
  Stream<AppUser?> streamAppUser(String uid) {
    return _db.collection(_usersCollection).doc(uid).snapshots().map((doc) {
      if (!doc.exists || doc.data() == null) return null;
      return AppUser.fromMap(doc.id, doc.data()!);
    });
  }

  /// Registrar usuario mediante los NUEVOS códigos de acceso de Truck.
  ///
  /// Los datos de licencia son obligatorios exclusivamente
  /// cuando el rol seleccionado es CHOFER.
  Future<void> registerUserWithCode({
    required UserRole selectedRole,
    required String accessCode,
    required String displayName,
    String? licenseNumber,
    String? licenseType,
    DateTime? licenseExpirationDate,
  }) async {
    final user = _auth.currentUser;

    if (user == null) {
      throw Exception('No hay sesión activa.');
    }

    final cleanCode = accessCode.trim().toUpperCase();
    final cleanName = displayName.trim();

    if (cleanCode.isEmpty) {
      throw Exception('Ingresa un código de acceso válido.');
    }

    if (cleanName.isEmpty && (user.displayName ?? '').trim().isEmpty) {
      throw Exception('Ingresa tu nombre completo.');
    }

    final bool isDriver = selectedRole == UserRole.chofer;

    // Validaciones exclusivas para choferes de torton.
    if (isDriver) {
      if (licenseNumber == null || licenseNumber.trim().isEmpty) {
        throw Exception('El número de licencia es obligatorio.');
      }
      if (licenseType == null || licenseType.trim().isEmpty) {
        throw Exception('Selecciona el tipo de licencia.');
      }
      if (licenseExpirationDate == null) {
        throw Exception('La fecha de vencimiento es obligatoria.');
      }

      final today = DateTime.now();
      final expirationDate = DateTime(
        licenseExpirationDate.year,
        licenseExpirationDate.month,
        licenseExpirationDate.day,
      );
      final currentDate = DateTime(today.year, today.month, today.day);

      if (expirationDate.isBefore(currentDate)) {
        throw Exception('La licencia se encuentra vencida.');
      }
    }

    // Información general del usuario en users_truck.
    final Map<String, dynamic> userData = {
      'name': cleanName.isNotEmpty
          ? cleanName
          : user.displayName ?? 'Usuario',
      'email': user.email ?? '',
      'photoUrl': user.photoURL,
      'role': AppUser.roleToString(selectedRole),
      'registrationCode': cleanCode,
      'operation': 'truck',
      'active': true,
      'createdAt': FieldValue.serverTimestamp(),
    };

    // Información adicional únicamente para choferes.
    if (isDriver) {
      userData['license'] = {
        'number': licenseNumber!.trim().toUpperCase(),
        'type': licenseType!.trim().toUpperCase(),
        'expirationDate': Timestamp.fromDate(licenseExpirationDate!),
        'verified': false,
        'registeredAt': FieldValue.serverTimestamp(),
      };
    }

    try {
      await _db.collection(_usersCollection).doc(user.uid).set(
        userData,
        SetOptions(merge: true),
      );
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw Exception(
          'Código incorrecto para el perfil Truck seleccionado '
          'o permisos insuficientes.',
        );
      }
      rethrow;
    }
  }

  /// Cerrar sesión.
  Future<void> signOut() async {
    if (!kIsWeb) {
      try {
        await _googleSignIn.signOut();
      } catch (_) {
        // Ignorar si no había sesión activa en GoogleSignIn.
      }
    }
    await _auth.signOut();
  }
}