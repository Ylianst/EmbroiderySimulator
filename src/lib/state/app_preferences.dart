import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppPreferences extends ChangeNotifier {
  AppPreferences(this._storage);

  final SharedPreferences _storage;

  ThemeMode get themeMode {
    final value = _storage.getString('theme');
    return ThemeMode.values.firstWhere(
      (mode) => mode.name == value,
      orElse: () => ThemeMode.light,
    );
  }

  List<String> get recentImages => _storage.getStringList('recentImages') ?? [];
  String? get lastModuleImage => _storage.getString('lastModuleImage');

  Future<void> rememberModuleImage(String path) async {
    if (!await _storage.setString('lastModuleImage', path)) {
      throw StateError('Could not save the selected module image.');
    }
    notifyListeners();
  }

  bool get tcpEnabled => _storage.getBool('tcpEnabled') ?? false;
  int get tcpPort => _storage.getInt('tcpPort') ?? 8888;

  Future<void> setTcpSettings({
    required bool enabled,
    required int port,
  }) async {
    RangeError.checkValueInInterval(port, 1, 65535, 'port');
    if (!await _storage.setInt('tcpPort', port) ||
        !await _storage.setBool('tcpEnabled', enabled)) {
      throw StateError('Could not save TCP server preferences.');
    }
    notifyListeners();
  }

  Future<void> setTheme(ThemeMode mode) async {
    if (!await _storage.setString('theme', mode.name)) {
      throw StateError('Could not save appearance preference.');
    }
    notifyListeners();
  }

  Future<void> rememberImage(String path) async {
    final paths = [path, ...recentImages.where((item) => item != path)].take(8);
    if (!await _storage.setStringList('recentImages', paths.toList())) {
      throw StateError('Could not save recent images.');
    }
    notifyListeners();
  }

  Future<void> clearRecent() async {
    if (!await _storage.remove('recentImages')) {
      throw StateError('Could not clear recent images.');
    }
    notifyListeners();
  }
}
