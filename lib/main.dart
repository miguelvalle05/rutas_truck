import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'firebase_options.dart';
import 'screens/auth_gate.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  static const Color _bgDark = Color(0xFF0F172A);       // Pizarra / asfalto nocturno
  static const Color _surfaceDark = Color(0xFF1E293B);  // Acero oscuro
  static const Color _accentOrange = Color(0xFFF97316); // Naranja seguridad

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Rutas Truck',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: _bgDark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: _accentOrange,
          brightness: Brightness.dark,
          surface: _surfaceDark,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: _surfaceDark,
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: false,
        ),
        cardTheme: CardThemeData(
          color: _surfaceDark,
          elevation: 2,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      home: const AuthGate(),
    );
  }
}