import 'dart:async';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../l10n/app_localizations.dart';
import '../state/embroidery_window.dart';
import 'embroidery_module_view.dart';

Future<void> runDetachedEmbroideryWindow(
  WindowController window,
  String parentId,
) async {
  await windowManager.ensureInitialized();
  await windowManager.setTitle('Embroidery Simulator - Embroidery');
  await windowManager.setSize(const Size(1000, 760));
  await windowManager.setMinimumSize(const Size(600, 500));
  await windowManager.center();
  await window.setWindowMethodHandler((call) async {
    if (call.method != 'close') {
      throw UnsupportedError('Unknown window method: ${call.method}');
    }
    // Reply before destroying this engine and its method channel.
    Timer.run(() {
      unawaited(
        windowManager.close().catchError((Object error, StackTrace stack) {
          debugPrintStack(label: '$error', stackTrace: stack);
        }),
      );
    });
    return null;
  });
  final parent = WindowController.fromWindowId(parentId);
  final controller = RemoteEmbroideryController(
    (method, arguments) => parent
        .invokeMethod<Object?>(method, arguments)
        .timeout(const Duration(seconds: 10)),
  );
  runApp(DetachedEmbroideryApp(controller: controller));
  await window.show();
}

class DetachedEmbroideryApp extends StatefulWidget {
  const DetachedEmbroideryApp({super.key, required this.controller});

  final RemoteEmbroideryController controller;

  @override
  State<DetachedEmbroideryApp> createState() => _DetachedEmbroideryAppState();
}

class _DetachedEmbroideryAppState extends State<DetachedEmbroideryApp> {
  Timer? _timer;
  RemoteEmbroideryController get machine => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    var delay = const Duration(milliseconds: 50);
    try {
      final result = await machine.invoke('snapshot', null);
      if (!mounted) return;
      machine.update(result! as Map<Object?, Object?>);
    } catch (error, stack) {
      if (!mounted) return;
      machine.reportError(error, stack);
      delay = const Duration(seconds: 1);
    }
    if (mounted) _timer = Timer(delay, _refresh);
  }

  Future<void> _selectImage() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(label: 'Module memory image', extensions: ['bin']),
        ],
      );
      if (file != null && mounted) {
        await machine.selectModuleImage(file.path);
      }
    } catch (error, stack) {
      machine.reportError(error, stack);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    machine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: machine,
    builder: (context, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      themeMode: machine.themeMode,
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
      home: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(
            title: Text(AppLocalizations.of(context).embroidery),
            actions: [
              TextButton.icon(
                onPressed: windowManager.close,
                icon: const Icon(Icons.close_fullscreen),
                label: Text(AppLocalizations.of(context).reattachEmbroidery),
              ),
            ],
          ),
          body: EmbroideryModuleView(
            controller: machine,
            enabled: !machine.busy,
            onSelect: _selectImage,
            previousImage: machine.previousImage,
            onPrevious: () => machine.selectModuleImage(machine.previousImage!),
            onLaunch: machine.launchModule,
            onStop: machine.stopModule,
            onRestart: machine.restartModule,
          ),
        ),
      ),
    ),
  );
}
