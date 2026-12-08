import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import '../l10n/app_localizations.dart';
import '../state/app_preferences.dart';
import '../state/simulator_controller.dart';
import '../state/embroidery_window.dart';
import 'lcd_view.dart';
import 'embroidery_module_view.dart';
import 'machine_controls.dart';
import 'settings_dialog.dart';

const _emulatorProjectUrl = 'https://github.com/dj-on-github/sim_h83003';
const _menuStyle = MenuStyle(
  padding: WidgetStatePropertyAll(EdgeInsets.zero),
  minimumSize: WidgetStatePropertyAll(Size.zero),
);
const _menuItemStyle = ButtonStyle(
  padding: WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: 12, vertical: 4),
  ),
  minimumSize: WidgetStatePropertyAll(Size(0, 32)),
);
const _submenuStyle = ButtonStyle(
  padding: WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: 8, vertical: 4),
  ),
  minimumSize: WidgetStatePropertyAll(Size(0, 28)),
);

class SimulatorScreen extends StatefulWidget {
  const SimulatorScreen({
    super.key,
    required this.controller,
    required this.preferences,
    this.manageWindow = false,
  });

  final SimulatorController controller;
  final AppPreferences preferences;
  final bool manageWindow;

  @override
  State<SimulatorScreen> createState() => _SimulatorScreenState();
}

