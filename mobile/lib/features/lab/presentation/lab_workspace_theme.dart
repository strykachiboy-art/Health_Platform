import 'package:flutter/material.dart';

const laboratoryWorkspaceUiStaged =
    bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
    bool.fromEnvironment('CSP_LABORATORY_WORKSPACE_UI_STAGED');

ThemeData laboratoryWorkspaceTheme() => ThemeData(
  useMaterial3: true,
  brightness: Brightness.dark,
  scaffoldBackgroundColor: const Color(0xFF0A1111),
  colorScheme: const ColorScheme.dark(
    primary: Color(0xFF39C79F), onPrimary: Color(0xFF0A1111), surface: Color(0xFF121B1B),
    onSurface: Color(0xFFEAF0EE), outline: Color(0xFF2B3938), error: Color(0xFFF49A96),
  ),
  dividerColor: const Color(0xFF2B3938),
  inputDecorationTheme: InputDecorationTheme(
    filled: true, fillColor: const Color(0xFF172120), isDense: true,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: const BorderSide(color: Color(0xFF2B3938)),
    ),
  ),
);

