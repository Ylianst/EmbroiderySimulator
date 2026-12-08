import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../emulator/embroidery_module.dart';
import 'app_preferences.dart';
import 'simulator_controller.dart';

const embroideryWindowArgument = 'embroidery';

Map<String, Object?> embroideryWindowSnapshot(
  SimulatorController machine,
  AppPreferences preferences, {
  required bool enabled,
}) => {
  'status': machine.status.name,
  'powered': machine.powered,
  'busy': !enabled,
  'attached': machine.moduleAttached,
  'path': machine.moduleImagePath,
  'version': machine.moduleFirmwareVersion,
  'error': machine.moduleError,
  'machineVersion': machine.machineLinkVersion,
  'moduleVersion': machine.moduleLinkVersion,
  'hoop': machine.hoopCode,
  'frame': machine.moduleFrame?.toMap(),
  'previousImage': preferences.lastModuleImage,
  'theme': preferences.themeMode.name,
};

class EmbroideryWindow extends ChangeNotifier {
  EmbroideryWindow({required this.handleMethod, required this.onError});

  final Future<Object?> Function(MethodCall) handleMethod;
  final void Function(Object, StackTrace) onError;
  WindowController? _window;
  WindowController? _parent;
  StreamSubscription<void>? _windowsChanged;
  bool _opening = false;
  bool _disposed = false;

  bool get detached => _window != null;
  bool get opening => _opening;

  Future<void> open() async {
    if (_opening || detached) return;
    _opening = true;
    notifyListeners();
    try {
      _parent ??= await WindowController.fromCurrentEngine();
      await _parent!.setWindowMethodHandler(handleMethod);
      _windowsChanged ??= onWindowsChanged.listen((_) {
        unawaited(_checkWindow().catchError(onError));
      });
      _window = await WindowController.create(
        WindowConfiguration(
          arguments: jsonEncode({
            'type': embroideryWindowArgument,
            'parent': _parent!.windowId,
          }),
        ),
      );
    } finally {
      _opening = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _checkWindow() async {
    final window = _window;
    if (window == null) return;
    final windows = await WindowController.getAll();
    if (!_disposed &&
        _window == window &&
        !windows.any((item) => item.windowId == window.windowId)) {
      _window = null;
      notifyListeners();
    }
  }

  Future<void> close() async {
    final window = _window;
    if (window == null) return;
    await window.invokeMethod<void>('close');
    _window = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_windowsChanged?.cancel());
    unawaited(_parent?.setWindowMethodHandler(null));
    super.dispose();
  }
}

/// A display-only mirror. All mutations execute in the main window's controller.
class RemoteEmbroideryController extends SimulatorController {
  RemoteEmbroideryController(this.invoke);

  final Future<Object?> Function(String, Object?) invoke;
  Map<Object?, Object?>? _snapshot;
  ModuleFrame? _frame;
  String? _connectionError;
  bool _requestPending = false;
  bool _disposed = false;

  void update(Map<Object?, Object?> snapshot) {
    _snapshot = snapshot;
    final frame = snapshot['frame'] as Map<Object?, Object?>?;
    _frame = frame == null ? null : ModuleFrame.fromMap(frame);
    _connectionError = null;
    notifyListeners();
  }

  void reportError(Object error, StackTrace stack) {
    debugPrintStack(label: 'Embroidery window: $error', stackTrace: stack);
    if (_disposed) return;
    _connectionError = '$error';
    notifyListeners();
  }

  Future<void> command(String method, [Object? arguments]) async {
    if (_requestPending) return;
    _requestPending = true;
    notifyListeners();
    try {
      final result = await invoke(method, arguments);
      if (!_disposed) update(result! as Map<Object?, Object?>);
    } catch (error, stack) {
      reportError(error, stack);
    } finally {
      _requestPending = false;
      if (!_disposed) notifyListeners();
    }
  }

  bool get connected => _snapshot != null;
  String? get previousImage => _snapshot?['previousImage'] as String?;
  ThemeMode get themeMode => _snapshot == null
      ? ThemeMode.light
      : ThemeMode.values.byName(_snapshot!['theme'] as String);

  @override
  MachineStatus get status => _snapshot == null
      ? MachineStatus.empty
      : MachineStatus.values.byName(_snapshot!['status'] as String);
  @override
  bool get running => status == MachineStatus.running;
  @override
  bool get powered => _snapshot?['powered'] == true;
  @override
  bool get busy => !connected || _requestPending || _snapshot?['busy'] == true;
  @override
  bool get moduleAttached => _snapshot?['attached'] == true;
  @override
  String? get moduleImagePath => _snapshot?['path'] as String?;
  @override
  String? get moduleFirmwareVersion => _snapshot?['version'] as String?;
  @override
  String? get moduleError => _connectionError ?? _snapshot?['error'] as String?;
  @override
  String? get machineLinkVersion => _snapshot?['machineVersion'] as String?;
  @override
  String? get moduleLinkVersion => _snapshot?['moduleVersion'] as String?;
  @override
  int get hoopCode => _snapshot?['hoop'] as int? ?? 5;
  @override
  ModuleFrame? get moduleFrame => _frame;
  @override
  Future<void> selectModuleImage(String path) => command('select', path);
  @override
  Future<void> launchModule() => command('launch');
  @override
  Future<void> stopModule() => command('stop');
  @override
  Future<void> restartModule() => command('restart');
  @override
  void clearModuleTrail() => unawaited(command('clear'));
  @override
  void setModuleHoop(int code) => unawaited(command('hoop', code));

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
