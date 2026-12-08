import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'state/app_preferences.dart';
import 'state/simulator_controller.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    final controller = SimulatorController(stateDirectory: directory.path);
    await controller.configureTcp(
      enabled: preferences.tcpEnabled,
      port: preferences.tcpPort,
    );
    await windowManager.ensureInitialized();
    final display = await screenRetriever.getPrimaryDisplay();
    final available = display.visibleSize ?? display.size;
    final size = Size(
      math.min(1280, math.max(320, available.width - 40)),
      math.min(900, math.max(320, available.height - 60)),
    );
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        title: 'Embroidery Simulator',
        size: size,
        minimumSize: Size(
          math.min(800, size.width),
          math.min(600, size.height),
        ),
        center: true,
      ),
      () async {
        await windowManager.show();
        await windowManager.focus();
      },
    );
    runApp(
      SimulatorApp(
        controller: controller,
        preferences: preferences,
        manageWindow: true,
      ),
    );
    if (arguments.isNotEmpty) {
      await controller.loadImage(File(arguments.first).absolute.path);
    }
  } catch (error, stack) {
    debugPrintStack(label: '$error', stackTrace: stack);
    runApp(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SelectableText(
              'Could not start Embroidery Simulator:\n$error',
            ),
          ),
        ),
      ),
    );
  }
}
