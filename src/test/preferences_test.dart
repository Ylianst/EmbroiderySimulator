import 'package:embroidery_simulator/state/app_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TCP settings are opt-in, validated and persisted', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    final preferences = AppPreferences(storage);
    addTearDown(preferences.dispose);
    expect(preferences.tcpEnabled, isFalse);
    expect(preferences.tcpPort, 8888);
    await preferences.setTcpSettings(enabled: true, port: 43210);
    final restored = AppPreferences(storage);
    addTearDown(restored.dispose);
    expect(restored.tcpEnabled, isTrue);
    expect(restored.tcpPort, 43210);
    for (final port in [0, -1, 65536]) {
      await expectLater(
        preferences.setTcpSettings(enabled: false, port: port),
        throwsRangeError,
      );
      expect(restored.tcpEnabled, isTrue);
      expect(restored.tcpPort, 43210);
    }
    await preferences.setTcpSettings(enabled: false, port: 65535);
    expect(restored.tcpEnabled, isFalse);
    expect(restored.tcpPort, 65535);
  });

  test('recent images are deduplicated, bounded and persisted', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    final preferences = AppPreferences(storage);
    for (var i = 0; i < 10; i++) {
      await preferences.rememberImage('image$i.bin');
    }
    await preferences.rememberImage('image4.bin');
    expect(preferences.recentImages, hasLength(8));
    expect(preferences.recentImages.first, 'image4.bin');
    expect(
      preferences.recentImages.where((path) => path == 'image4.bin'),
      hasLength(1),
    );
    await preferences.setTheme(ThemeMode.dark);
    final restored = AppPreferences(storage);
    expect(restored.themeMode, ThemeMode.dark);
    expect(restored.recentImages, preferences.recentImages);
    await preferences.clearRecent();
    expect(preferences.recentImages, isEmpty);
    preferences.dispose();
    restored.dispose();
  });

  test(
    'module image selection is separate from sewing image history',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await SharedPreferences.getInstance();
      final preferences = AppPreferences(storage);
      addTearDown(preferences.dispose);
      await preferences.rememberImage('machine.bin');
      await preferences.rememberModuleImage('module.bin');
      final restored = AppPreferences(storage);
      addTearDown(restored.dispose);
      expect(restored.lastModuleImage, 'module.bin');
      expect(restored.recentImages, ['machine.bin']);
    },
  );
}
