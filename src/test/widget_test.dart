import 'package:embroidery_simulator/app.dart';
import 'package:embroidery_simulator/l10n/app_localizations.dart';
import 'package:embroidery_simulator/state/app_preferences.dart';
import 'package:embroidery_simulator/state/simulator_controller.dart';
import 'package:embroidery_simulator/ui/machine_controls.dart';
import 'package:embroidery_simulator/ui/lcd_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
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
      findsNothing,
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
    'LCD caps its size, powers on and resumes without running overlays',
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
      expect(tester.getSize(screen), const Size(640, 480));
      expect(
        find.descendant(of: screen, matching: find.byType(DecoratedBox)),
        findsNothing,
      );
      await tester.tap(find.text('Open image and power on'));
      expect(opened, 1);
      controller.setStatus(MachineStatus.ready);
      await tester.pump();
      expect(find.text('Power on to start the machine'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Power on'));
      await tester.pump();
      expect(controller.powerOnCalls, 1);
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
      expect(find.text('Paused'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Resume'));
      await tester.pump();
      expect(controller.resumeCalls, 1);
      expect(
        find.descendant(of: screen, matching: find.byType(Text)),
        findsNothing,
      );
      await showDisplay(320);
      expect(tester.getSize(screen), const Size(320, 240));

      controller.setStatus(MachineStatus.empty);
      await showDisplay(320, busy: true);
      final open = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Open image and power on'),
      );
      expect(open.onPressed, isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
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
