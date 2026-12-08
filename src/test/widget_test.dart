import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:embroidery_simulator/app.dart';
import 'package:embroidery_simulator/emulator/embroidery_module.dart';
import 'package:embroidery_simulator/emulator/h8300h.dart';
import 'package:embroidery_simulator/emulator/hoop.dart';
import 'package:embroidery_simulator/l10n/app_localizations.dart';
import 'package:embroidery_simulator/state/app_preferences.dart';
import 'package:embroidery_simulator/state/simulator_controller.dart';
import 'package:embroidery_simulator/ui/machine_controls.dart';
import 'package:embroidery_simulator/ui/lcd_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'embroidery content detaches and returns without stopping the module',
    (tester) async {
      const windows = MethodChannel('mixin.one/desktop_multi_window');
      const channels = MethodChannel('mixin.one/desktop_multi_window/channels');
      final windowCalls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(windows, (
        call,
      ) async {
        switch (call.method) {
          case 'getWindowDefinition':
            return {'windowId': 'main', 'windowArgument': ''};
          case 'createWindow':
            windowCalls.add('create');
            return 'embroidery';
          case 'getAllWindows':
            return [
              {'windowId': 'main', 'windowArgument': ''},
              {'windowId': 'embroidery', 'windowArgument': ''},
            ];
          default:
            throw UnsupportedError(call.method);
        }
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channels, (
        call,
      ) async {
        if (call.method == 'invokeMethod') {
          final arguments = call.arguments as Map;
          windowCalls.add(arguments['method'] as String);
        }
        return null;
      });
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          windows,
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channels,
          null,
        );
      });
      SharedPreferences.setMockInitialValues({});
      final preferences = AppPreferences(await SharedPreferences.getInstance());
      final controller = _UiController()..setStatus(MachineStatus.running);
      await controller.launchModule();
      await tester.pumpWidget(
        SimulatorApp(controller: controller, preferences: preferences),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(Tab, 'Embroidery'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hoop-movement')), findsOneWidget);
      await tester.tap(find.text('Detach tab'));
      await tester.pumpAndSettle();
      expect(windowCalls, ['create']);
      expect(controller.moduleAttached, isTrue);
      expect(controller.running, isTrue);
      expect(find.byKey(const ValueKey('touchscreen')), findsOneWidget);
      await tester.tap(find.widgetWithText(Tab, 'Embroidery'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hoop-movement')), findsNothing);
      await tester.tap(find.text('Return to tab'));
      await tester.pumpAndSettle();
      expect(windowCalls, ['create', 'close']);
      expect(find.byKey(const ValueKey('hoop-movement')), findsOneWidget);
      expect(controller.moduleAttached, isTrue);
      expect(controller.running, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      controller.dispose();
      preferences.dispose();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('module tab gates launch and controls the independent module', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'lastModuleImage': r'D:\firmware\module.bin',
    });
    final controller = _UiController();
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      SimulatorApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Tab, 'Embroidery'));
    await tester.pumpAndSettle();
    final movement = find.byKey(const ValueKey('hoop-movement'));
    expect(movement, findsOneWidget);
    final l10n = AppLocalizations.of(tester.element(movement));
    expect(find.text(l10n.module), findsNothing);
    expect(find.text(l10n.moduleDescription), findsNothing);
    expect(find.text(l10n.hoopSensorHint), findsNothing);
    expect(find.text(l10n.hoopMovementHint), findsNothing);
    await tester.tap(find.byTooltip(l10n.hoopInformation));
    await tester.pumpAndSettle();
    expect(find.textContaining(l10n.hoopSensorHint), findsOneWidget);
    expect(find.textContaining(l10n.hoopMovementHint), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Close'));
    await tester.pumpAndSettle();
    expect(find.textContaining(l10n.hoopSensorHint), findsNothing);
    expect(
      tester.getTopLeft(movement),
      tester.getTopLeft(find.byType(TabBarView)) + const Offset(12, 12),
    );
    expect(
      tester.getRect(find.text('No embroidery module attached')).left,
      greaterThan(tester.getRect(movement).right),
    );
    final controls = find
        .ancestor(
          of: find.text('No embroidery module attached'),
          matching: find.byType(Column),
        )
        .first;
    expect(tester.getSize(movement).width, 480);
    expect(
      tester.getRect(controls).right,
      tester.getRect(find.byType(TabBarView)).right - 12,
    );
    final surround = tester.widget<DecoratedBox>(
      find.ancestor(of: movement, matching: find.byType(DecoratedBox)).first,
    );
    expect((surround.decoration as BoxDecoration).boxShadow, const [
      BoxShadow(color: Color(0x33000000), blurRadius: 8, offset: Offset(0, 2)),
    ]);
    final launch = find.widgetWithText(FilledButton, 'Launch module');
    expect(tester.widget<FilledButton>(launch).onPressed, isNull);
    expect(
      find.text('Power on the sewing machine before launching the module.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Select previous module image'));
    await tester.pumpAndSettle();
    expect(controller.moduleImagePath, r'D:\firmware\module.bin');
    expect(preferences.recentImages, isEmpty);
    expect(tester.widget<FilledButton>(launch).onPressed, isNull);
    controller.setStatus(MachineStatus.running);
    await tester.pumpAndSettle();
    await tester.tap(launch);
    await tester.pumpAndSettle();
    expect(controller.moduleAttached, isTrue);
    expect(find.text('Module running'), findsNothing);
    expect(find.textContaining('module.bin'), findsNothing);
    expect(find.text('Clear movement'), findsNothing);
    final clear = find.widgetWithText(OutlinedButton, 'Clear');
    final restart = find.widgetWithText(OutlinedButton, 'Restart module');
    final stop = find.widgetWithText(OutlinedButton, 'Stop module');
    void expectCompactModuleActions() {
      expect(tester.getCenter(stop).dy, tester.getCenter(restart).dy);
      expect(tester.getRect(restart).left, tester.getRect(stop).right + 12);
      expect(
        tester.getSize(restart).width,
        lessThanOrEqualTo(
          tester.getSize(find.text('Restart module')).width + 48,
        ),
      );
      expect(
        tester.getSize(clear).width,
        lessThanOrEqualTo(tester.getSize(find.text('Clear')).width + 48),
      );
    }

    expectCompactModuleActions();
    expect(movement, findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Select module image'),
          )
          .onPressed,
      isNull,
    );
    controller.setStatus(MachineStatus.paused);
    await tester.pumpAndSettle();
    expect(find.text('Module paused with sewing machine'), findsOneWidget);
    await tester.tap(find.text('Restart module'));
    await tester.pumpAndSettle();
    expect(controller.moduleRestarts, 1);
    expect(controller.status, MachineStatus.paused);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(find.text('Clear movement?'), findsOneWidget);
    expect(controller.moduleClears, 0);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(controller.moduleClears, 0);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(controller.moduleClears, 1);
    tester.view.physicalSize = const Size(800, 800);
    await tester.pumpAndSettle();
    expectCompactModuleActions();
    expect(
      tester.getRect(find.text('Module paused with sewing machine')).left,
      greaterThan(tester.getRect(movement).right),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Stop module'));
    await tester.pumpAndSettle();
    expect(controller.moduleAttached, isFalse);
    expect(controller.status, MachineStatus.paused);
    expect(movement, findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(700, 800);
    await tester.pumpAndSettle();
    expectCompactModuleActions();
    expect(
      tester.getRect(find.text('No embroidery module attached')).top,
      greaterThan(tester.getRect(movement).bottom),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    preferences.dispose();
  });

  testWidgets('right-click exports the LCD and hoop as PNG images', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final directory = Directory.systemTemp.createTempSync('simulator-png-');
    addTearDown(() => directory.deleteSync(recursive: true));
    String? savePath;
    const channel = MethodChannel('plugins.flutter.io/file_selector');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'getSavePath');
      final arguments = call.arguments as Map;
      expect(arguments['suggestedName'], endsWith('.png'));
      expect((arguments['acceptedTypeGroups'] as List).single['extensions'], [
        'png',
      ]);
      return savePath;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    SharedPreferences.setMockInitialValues({});
    final controller = _ImageController()..setStatus(MachineStatus.running);
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      SimulatorApp(controller: controller, preferences: preferences),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    Future<void> save(Finder graphic) async {
      await tester.tap(
        graphic,
        buttons: kSecondaryMouseButton,
        kind: ui.PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text('Save image...'), findsOneWidget);
      await tester.tap(find.text('Save image...'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
    }

    Future<({int width, int height, Uint8List pixels})> readPng(
      File file,
    ) async {
      expect(file.existsSync(), isTrue, reason: 'PNG was not saved');
      final result = await tester.runAsync(() async {
        final bytes = await file.readAsBytes();
        expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        try {
          final pixels = await frame.image.toByteData();
          return (
            width: frame.image.width,
            height: frame.image.height,
            pixels: pixels!.buffer.asUint8List(),
          );
        } finally {
          frame.image.dispose();
          codec.dispose();
        }
      });
      return result!;
    }

    final screen = find.byKey(const ValueKey('touchscreen'));
    final displayFile = File(
      '${directory.path}${Platform.pathSeparator}display.png',
    );
    savePath = displayFile.path;
    await save(screen);
    final display = await readPng(displayFile);
    expect((display.width, display.height), (320, 240));
    expect(display.pixels.take(16), [
      255,
      255,
      255,
      255,
      170,
      170,
      170,
      255,
      85,
      85,
      85,
      255,
      0,
      0,
      0,
      255,
    ]);
    expect(controller.touches, 0);

    controller.setStatus(MachineStatus.paused);
    await tester.pumpAndSettle();
    final pausedFile = File(
      '${directory.path}${Platform.pathSeparator}paused.png',
    );
    savePath = pausedFile.path;
    await save(screen);
    final paused = await readPng(pausedFile);
    expect(paused.pixels, display.pixels);

    await tester.tap(find.widgetWithText(Tab, 'Embroidery'));
    await tester.pumpAndSettle();
    final movement = find.byKey(const ValueKey('hoop-movement'));
    final hoopFile = File('${directory.path}${Platform.pathSeparator}hoop.png');
    savePath = hoopFile.path;
    await save(movement);
    final hoop = await readPng(hoopFile);
    expect((hoop.width, hoop.height), (480, 560));
    expect(Uint32List.view(hoop.pixels.buffer).toSet().length, greaterThan(1));

    savePath = null;
    await save(movement);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not save image:'), findsNothing);
    savePath =
        '${directory.path}${Platform.pathSeparator}missing${Platform.pathSeparator}hoop.png';
    await save(movement);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not save image:'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    preferences.dispose();
  });

  testWidgets('TCP settings validate and save without listening while off', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    final controller = SimulatorController();
    final preferences = AppPreferences(storage);
    await tester.pumpWidget(
      SimulatorApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SubmenuButton, 'File'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'Settings'));
    await tester.pumpAndSettle();
    expect(find.text('TCP server disabled.'), findsOneWidget);
    final toggle = find.widgetWithText(SwitchListTile, 'Enable TCP server');
    final port = find.widgetWithText(TextFormField, 'TCP port');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(controller.tcpEnabled, isFalse);
    for (final invalid in ['', '0', '65536', 'abc']) {
      await tester.enterText(port, invalid);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a port from 1 to 65535.'), findsOneWidget);
      expect(preferences.tcpEnabled, isFalse);
    }
    await tester.enterText(port, '43210');
    await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
    await tester.pumpAndSettle();
    expect(controller.tcpEnabled, isTrue);
    expect(controller.tcpPort, 43210);
    expect(controller.tcpListening, isFalse);
    expect(
      find.text('Not listening. Starts when the machine powers on.'),
      findsOneWidget,
    );
    final restored = AppPreferences(storage);
    expect(restored.tcpEnabled, isTrue);
    expect(restored.tcpPort, 43210);
    restored.dispose();
    await tester.tap(find.widgetWithText(TextButton, 'Close'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    preferences.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows minimal General tab and honest unavailable storage tabs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final controller = SimulatorController();
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      SimulatorApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();

    expect(find.text('Embroidery Simulator'), findsOneWidget);
    final header = tester.widget<AppBar>(find.byType(AppBar));
    expect(header.backgroundColor, const Color(0xFF303030));
    expect(header.foregroundColor, Colors.white);
    expect(
      tester.getRect(find.widgetWithText(OutlinedButton, 'Open image')).left,
      greaterThan(tester.getRect(find.text('Embroidery Simulator')).right),
    );
    expect(find.text('Your virtual Artista 180'), findsNothing);
    expect(find.text('No image loaded'), findsNothing);
    expect(find.widgetWithText(Tab, 'Display'), findsNothing);
    expect(find.text('Memory image'), findsNothing);
    expect(
      find.text(
        'Tap or drag on the screen. The machine must be running to respond.',
      ),
      findsNothing,
    );
    expect(
      find.image(const AssetImage('assets/images/sewing_machine.png')),
      findsOneWidget,
    );
    expect(find.text('Open image and power on'), findsOneWidget);
    final screen = find.byKey(const ValueKey('touchscreen'));
    expect(tester.getSize(screen), const Size(640, 480));
    expect(
      tester.getTopLeft(screen),
      tester.getTopLeft(find.byType(TabBarView)) + const Offset(12, 12),
    );
    final power = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Power on'),
    );
    expect(power.onPressed, isNull);

    await tester.tap(find.text('Embroidery'));
    await tester.pumpAndSettle();
    expect(find.text('No embroidery module attached'), findsOneWidget);
    await tester.tap(find.text('PC Card'));
    await tester.pumpAndSettle();
    expect(find.text('No PC card attached'), findsOneWidget);

    await tester.tap(find.text('View'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'Diagnostics'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Tab, 'Diagnostics'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Optional information only'), findsOneWidget);

    await tester.tap(find.text('View'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'Diagnostics'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Tab, 'Diagnostics'), findsNothing);
    expect(find.text('No PC card attached'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    preferences.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('menus match Communicator sizing and use Open Image label', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final controller = SimulatorController();
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      SimulatorApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();
    final file = find.widgetWithText(SubmenuButton, 'File');
    // Desktop visual density reduces the shared 28/32 px minima by 8 px.
    expect(tester.getSize(file).height, 20);
    expect(tester.getSize(find.byType(MenuBar)).height, 20);
    await tester.tap(file);
    await tester.pumpAndSettle();
    expect(find.text('Open Memory Image...'), findsNothing);
    expect(
      tester
          .getSize(find.widgetWithText(MenuItemButton, 'Open Image...'))
          .height,
      24,
    );
    final recent = find.byWidgetPredicate(
      (widget) =>
          widget is SubmenuButton &&
          widget.child is Text &&
          (widget.child as Text).data == 'Recent images',
    );
    expect(tester.getSize(recent).height, 24);
    await tester.tap(recent);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSize(find.widgetWithText(MenuItemButton, 'No recent images'))
          .height,
      24,
    );
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    preferences.dispose();
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('recent images show filenames and still load the full path', (
    tester,
  ) async {
    const windowsPath = r'D:\firmware\machine.bin';
    const unixPath = '/firmware/other.bin';
    SharedPreferences.setMockInitialValues({
      'recentImages': [windowsPath, unixPath],
    });
    final controller = _UiController();
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      SimulatorApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SubmenuButton, 'File'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is SubmenuButton &&
            widget.child is Text &&
            (widget.child as Text).data == 'Recent images',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('machine.bin'), findsOneWidget);
    expect(find.text('other.bin'), findsOneWidget);
    expect(find.text(windowsPath), findsNothing);
    expect(find.text(unixPath), findsNothing);
    await tester.tap(find.widgetWithText(MenuItemButton, 'machine.bin'));
    await tester.pumpAndSettle();
    expect(controller.loadedImagePath, windowsPath);
    expect(preferences.recentImages.first, windowsPath);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    preferences.dispose();
  });

  testWidgets('controls reflow without clutter or losing pedal selection', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final controller = _UiController();
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      SimulatorApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();
    final screen = find.byKey(const ValueKey('touchscreen'));
    final controls = find.byType(MachineControls);
    final panel = find.byType(FrontPanel);
    final knobs = find.byType(StitchControls);
    void expectRightAlignedKnobs({bool stacked = true}) {
      final width = tester.getRect(
        find.widgetWithIcon(IconButton, Icons.add_circle_outline).last,
      );
      expect(width.right, tester.getRect(controls).right);
      if (stacked) {
        final length = tester.getRect(
          find.widgetWithIcon(IconButton, Icons.add_circle_outline).first,
        );
        expect(length.right, width.right);
      }
    }

    expectRightAlignedKnobs();
    expect(find.text('Machine controls'), findsNothing);
    expect(find.text('Presser foot raised'), findsNothing);
    expect(find.text('Presser foot lowered'), findsNothing);
    expect(find.text('Hold the pedal to sew. Release to stop.'), findsNothing);
    final foot = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Presser foot'),
    );
    expect(foot.subtitle, isNull);
    expect(find.descendant(of: controls, matching: knobs), findsOneWidget);
    expect(
      tester.getTopLeft(panel).dx,
      greaterThan(tester.getBottomRight(controls).dx),
    );
    expect(tester.getTopLeft(panel).dy, tester.getTopLeft(screen).dy);
    await tester.tap(find.byType(DropdownButtonFormField<PedalZone>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fast').last);
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(1100, 1000);
    await tester.pumpAndSettle();
    expectRightAlignedKnobs();
    expect(
      tester.getTopLeft(panel).dy,
      greaterThan(tester.getBottomRight(screen).dy),
    );
    expect(
      tester.getTopLeft(controls).dx,
      greaterThan(tester.getBottomRight(screen).dx),
    );
    expect(tester.getTopLeft(panel).dx, tester.getTopLeft(screen).dx);
    expect(find.descendant(of: controls, matching: knobs), findsOneWidget);

    tester.view.physicalSize = const Size(700, 1000);
    await tester.pumpAndSettle();
    expectRightAlignedKnobs(stacked: false);
    expect(
      tester.getTopLeft(controls).dy,
      greaterThan(tester.getBottomRight(panel).dy),
    );
    expect(
      find.descendant(of: controls, matching: find.text('Fast')),
      findsOneWidget,
    );
    expect(tester.getSize(screen).width, lessThanOrEqualTo(640));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    preferences.dispose();
  });

  testWidgets(
    'About matches standard dialog with installed version and licenses',
    (tester) async {
      PackageInfo.setMockInitialValues(
        appName: 'Embroidery Simulator',
        packageName: 'org.embroiderysimulator.embroidery_simulator',
        version: '4.2.0',
        buildNumber: '17',
        buildSignature: '',
      );
      SharedPreferences.setMockInitialValues({});
      final controller = SimulatorController();
      final preferences = AppPreferences(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        SimulatorApp(controller: controller, preferences: preferences),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SubmenuButton, 'Help'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(MenuItemButton, 'How to use'), findsNothing);
      expect(
        find.widgetWithText(
          MenuItemButton,
          MaterialLocalizations.of(
            tester.element(find.byType(MenuBar)),
          ).viewLicensesButtonLabel,
        ),
        findsNothing,
      );
      final checkUpdates = find.widgetWithText(
        MenuItemButton,
        'Check for Updates...',
      );
      expect(
        tester.getTopLeft(checkUpdates).dy,
        lessThan(
          tester.getTopLeft(find.widgetWithText(MenuItemButton, 'About...')).dy,
        ),
      );
      await tester.tap(checkUpdates);
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Update checking is not configured for Embroidery Simulator yet.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SubmenuButton, 'Help'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, 'About...'));
      await tester.pumpAndSettle();
      final about = tester.widget<AboutDialog>(find.byType(AboutDialog));
      expect(about.applicationName, 'Embroidery Simulator');
      expect(find.text('Version 4.2.0 (build 17)'), findsOneWidget);
      expect((about.applicationIcon! as Image).width, 64);
      expect(
        find.text('https://github.com/dj-on-github/sim_h83003'),
        findsOneWidget,
      );
      final licensesLabel = MaterialLocalizations.of(
        tester.element(find.byType(AboutDialog)),
      ).viewLicensesButtonLabel;
      await tester.tap(find.text(licensesLabel));
      await tester.pumpAndSettle();
      expect(find.byType(LicensePage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      preferences.dispose();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'LCD shows the idle image and bottom-right actions only when not running',
    (tester) async {
      tester.view.physicalSize = const Size(1800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = _UiController();
      var opened = 0;
      Future<void> showDisplay(double width, {bool busy = false}) =>
          tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    child: LcdView(
                      controller: controller,
                      busy: busy,
                      onOpenImage: () => opened++,
                      onPowerOn: controller.powerOn,
                      onResume: controller.resume,
                    ),
                  ),
                ),
              ),
            ),
          );
      await showDisplay(1600);
      final screen = find.byKey(const ValueKey('touchscreen'));
      final idleImage = find.image(
        const AssetImage('assets/images/sewing_machine.png'),
      );
      void expectIdleOverlay(String label, Type buttonType) {
        expect(idleImage, findsOneWidget);
        expect(tester.widget<Image>(idleImage).fit, BoxFit.contain);
        expect(tester.getRect(idleImage), tester.getRect(screen));
        for (final text
            in find
                .descendant(of: screen, matching: find.byType(Text))
                .evaluate()) {
          expect(
            find.ancestor(
              of: find.byWidget(text.widget),
              matching: find.byWidgetPredicate(
                (widget) => widget is ButtonStyleButton,
              ),
            ),
            findsOneWidget,
          );
        }
        final actions = find
            .ancestor(
              of: find.widgetWithText(buttonType, label),
              matching: find.byType(Column),
            )
            .first;
        expect(
          tester.getBottomRight(actions),
          tester.getBottomRight(screen) - const Offset(28, 28),
        );
      }

      expect(tester.getSize(screen), const Size(640, 480));
      expectIdleOverlay('Open image and power on', TextButton);
      await tester.tap(find.text('Open image and power on'));
      expect(opened, 1);
      controller.setStatus(MachineStatus.ready);
      await tester.pump();
      expect(find.text('Power on to start the machine'), findsNothing);
      expectIdleOverlay('Power on', FilledButton);
      await tester.tap(find.widgetWithText(FilledButton, 'Power on'));
      await tester.pump();
      expect(controller.powerOnCalls, 1);
      expect(idleImage, findsNothing);
      expect(
        find.descendant(of: screen, matching: find.byType(Text)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: screen,
          matching: find.byWidgetPredicate(
            (widget) => widget is ButtonStyleButton,
          ),
        ),
        findsNothing,
      );
      controller.setStatus(MachineStatus.paused);
      await tester.pump();
      expect(find.text('Paused'), findsNothing);
      expectIdleOverlay('Resume', FilledButton);
      await tester.tap(find.widgetWithText(FilledButton, 'Resume'));
      await tester.pump();
      expect(controller.resumeCalls, 1);
      expect(idleImage, findsNothing);
      expect(
        find.descendant(of: screen, matching: find.byType(Text)),
        findsNothing,
      );
      await showDisplay(320);
      expect(tester.getSize(screen), const Size(320, 240));

      controller.setStatus(MachineStatus.empty);
      await showDisplay(320, busy: true);
      expectIdleOverlay('Open image and power on', TextButton);
      final open = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Open image and power on'),
      );
      expect(open.onPressed, isNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('loaded path stays out of General and screen resume is wired', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = AppPreferences(await SharedPreferences.getInstance());
    final controller = _UiController()..setStatus(MachineStatus.paused);
    await tester.pumpWidget(
      SimulatorApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();
    expect(find.text(controller.imagePath!), findsNothing);
    expect(find.text('Bernina Artista 180'), findsNothing);
    expect(find.text('Memory image'), findsNothing);
    final screen = find.byKey(const ValueKey('touchscreen'));
    await tester.tap(
      find.descendant(
        of: screen,
        matching: find.widgetWithText(FilledButton, 'Resume'),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.resumeCalls, 1);
    expect(find.text('Running'), findsNothing);
    expect(
      find.descendant(of: screen, matching: find.byType(Text)),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    preferences.dispose();
  });

  testWidgets('hold controls send press, release and cancellation', (
    tester,
  ) async {
    final changes = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HoldButton(
            label: 'Pedal',
            enabled: true,
            active: false,
            onChanged: changes.add,
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Pedal')),
    );
    expect(changes, [true]);
    await gesture.up();
    expect(changes, [true, false]);
    final cancelled = await tester.startGesture(
      tester.getCenter(find.text('Pedal')),
    );
    await cancelled.cancel();
    expect(changes, [true, false, true, false]);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    expect(changes, [true, false, true, false, true, false]);

    final removed = await tester.startGesture(
      tester.getCenter(find.text('Pedal')),
    );
    await tester.pumpWidget(const SizedBox());
    await removed.up();
    expect(changes, [true, false, true, false, true, false, true, false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('LCD maps its actual inner bounds and ignores a second pointer', (
    tester,
  ) async {
    final controller = _TouchController();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 400, child: LcdView(controller: controller)),
          ),
        ),
      ),
    );
    final screen = find.byKey(const ValueKey('touchscreen'));
    final origin = tester.getTopLeft(screen);
    final size = tester.getSize(screen);
    final first = await tester.startGesture(
      origin + Offset(size.width * 0.25, size.height * 0.75),
      pointer: 1,
    );
    expect(controller.positions.single.$1, closeTo(0.25, 0.001));
    expect(controller.positions.single.$2, closeTo(0.75, 0.001));
    final second = await tester.startGesture(
      origin + Offset(size.width * 0.5, size.height * 0.5),
      pointer: 2,
    );
    expect(controller.positions, hasLength(1));
    await second.up();
    expect(controller.releases, 0);
    await first.cancel();
    expect(controller.releases, 1);
    controller.acceptInput = false;
    final paused = await tester.startGesture(tester.getCenter(screen));
    await paused.up();
    expect(controller.positions, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });
}

class _UiController extends SimulatorController {
  MachineStatus _uiStatus = MachineStatus.empty;
  String? loadedImagePath;
  int powerOnCalls = 0;
  int resumeCalls = 0;
  String? _modulePath;
  bool _moduleActive = false;
  int moduleRestarts = 0;
  int moduleClears = 0;

  @override
  String? get moduleImagePath => _modulePath;

  @override
  String? get moduleFirmwareVersion => _modulePath == null ? null : 'SRMV03.01';

  @override
  bool get moduleAttached => _moduleActive;

  @override
  ModuleFrame? get moduleFrame {
    if (!_moduleActive) return null;
    final machine = H8Cpu();
    final cpu = H8Cpu();
    final hoop = Hoop();
    cpu.attachPortWatcher(hoop);
    return ModuleFrame(EmbroideryModule(cpu, hoop), machine);
  }

  @override
  Future<void> selectModuleImage(String path) async {
    _modulePath = path;
    notifyListeners();
  }

  @override
  Future<void> launchModule() async {
    _moduleActive = true;
    notifyListeners();
  }

  @override
  Future<void> stopModule() async {
    _moduleActive = false;
    notifyListeners();
  }

  @override
  Future<void> restartModule() async {
    moduleRestarts++;
    notifyListeners();
  }

  @override
  void clearModuleTrail() {
    moduleClears++;
    notifyListeners();
  }

  @override
  MachineStatus get status => _uiStatus;

  @override
  bool get running => status == MachineStatus.running;

  @override
  bool get hasImage => status != MachineStatus.empty;

  @override
  bool get powered => running || status == MachineStatus.paused;

  @override
  String? get imagePath =>
      hasImage ? loadedImagePath ?? r'D:\firmware\machine.bin' : null;

  @override
  Future<void> loadImage(String path) async {
    loadedImagePath = path;
    setStatus(MachineStatus.ready);
  }

  void setStatus(MachineStatus status) {
    _uiStatus = status;
    notifyListeners();
  }

  @override
  Future<void> powerOn() async {
    powerOnCalls++;
    setStatus(MachineStatus.running);
  }

  @override
  Future<void> resume() async {
    resumeCalls++;
    setStatus(MachineStatus.running);
  }
}

class _TouchController extends SimulatorController {
  bool acceptInput = true;
  final positions = <(double, double)>[];
  int releases = 0;

  @override
  bool get running => acceptInput;

  @override
  void touch(double normalizedX, double normalizedY) {
    positions.add((normalizedX, normalizedY));
  }

  @override
  void releaseTouch() => releases++;
}

class _ImageController extends _UiController {
  final _display = H8Cpu()..mem.poke(0x40000, 0x1B);
  int touches = 0;

  @override
  H8Cpu get cpu => _display;

  @override
  int get screenBase => 0x40000;

  @override
  void touch(double normalizedX, double normalizedY) => touches++;
}
