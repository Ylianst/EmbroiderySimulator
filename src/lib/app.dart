import 'package:flutter/material.dart';

import 'l10n/app_localizations.dart';
import 'state/app_preferences.dart';
import 'state/simulator_controller.dart';
import 'ui/simulator_screen.dart';

class SimulatorApp extends StatelessWidget {
  const SimulatorApp({
    super.key,
    required this.controller,
    required this.preferences,
    this.manageWindow = false,
  });

  final SimulatorController controller;
  final AppPreferences preferences;
  final bool manageWindow;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: preferences,
      builder: (context, _) => MaterialApp(
        title: 'Embroidery Simulator',
        debugShowCheckedModeBanner: false,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        themeMode: preferences.themeMode,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          useMaterial3: true,
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.indigo,
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
        ),
        home: SimulatorScreen(
          controller: controller,
          preferences: preferences,
          manageWindow: manageWindow,
        ),
      ),
    );
  }
}