class _SimulatorScreenState extends State<SimulatorScreen>
    with WidgetsBindingObserver, WindowListener, TickerProviderStateMixin {
  late TabController _tabs;
  bool _diagnostics = false;
  bool _actionPending = false;
  bool _closing = false;
  final _machineControlsKey = GlobalKey();
  late final EmbroideryWindow _embroideryWindow;

  SimulatorController get machine => widget.controller;
  AppLocalizations get l10n => AppLocalizations.of(context);

  @override
  void initState() {
    super.initState();
    _embroideryWindow = EmbroideryWindow(
      handleMethod: _handleEmbroideryWindowMethod,
      onError: _report,
    )..addListener(_embroideryWindowChanged);
    _tabs = TabController(length: 3, vsync: this)..addListener(_tabChanged);
    WidgetsBinding.instance.addObserver(this);
    if (widget.manageWindow) {
      windowManager.addListener(this);
      unawaited(_perform(() => windowManager.setPreventClose(true)));
    }
  }

  void _tabChanged() {
    if (_tabs.indexIsChanging) machine.releaseInputs();
  }

  void _embroideryWindowChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _detachEmbroidery() => _perform(() async {
    machine.releaseInputs();
    await _embroideryWindow.open();
    if (mounted && _embroideryWindow.detached) _tabs.animateTo(0);
  });

  Future<Object?> _handleEmbroideryWindowMethod(MethodCall call) async {
    if (call.method != 'snapshot') {
      if (!_enabled) throw StateError(l10n.restarting);
      switch (call.method) {
        case 'select':
          await _openModule(existingPath: call.arguments as String);
        case 'launch':
          await _machineAction(machine.launchModule);
        case 'stop':
          await _machineAction(machine.stopModule);
        case 'restart':
          await _machineAction(machine.restartModule);
        case 'clear':
          machine.clearModuleTrail();
        case 'hoop':
          machine.setModuleHoop(call.arguments as int);
        default:
          throw UnsupportedError('Unknown module method: ${call.method}');
      }
    }
    return embroideryWindowSnapshot(
      machine,
      widget.preferences,
      enabled: _enabled,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      machine.releaseInputs();
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  @override
  void onWindowBlur() {
    machine.releaseInputs();
    FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  void onWindowClose() => unawaited(_exit());

  Future<void> _exit() async {
    if (_closing) return;
    _closing = true;
    try {
      await _embroideryWindow.close();
      await machine.shutdown();
      if (widget.manageWindow) await windowManager.destroy();
    } catch (error, stack) {
      _closing = false;
      _report(error, stack);
    }
  }

  void _report(Object error, StackTrace stack) {
    debugPrintStack(label: '$error', stackTrace: stack);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$error'), duration: const Duration(seconds: 8)),
    );
  }

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
    } catch (error, stack) {
      _report(error, stack);
    }
  }

  Future<void> _machineAction(Future<void> Function() action) async {
    if (_actionPending) return;
    setState(() => _actionPending = true);
    try {
      await _perform(action);
    } finally {
      if (mounted) setState(() => _actionPending = false);
    }
  }

  Future<void> _open({String? existingPath, bool powerOn = false}) =>
      _machineAction(() async {
        machine.releaseInputs();
        final path =
            existingPath ??
            (await openFile(
              acceptedTypeGroups: const [
                XTypeGroup(label: 'Binary memory image', extensions: ['bin']),
              ],
            ))?.path;
        if (path == null) return;
        await machine.loadImage(path);
        if (machine.hasImage &&
            machine.imagePath == path &&
            machine.error == null) {
          await widget.preferences.rememberImage(path);
          if (powerOn) await machine.powerOn();
        }
      });

  Future<void> _openModule({String? existingPath}) => _machineAction(() async {
    machine.releaseInputs();
    final path =
        existingPath ??
        (await openFile(
          acceptedTypeGroups: const [
            XTypeGroup(label: 'Module memory image', extensions: ['bin']),
          ],
        ))?.path;
    if (path == null) return;
    await machine.selectModuleImage(path);
    if (machine.moduleImagePath != null && machine.moduleError == null) {
      await widget.preferences.rememberModuleImage(machine.moduleImagePath!);
    }
  });

  void _toggleDiagnostics() {
    machine.releaseInputs();
    final old = _tabs;
    final index = old.index.clamp(0, 2);
    old.removeListener(_tabChanged);
    setState(() {
      _diagnostics = !_diagnostics;
      _tabs = TabController(
        length: _diagnostics ? 4 : 3,
        initialIndex: index,
        vsync: this,
      )..addListener(_tabChanged);
    });
    old.dispose();
  }

  void _showText(String title, String body) {
    machine.releaseInputs();
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(child: Text(body)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }

  Future<void> _showAbout() => _perform(() async {
    machine.releaseInputs();
    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    showAboutDialog(
      context: context,
      applicationName: l10n.appTitle,
      applicationVersion: l10n.aboutVersion(info.version, info.buildNumber),
      applicationIcon: Image.asset(
        'assets/images/app_icon.png',
        width: 64,
        height: 64,
      ),
      applicationLegalese: l10n.aboutAttribution,
      children: [
        const SizedBox(height: 12),
        Text(l10n.aboutBody),
        const SizedBox(height: 12),
        Text(l10n.emulatorSource),
        InkWell(
          onTap: () => _perform(() async {
            if (!await launchUrl(Uri.parse(_emulatorProjectUrl))) {
              throw StateError(l10n.openLinkFailure(_emulatorProjectUrl));
            }
          }),
          child: Text(
            _emulatorProjectUrl,
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ],
    );
  });

  void _settings() {
    machine.releaseInputs();
    showDialog<void>(
      context: context,
      builder: (context) =>
          SettingsDialog(controller: machine, preferences: widget.preferences),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (widget.manageWindow) windowManager.removeListener(this);
    _embroideryWindow.removeListener(_embroideryWindowChanged);
    _embroideryWindow.dispose();
    _tabs.dispose();
    super.dispose();
  }

  bool get _enabled => !machine.busy && !_actionPending && !_closing;

  Widget _menuItem(
    String label,
    VoidCallback? action, {
    Widget? icon,
    MenuSerializableShortcut? shortcut,
  }) => MenuItemButton(
    style: _menuItemStyle,
    onPressed: action,
    leadingIcon: icon,
    shortcut: shortcut,
    child: Text(label),
  );

  Widget _menus() => MenuBar(
    style: _menuStyle,
    children: [
      SubmenuButton(
        style: _submenuStyle,
        menuStyle: _menuStyle,
        menuChildren: [
          _menuItem(
            l10n.openImage,
            _enabled ? () => _open() : null,
            icon: const Icon(Icons.folder_open),
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyO,
              control: true,
            ),
          ),
          SubmenuButton(
            style: _menuItemStyle,
            menuStyle: _menuStyle,
            menuChildren: [
              if (widget.preferences.recentImages.isEmpty)
                _menuItem(l10n.noRecentImages, null),
              for (final path in widget.preferences.recentImages)
                _menuItem(
                  path.split(RegExp(r'[/\\]')).last,
                  _enabled ? () => _open(existingPath: path) : null,
                ),
              if (widget.preferences.recentImages.isNotEmpty) ...[
                const Divider(height: 1),
                _menuItem(
                  l10n.clearRecent,
                  () => _perform(widget.preferences.clearRecent),
                ),
              ],
            ],
            child: Text(l10n.recentImages),
          ),
          const Divider(height: 1),
          _menuItem(l10n.settings, _settings),
          const Divider(height: 1),
          _menuItem(l10n.exit, _exit),
        ],
        child: Text(l10n.fileMenu),
      ),
      SubmenuButton(
        style: _submenuStyle,
        menuStyle: _menuStyle,
        menuChildren: [
          _menuItem(l10n.general, () => _tabs.animateTo(0)),
          _menuItem(
            l10n.debug,
            _toggleDiagnostics,
            icon: Icon(
              _diagnostics ? Icons.check_box : Icons.check_box_outline_blank,
            ),
          ),
        ],
        child: Text(l10n.viewMenu),
      ),
      SubmenuButton(
        style: _submenuStyle,
        menuStyle: _menuStyle,
        menuChildren: [
          _menuItem(
            machine.powered ? l10n.powerOff : l10n.powerOn,
            _enabled && machine.hasImage
                ? () => _machineAction(
                    machine.powered ? machine.powerOff : machine.powerOn,
                  )
                : null,
          ),
          _menuItem(
            machine.running ? l10n.pause : l10n.resume,
            _enabled && machine.powered
                ? () => _machineAction(
                    machine.running ? machine.pause : machine.resume,
                  )
                : null,
          ),
          _menuItem(
            l10n.reset,
            _enabled && machine.hasImage
                ? () => _machineAction(machine.reset)
                : null,
          ),
        ],
        child: Text(l10n.toolsMenu),
      ),
      SubmenuButton(
        style: _submenuStyle,
        menuStyle: _menuStyle,
        menuChildren: [
          _menuItem(
            l10n.checkUpdates,
            () => _showText(l10n.checkUpdatesTitle, l10n.updatesNotConfigured),
          ),
          _menuItem(l10n.about, _showAbout),
        ],
        child: Text(l10n.helpMenu),
      ),
    ],
  );

  Widget _toolbar() {
    final outlinedStyle = OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      disabledForegroundColor: Colors.white38,
      side: const BorderSide(color: Colors.white54),
    );
    return SizedBox(
      height: kToolbarHeight,
      child: AppBar(
        primary: false,
        backgroundColor: const Color(0xFF303030),
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset('assets/images/app_icon.png', width: 24, height: 24),
            const SizedBox(width: 8),
            Flexible(
              child: Text(l10n.appTitle, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: OutlinedButton.icon(
              style: outlinedStyle,
              onPressed: _enabled ? () => _open() : null,
              icon: const Icon(Icons.folder_open, size: 18),
              label: Text(l10n.openButton),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                foregroundColor: Colors.white,
                disabledForegroundColor: Colors.white38,
                disabledBackgroundColor: Colors.white10,
              ),
              onPressed: _enabled && machine.hasImage
                  ? () => _machineAction(
                      machine.powered ? machine.powerOff : machine.powerOn,
                    )
                  : null,
              icon: const Icon(Icons.power_settings_new, size: 18),
              label: Text(machine.powered ? l10n.powerOff : l10n.powerOn),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: OutlinedButton.icon(
              style: outlinedStyle,
              onPressed: _enabled && machine.powered
                  ? () => _machineAction(
                      machine.running ? machine.pause : machine.resume,
                    )
                  : null,
              icon: Icon(
                machine.running ? Icons.pause : Icons.play_arrow,
                size: 18,
              ),
              label: Text(machine.running ? l10n.pause : l10n.resume),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IconButton(
              color: Colors.white,
              disabledColor: Colors.white38,
              tooltip: l10n.reset,
              onPressed: _enabled && machine.hasImage
                  ? () => _machineAction(machine.reset)
                  : null,
              icon: const Icon(Icons.restart_alt),
            ),
          ),
        ],
      ),
    );
  }

  Widget _general() => SingleChildScrollView(
    padding: const EdgeInsets.all(12),
    child: _console(),
  );

  Widget _console() => LayoutBuilder(
    builder: (context, constraints) {
      final display = LcdView(
        controller: machine,
        busy: !_enabled,
        onOpenImage: () => _open(powerOn: true),
        onPowerOn: () => _machineAction(machine.powerOn),
        onResume: () => _machineAction(machine.resume),
      );
      final panel = FrontPanel(controller: machine);
      final controls = MachineControls(
        key: _machineControlsKey,
        controller: machine,
      );
      const gap = 24.0;
      const displayWidth = 640.0;
      const controlsWidth = 280.0;
      const panelMinWidth = 220.0;
      if (constraints.maxWidth >=
          displayWidth + controlsWidth + panelMinWidth + gap * 2) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: displayWidth, child: display),
            const SizedBox(width: gap),
            SizedBox(width: controlsWidth, child: controls),
            const SizedBox(width: gap),
            Expanded(child: panel),
          ],
        );
      }
      final screen = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [display, const SizedBox(height: 16), panel],
      );
      if (constraints.maxWidth < 760) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            screen,
            const SizedBox(height: gap),
            controls,
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: displayWidth),
              child: screen,
            ),
          ),
          const SizedBox(width: gap),
          SizedBox(width: controlsWidth, child: controls),
        ],
      );
    },
  );

  Widget _unavailable(IconData icon, String title, String body) => Center(
    child: Padding(
      padding: const EdgeInsets.all(40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 16),
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 10),
          Text(body, textAlign: TextAlign.center),
        ],
      ),
    ),
  );

  Widget _diagnosticView() => SingleChildScrollView(
    padding: const EdgeInsets.all(24),
    child: SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.debug, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 12),
          Text(l10n.diagnosticsHint),
          const Divider(height: 32),
          Text('${l10n.image}: ${machine.imagePath ?? "-"}'),
          Text('${l10n.calibration}: ${machine.calibrationDescription}'),
          Text(
            'CPU: ${(machine.cyclesPerSecond / 1000000).toStringAsFixed(2)} MHz',
          ),
          Text(
            'PC: ${machine.cpu?.pc.toRadixString(16).padLeft(6, "0") ?? "-"}',
          ),
          Text('Cycles: ${machine.cpu?.cycles ?? 0}'),
          Text('Motor duty: ${(machine.motorDuty * 100).toStringAsFixed(1)}%'),
          if (machine.moduleFrame case final module?) ...[
            const Divider(height: 32),
            Text('${l10n.module}: ${machine.moduleFirmwareVersion}'),
            Text('PC: ${module.pc.toRadixString(16).padLeft(6, "0")}'),
            Text('Cycles: ${module.cycles}'),
            Text(
              'SCI0: ${module.machineToModule} machine to module, '
              '${module.moduleToMachine} module to machine',
            ),
            Text(
              'Clock skew: ${module.skew} states, worst ${module.worstSkew}',
            ),
            Text(
              'Hoop code measured: ${module.measuredHoop}; '
              'status: 0x${module.status.toRadixString(16)}',
            ),
            Text(
              'Steps: X ${module.xSteps}, Y ${module.ySteps}; '
              'stalls: ${module.stalls}; unknown phase writes: '
              '${module.unknownWrites}',
            ),
          ],
          if (machine.error case final error?) Text(error),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([machine, widget.preferences]),
    builder: (context, _) => CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): () {
          if (_enabled) unawaited(_open());
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _menus(),
                _toolbar(),
                if ((machine.error ?? machine.tcpError) case final error?)
                  MaterialBanner(
                    content: SelectableText(error),
                    leading: const Icon(Icons.error_outline),
                    actions: [
                      TextButton(
                        onPressed: _enabled
                            ? machine.error != null
                                  ? () => _open()
                                  : _settings
                            : null,
                        child: Text(
                          machine.error != null
                              ? l10n.openButton
                              : l10n.settings,
                        ),
                      ),
                    ],
                  ),
                TabBar(
                  controller: _tabs,
                  isScrollable: true,
                  tabs: [
                    Tab(text: l10n.general),
                    Tab(text: l10n.embroidery),
                    Tab(text: l10n.pcCard),
                    if (_diagnostics) Tab(text: l10n.debug),
                  ],
                ),
                const Divider(height: 1),
                Expanded(
                  child: TabBarView(
                    controller: _tabs,
                    children: [
                      _general(),
                      if (_embroideryWindow.detached)
                        Center(
                          child: OutlinedButton.icon(
                            onPressed: _embroideryWindow.opening
                                ? null
                                : () => _perform(_embroideryWindow.close),
                            icon: const Icon(Icons.close_fullscreen),
                            label: Text(l10n.reattachEmbroidery),
                          ),
                        )
                      else
                        EmbroideryModuleView(
                          controller: machine,
                          enabled: _enabled && !_embroideryWindow.opening,
                          onDetach: _detachEmbroidery,
                          onSelect: () => _openModule(),
                          previousImage: widget.preferences.lastModuleImage,
                          onPrevious: () => _openModule(
                            existingPath: widget.preferences.lastModuleImage,
                          ),
                          onLaunch: () => _machineAction(machine.launchModule),
                          onStop: () => _machineAction(machine.stopModule),
                          onRestart: () =>
                              _machineAction(machine.restartModule),
                        ),
                      _unavailable(
                        Icons.sd_card_outlined,
                        l10n.unavailableCard,
                        l10n.unavailableCardBody,
                      ),
                      if (_diagnostics) _diagnosticView(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
