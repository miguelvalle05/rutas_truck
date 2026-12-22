import 'package:flutter/material.dart';
import '../models/app_user.dart';
import '../services/auth_service.dart';

class CodeActivationScreen extends StatefulWidget {
  const CodeActivationScreen({super.key});

  @override
  State<CodeActivationScreen> createState() =>
      _CodeActivationScreenState();
}

class _CodeActivationScreenState extends State<CodeActivationScreen> {
  final AuthService _authService = AuthService();

  final _codeController = TextEditingController();
  final _nameController = TextEditingController();
  final _licenseNumberController = TextEditingController();

  UserRole _selectedRole = UserRole.chofer;

  String? _selectedLicenseType;
  DateTime? _licenseExpirationDate;

  bool _isSubmitting = false;

  static const Color _bgDark = Color(0xFF0F172A);
  static const Color _cardDark = Color(0xFF1E293B);
  static const Color _accentOrange = Color(0xFFF97316);
  static const Color _textMuted = Color(0xFF94A3B8);

  // Tipos habituales para operación de carga pesada / torton
  final List<String> _licenseTypes = [
    'B',
    'C',
    'E',
    'Federal',
    'Estatal',
  ];

  @override
  void initState() {
    super.initState();
    _nameController.text = _authService.currentUser?.displayName ?? '';
  }

  @override
  void dispose() {
    _codeController.dispose();
    _nameController.dispose();
    _licenseNumberController.dispose();
    super.dispose();
  }

  Future<void> _selectExpirationDate() async {
    final now = DateTime.now();

    final selectedDate = await showDatePicker(
      context: context,
      initialDate: _licenseExpirationDate ??
          DateTime(now.year + 1, now.month, now.day),
      firstDate: now,
      lastDate: DateTime(now.year + 20),
      helpText: 'Selecciona el vencimiento de tu licencia',
    );

    if (selectedDate != null && mounted) {
      setState(() {
        _licenseExpirationDate = selectedDate;
      });
    }
  }

