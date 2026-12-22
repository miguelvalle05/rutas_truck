// lib/screens/auth_gate.dart
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../models/app_user.dart';
import '../services/auth_service.dart';
import 'code_activation_screen.dart';
import 'login_screen.dart';

// Descomenta estos imports cuando crees cada pantalla:
// import 'admin/admin_home_screen.dart';
// import 'monitoring/monitoring_home_screen.dart';
// import 'driver/driver_home_screen.dart';

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  static const Color _bgDark = Color(0xFF0F172A);
  static const Color _accentOrange = Color(0xFFF97316);

  @override
  Widget build(BuildContext context) {
    final authService = AuthService();

    return StreamBuilder<User?>(
      stream: authService.authStateChanges,
      builder: (context, authSnapshot) {
        if (authSnapshot.connectionState == ConnectionState.waiting) {
          return const _LoadingScreen(message: 'Verificando sesión...');
        }

        final firebaseUser = authSnapshot.data;
        if (firebaseUser == null) {
          return const LoginScreen();
        }

        // Usuario autenticado con Google -> Revisar perfil en users_truck
        return StreamBuilder<AppUser?>(
          stream: authService.streamAppUser(firebaseUser.uid),
          builder: (context, userSnapshot) {
            if (userSnapshot.connectionState == ConnectionState.waiting) {
              return const _LoadingScreen(message: 'Cargando perfil Truck...');
            }

            if (userSnapshot.hasError) {
              return Scaffold(
                backgroundColor: _bgDark,
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          color: Colors.redAccent,
                          size: 48,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Error al cargar tu perfil:\n${userSnapshot.error}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(height: 16),
                        TextButton.icon(
                          onPressed: () => authService.signOut(),
                          icon: const Icon(Icons.logout, color: _accentOrange),
                          label: const Text(
                            'Cerrar sesión',
                            style: TextStyle(color: _accentOrange),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            final appUser = userSnapshot.data;
            if (appUser == null) {
              // No tiene perfil en users_truck todavía -> pedir código
              return const CodeActivationScreen();
            }

            if (!appUser.active) {
              return Scaffold(
                backgroundColor: _bgDark,
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.block_rounded,
                          color: Colors.redAccent,
                          size: 56,
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Tu cuenta de Rutas Truck está desactivada.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Contacta al administrador para reactivar tu acceso.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white60),
                        ),
                        const SizedBox(height: 20),
                        OutlinedButton.icon(
                          onPressed: () => authService.signOut(),
                          icon: const Icon(Icons.logout),
                          label: const Text('Cerrar sesión'),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            // Redirigir según el rol asignado en users_truck
            switch (appUser.role) {
              case UserRole.admin:
                // return AdminHomeScreen(user: appUser);
                return _RolePlaceholderScreen(
                  user: appUser,
                  title: 'Panel Admin • Truck',
                );
              case UserRole.monitoreo:
                // return MonitoringHomeScreen(user: appUser);
                return _RolePlaceholderScreen(
                  user: appUser,
                  title: 'Monitoreo • Truck',
                );
              case UserRole.chofer:
                // return DriverHomeScreen(user: appUser);
                return _RolePlaceholderScreen(
                  user: appUser,
                  title: 'Operador • Truck',
                );
            }
          },
        );
      },
    );
  }
}

class _LoadingScreen extends StatelessWidget {
  final String message;
  const _LoadingScreen({required this.message});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: Color(0xFFF97316)),
            const SizedBox(height: 16),
            Text(
              message,
              style: const TextStyle(color: Colors.white70, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}

/// Pantalla temporal de prueba mientras armamos cada vista completa
class _RolePlaceholderScreen extends StatelessWidget {
  final AppUser user;
  final String title;

  const _RolePlaceholderScreen({required this.user, required this.title});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Cerrar sesión',
            onPressed: () => AuthService().signOut(),
          ),
        ],
      ),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.local_shipping_rounded,
              size: 64,
              color: Color(0xFFF97316),
            ),
            const SizedBox(height: 16),
            Text(
              'Bienvenido ${user.name}',
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Perfil: ${user.role.name.toUpperCase()}',
              style: const TextStyle(
                fontSize: 15,
                color: Color(0xFFF97316),
                letterSpacing: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}