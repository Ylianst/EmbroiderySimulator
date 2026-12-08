import 'dart:async';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:embroidery_simulator/emulator/embroidery_module.dart';
import 'package:embroidery_simulator/emulator/h8300h.dart';
import 'package:embroidery_simulator/emulator/hoop.dart';
import 'package:embroidery_simulator/state/app_preferences.dart';
import 'package:embroidery_simulator/state/embroidery_window.dart';
import 'package:embroidery_simulator/state/simulator_controller.dart';
import 'package:embroidery_simulator/ui/detached_embroidery_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Map<Object?, Object?>> snapshot({bool enabled = true}) async {
    SharedPreferences.setMockInitialValues({
      'lastModuleImage': r'D:\firmware\previous.bin',
      'theme': 'dark',
    });
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    final machine = _ModuleController();
    addTearDown(preferences.dispose);
    addTearDown(machine.dispose);
    final data = embroideryWindowSnapshot(
      machine,
      preferences,
      enabled: enabled,
    );
    const codec = StandardMessageCodec();
    return codec.decodeMessage(codec.encodeMessage(data))!
        as Map<Object?, Object?>;
  }

  testWidgets(
    'returning a detached window closes it without quitting the app',
    (tester) async {
      final data = await snapshot();
      const windows = MethodChannel('mixin.one/desktop_multi_window');
      const channels = MethodChannel('mixin.one/desktop_multi_window/channels');
      const manager = MethodChannel('window_manager');
      const screens = MethodChannel('dev.leanflutter.plugins/screen_retriever');
      const display = {
        'id': 'primary',
        'size': {'width': 1920.0, 'height': 1080.0},
        'visiblePosition': {'dx': 0.0, 'dy': 0.0},
      };
      final nativeCalls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(windows, (call) async {
        if (call.method == 'getWindowDefinition') {
          return {'windowId': 'child', 'windowArgument': ''};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(channels, (call) async {
        if (call.method == 'invokeMethod') return data;
        return null;
      });
      messenger.setMockMethodCallHandler(manager, (call) async {
        nativeCalls.add(call.method);
        if (call.method == 'getBounds') {
          return {'x': 0.0, 'y': 0.0, 'width': 1000.0, 'height': 760.0};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(screens, (call) async {
        switch (call.method) {
          case 'getPrimaryDisplay':
            return display;
          case 'getAllDisplays':
            return {
              'displays': [display],
            };
          case 'getCursorScreenPoint':
            return {'dx': 0.0, 'dy': 0.0};
          default:
            throw UnsupportedError(call.method);
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(windows, null);
        messenger.setMockMethodCallHandler(channels, null);
        messenger.setMockMethodCallHandler(manager, null);
        messenger.setMockMethodCallHandler(screens, null);
      });
      final window = WindowController.fromWindowId('child');
      await runDetachedEmbroideryWindow(window, 'main');
      await tester.pump();
      const codec = StandardMethodCodec();
      final reply = Completer<void>();
      tester.binding.channelBuffers.push(
        channels.name,
        codec.encodeMethodCall(
          const MethodCall('methodCall', {
            'channel': 'mixin.one/window_controller/child',
            'method': 'close',
            'arguments': null,
          }),
        ),
        (data) {
          codec.decodeEnvelope(data!);
          reply.complete();
        },
      );
      await tester.pump();
      await reply.future;
      await tester.pump(const Duration(milliseconds: 1));
      expect(nativeCalls, contains('close'));
      expect(nativeCalls, isNot(contains('destroy')));
      await tester.pumpWidget(const SizedBox());
      await window.setWindowMethodHandler(null);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'window snapshot preserves live hoop data across the platform codec',
    () async {
      final data = await snapshot();
      final remote = RemoteEmbroideryController((_, _) async => data);
      addTearDown(remote.dispose);
      remote.update(data);

      expect(remote.running, isTrue);
      expect(remote.powered, isTrue);
      expect(remote.moduleAttached, isTrue);
      expect(remote.moduleImagePath, r'D:\firmware\module.bin');
      expect(remote.previousImage, r'D:\firmware\previous.bin');
      expect(remote.themeMode, ThemeMode.dark);
      expect(remote.hoopCode, 3);
      expect(remote.moduleVersionMismatch, isFalse);
      expect(remote.cpu, isNull);
      expect(remote.moduleFrame!.x, 200);
      expect(remote.moduleFrame!.y, 600);
      expect(remote.moduleFrame!.trail, [(10, 20), (200, 600)]);
      expect(remote.moduleFrame!.xHome, isFalse);

      final next = Map<Object?, Object?>.of(data)
        ..['status'] = 'paused'
        ..['attached'] = false
        ..['frame'] = null
        ..['busy'] = true;
      remote.update(next);
      expect(remote.status, MachineStatus.paused);
      expect(remote.running, isFalse);
      expect(remote.moduleAttached, isFalse);
      expect(remote.moduleFrame, isNull);
      expect(remote.busy, isTrue);
    },
  );

  test(
    'remote actions forward to the owner and disable duplicate requests',
    () async {
      final data = await snapshot();
      final response = Completer<Object?>();
      final calls = <(String, Object?)>[];
      final remote = RemoteEmbroideryController((method, arguments) {
        calls.add((method, arguments));
        return response.future;
      });
      addTearDown(remote.dispose);
      remote.update(data);

      final launch = remote.launchModule();
      expect(remote.busy, isTrue);
      await remote.stopModule();
      expect(calls, [('launch', null)]);
      response.complete(data);
      await launch;
      expect(remote.busy, isFalse);

      await remote.selectModuleImage(r'D:\new.bin');
      await remote.restartModule();
      remote.setModuleHoop(7);
      await Future<void>.delayed(Duration.zero);
      remote.clearModuleTrail();
      await Future<void>.delayed(Duration.zero);
      await remote.stopModule();
      expect(calls, [
        ('launch', null),
        ('select', r'D:\new.bin'),
        ('restart', null),
        ('hoop', 7),
        ('clear', null),
        ('stop', null),
      ]);
    },
  );

  test(
    'a failed remote command reports its error instead of succeeding silently',
    () async {
      final data = await snapshot();
      final remote = RemoteEmbroideryController((_, _) async {
        throw StateError('The main window is unavailable');
      });
      addTearDown(remote.dispose);
      remote.update(data);
      await remote.restartModule();
      expect(remote.moduleError, contains('The main window is unavailable'));
      expect(remote.busy, isFalse);
    },
  );
}

class _ModuleController extends SimulatorController {
  @override
  MachineStatus get status => MachineStatus.running;
  @override
  bool get running => true;
  @override
  bool get powered => true;
  @override
  bool get moduleAttached => true;
  @override
  String? get moduleImagePath => r'D:\firmware\module.bin';
  @override
  String? get moduleFirmwareVersion => 'SRMV03.01';
  @override
  String? get machineLinkVersion => '03.01';
  @override
  String? get moduleLinkVersion => '03.01';
  @override
  int get hoopCode => 3;
  @override
  ModuleFrame? get moduleFrame {
    final hoop = Hoop(code: 3);
    hoop.x.position = 200;
    hoop.y.position = 600;
    hoop.trail.addAll([(10, 20), (200, 600)]);
    return ModuleFrame(EmbroideryModule(H8Cpu(), hoop), H8Cpu());
  }
}