  Future<void> _submitCode() async {
    if (_isSubmitting) return;

    if (_nameController.text.trim().isEmpty) {
      _showMessage('Ingresa tu nombre.');
      return;
    }

    if (_codeController.text.trim().isEmpty) {
      _showMessage('Ingresa tu código de acceso.');
      return;
    }

    if (_selectedRole == UserRole.chofer) {
      if (_licenseNumberController.text.trim().isEmpty) {
        _showMessage('Ingresa tu número de licencia.');
        return;
      }

      if (_selectedLicenseType == null) {
        _showMessage('Selecciona el tipo de licencia.');
        return;
      }

      if (_licenseExpirationDate == null) {
        _showMessage('Selecciona el vencimiento de tu licencia.');
        return;
      }
    }

    setState(() => _isSubmitting = true);

    try {
      await _authService.registerUserWithCode(
        selectedRole: _selectedRole,
        accessCode: _codeController.text.trim().toUpperCase(),
        displayName: _nameController.text.trim(),
        licenseNumber: _selectedRole == UserRole.chofer
            ? _licenseNumberController.text.trim()
            : null,
        licenseType: _selectedRole == UserRole.chofer
            ? _selectedLicenseType
            : null,
        licenseExpirationDate: _selectedRole == UserRole.chofer
            ? _licenseExpirationDate
            : null,
      );

      if (!mounted) return;

      _showMessage(
        _selectedRole == UserRole.chofer
            ? 'Perfil de operador Truck registrado. '
                'Tu licencia está pendiente de verificación.'
            : 'Perfil Truck registrado correctamente.',
      );
    } catch (e) {
      if (!mounted) return;

      _showMessage(
        e.toString().replaceAll('Exception: ', ''),
        isError: true,
      );
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  void _showMessage(
    String message, {
    bool isError = false,
  }) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor:
            isError ? Colors.red.shade800 : Colors.green.shade800,
      ),
    );
  }

  InputDecoration _inputDecoration({
    required String label,
    required IconData icon,
    String? hint,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: _bgDark,
      prefixIcon: Icon(icon, color: _accentOrange),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _accentOrange, width: 1.6),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = _authService.currentUser;
    final bool isDriver = _selectedRole == UserRole.chofer;

    return Scaffold(
      backgroundColor: _bgDark,
      appBar: AppBar(
        title: const Text('Activar Perfil • Truck'),
        actions: [
          IconButton(
            tooltip: 'Cerrar sesión',
            icon: const Icon(Icons.logout),
            onPressed: () => _authService.signOut(),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: _cardDark,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: _accentOrange.withValues(alpha: 0.3),
                  width: 1.2,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.local_shipping_rounded, color: _accentOrange),
                      SizedBox(width: 10),
                      Text(
                        'ALTA DE OPERACIÓN TORTON',
                        style: TextStyle(
                          color: _accentOrange,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.2,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Hola, ${user?.email ?? ''}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Selecciona tu perfil e ingresa el código de acceso '
                    'vigente para transporte pesado.',
                    style: TextStyle(color: _textMuted, fontSize: 13),
                  ),
                  const SizedBox(height: 22),

                  // NOMBRE
                  TextField(
                    controller: _nameController,
                    textCapitalization: TextCapitalization.words,
                    decoration: _inputDecoration(
                      label: 'Nombre completo',
                      icon: Icons.person,
                    ),
                  ),
                  const SizedBox(height: 16),

                  // ROL
                  DropdownButtonFormField<UserRole>(
                    initialValue: _selectedRole,
                    dropdownColor: _cardDark,
                    decoration: _inputDecoration(
                      label: 'Perfil / Rol',
                      icon: Icons.badge,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: UserRole.chofer,
                        child: Text('Chofer (Torton)'),
                      ),
                      DropdownMenuItem(
                        value: UserRole.monitoreo,
                        child: Text('Monitoreo'),
                      ),
                      DropdownMenuItem(
                        value: UserRole.admin,
                        child: Text('Administrador'),
                      ),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        setState(() => _selectedRole = val);
                      }
                    },
                  ),

                  // LICENCIA EXCLUSIVA PARA CHOFERES
                  if (isDriver) ...[
                    const SizedBox(height: 22),
                    const Divider(color: Colors.white24),
                    const SizedBox(height: 12),
                    const Text(
                      'Datos de licencia de conducir',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Obligatorios para operar unidades de carga pesada.',
                      style: TextStyle(color: _textMuted, fontSize: 13),
                    ),
                    const SizedBox(height: 16),

                    // NÚMERO DE LICENCIA
                    TextField(
                      controller: _licenseNumberController,
                      textCapitalization: TextCapitalization.characters,
                      decoration: _inputDecoration(
                        label: 'Número de licencia',
                        icon: Icons.credit_card,
                      ),
                    ),
                    const SizedBox(height: 16),

                    // TIPO DE LICENCIA
                    DropdownButtonFormField<String>(
                      initialValue: _selectedLicenseType,
                      dropdownColor: _cardDark,
                      decoration: _inputDecoration(
                        label: 'Tipo de licencia',
                        icon: Icons.local_shipping,
                      ),
                      items: _licenseTypes.map((type) {
                        return DropdownMenuItem(
                          value: type,
                          child: Text('Tipo $type'),
                        );
                      }).toList(),
                      onChanged: (value) {
                        setState(() => _selectedLicenseType = value);
                      },
                    ),
                    const SizedBox(height: 16),

                    // FECHA DE VENCIMIENTO
                    OutlinedButton.icon(
                      onPressed: _selectExpirationDate,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(
                          color: _accentOrange.withValues(alpha: 0.6),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      icon: const Icon(
                        Icons.calendar_month,
                        color: _accentOrange,
                      ),
                      label: Text(
                        _licenseExpirationDate == null
                            ? 'Fecha de vencimiento'
                            : 'Vence: '
                                '${_licenseExpirationDate!.day}/'
                                '${_licenseExpirationDate!.month}/'
                                '${_licenseExpirationDate!.year}',
                      ),
                    ),
                  ],

                  const SizedBox(height: 22),

                  // CÓDIGO DE ACCESO
                  TextField(
                    controller: _codeController,
                    obscureText: true,
                    textCapitalization: TextCapitalization.characters,
                    decoration: _inputDecoration(
                      label: 'Código de Acceso Truck',
                      icon: Icons.vpn_key,
                      hint: 'Ej. CHF-TRK-103',
                    ),
                  ),
                  const SizedBox(height: 24),

                  // BOTÓN DE REGISTRO
                  _isSubmitting
                      ? const Center(
                          child: CircularProgressIndicator(
                            color: _accentOrange,
                          ),
                        )
                      : ElevatedButton(
                          onPressed: _submitCode,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _accentOrange,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(vertical: 14),
                            child: Text(
                              'Validar Código y Entrar',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}