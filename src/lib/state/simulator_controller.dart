import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../emulator/bobbin_winder.dart';
import '../emulator/embroidery_module.dart';
import '../emulator/emulator_runner.dart';
import '../emulator/flash.dart';
import '../emulator/foot_control.dart';
import '../emulator/h8300h.dart';
import '../emulator/i2c_eeprom.dart';
import '../emulator/keypad.dart';
import '../emulator/main_motor.dart';
import '../emulator/needle.dart';
import '../emulator/presser_foot.dart';
import '../emulator/touch_map.dart';
import '../network/simulator_tcp_server.dart';

export '../emulator/foot_control.dart' show PedalZone;
export '../emulator/keypad.dart' show Keypad, PanelKey, PanelGlyph;

enum MachineStatus { empty, loading, ready, running, paused, stopped, error }

/// Owns the stopped machine; execution is exclusively owned by the worker.
class SimulatorController extends ChangeNotifier {
  SimulatorController({
    this.stateDirectory,
    bool? enableEeprom,
    this.native = true,
    this.targetHz = 11059200,
  }) : enableEeprom = enableEeprom ?? (stateDirectory != null);

  final String? stateDirectory;

  /// Enabled automatically when the app supplies persistent storage.
  /// An explicit override remains available for diagnostic/headless sessions.
  final bool enableEeprom;
  final int targetHz;
  final bool native;
  H8Cpu? _cpu;
  EmulatorRunner? _runner;
  MachineStatus _status = MachineStatus.empty;
  String? _imagePath, _error;
  Uint8List? _image;
  TouchRanges? _ranges;
  Future<void> _operations = Future<void>.value();
  Future<void>? _execution;
  Future<void> _persistence = Future<void>.value();
  (Object, StackTrace)? _persistenceFailure;
  int _pending = 0, _frameRevision = 0;
  int _screenBase = 0x40000;
  double _cyclesPerSecond = 0;
  bool _powered = false, _disposed = false, _closing = false;
  bool _footLowered = false, _winderEngaged = false;
  PedalZone _pedalZone = PedalZone.released;
  final Set<int> _keys = {};
  final _serialTransmitted = StreamController<List<int>>.broadcast(sync: true);
  SimulatorTcpServer? _tcpServer;
  bool _tcpEnabled = false;
  int _tcpPort = 8888;
  int _serialBaudRate = 19200;
  String? _tcpStartError;
  ModuleFirmware? _moduleFirmware;
  EmbroideryModule? _module;
  ModuleFrame? _moduleFrame;
  String? _moduleImagePath, _moduleError;
  int _hoopCode = 5;

  H8Cpu? get cpu => _cpu;
  MachineStatus get status => _status;
  String? get imagePath => _imagePath;
  String? get error => _error;
  bool get busy => _pending != 0;
  bool get hasImage => _image != null;
  bool get running => _status == MachineStatus.running;
  bool get powered => _powered;
  bool get tcpEnabled => _tcpEnabled;
  int get tcpPort => _tcpPort;
  bool get tcpListening => _tcpServer?.listening ?? false;
  String? get tcpClient => _tcpServer?.client;
  String? get tcpError => _tcpStartError ?? _tcpServer?.error;
  int get frameRevision => _frameRevision;
  int get frameBase => _screenBase;
  int get screenBase => _screenBase;
  int get stitches => _cpu?.mainMotor?.stitches ?? 0;
  double get motorDuty => _cpu?.mainMotor?.duty ?? 0;
  int get motorPhase => _cpu?.mainMotor?.phase ?? 0;
  bool get footLowered => _footLowered;
  PedalZone get pedalZone => _pedalZone;
  bool get winderEngaged => _winderEngaged;
  String get calibrationDescription => _ranges == null
      ? 'Default touch calibration (0–240)'
      : 'Firmware touch calibration: X ${_ranges!.xMin}–${_ranges!.xMax}, '
            'Y ${_ranges!.yMin}–${_ranges!.yMax}';
  double get cyclesPerSecond => _cyclesPerSecond;
  bool get moduleAttached => _module != null;
  String? get moduleImagePath => _moduleImagePath;
  String? get moduleFirmwareVersion => _moduleFirmware?.version;
  String? get moduleError => _moduleError;
  ModuleFrame? get moduleFrame => _moduleFrame;
  int get hoopCode => _hoopCode;
  String? get machineLinkVersion {
    final machine = _cpu;
    if (machine == null) return null;
    final banner = String.fromCharCodes([
      for (var i = 0; i < 9; i++) machine.mem.peek(0x200100 + i),
    ]);
    return RegExp(r'^NMMV\d\d\.\d\d$').hasMatch(banner)
        ? banner.substring(3, 8)
        : null;
  }

  String? get moduleLinkVersion => _moduleFirmware?.linkVersion;
  bool get moduleVersionMismatch =>
      machineLinkVersion != null &&
      moduleLinkVersion != null &&
      machineLinkVersion != moduleLinkVersion;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _fail(Object error, StackTrace stack) {
    if (_disposed) return;
    _error = '$error\n$stack';
    _status = MachineStatus.error;
    _runner?.pause();
    _notify();
  }

  Future<void> _enqueue(
    Future<void> Function() operation, {
    bool rethrowErrors = false,
    bool moduleOperation = false,
  }) {
    if (_disposed || _closing) return Future<void>.value();
    _pending++;
    _notify();
    final next = _operations
        .then((_) async {
          if (_disposed) return;
          try {
            await operation();
          } catch (error, stack) {
            if (moduleOperation) {
              _moduleError = '$error';
              debugPrintStack(
                label: 'Embroidery module: $error',
                stackTrace: stack,
              );
              _notify();
            } else {
              _fail(error, stack);
            }
            if (rethrowErrors) rethrow;
          }
        })
        .whenComplete(() {
          _pending--;
          _notify();
        });
    _operations = next.catchError((Object _, StackTrace _) {});
    return next;
  }

  Future<void> loadImage(String path) => _enqueue(() async {
    await _stopTcpServer();
    _powered = false;
    await _stopExecution();
    _detachModule();
    _releaseInputs();
    _status = MachineStatus.loading;
    _error = null;
    _powered = false;
    _notify();
    final file = File(path);
    final length = await file.length();
    if (length != 0x1000000 && length != flashImageSize()) {
      throw FormatException(
        'Unsupported firmware size: $length bytes. Expected exactly '
        '16777216 (full dump) or ${flashImageSize()} (compact flash).',
      );
    }
    final bytes = await file.readAsBytes();
    if (_disposed) return;
    if (bytes.length != length) {
      throw const FormatException('Firmware changed while being read.');
    }
    await _persistEeprom();
    _image = bytes;
    _imagePath = file.absolute.path;
    await _coldBoot();
    _status = MachineStatus.ready;
  });

  Future<void> _coldBoot() async {
    final image = _image;
    if (image == null) throw StateError('Load a firmware image first.');
    final machine = H8Cpu();
    // A dump contains stale RAM, display and peripheral state. Only the flash
    // devices survive a cold power cycle; do not restore the captured RAM.
    final padded = applyFlashImage(
      image,
      machine.mem.poke,
      addressed: image.length == 0x1000000,
    );
    if (padded != 0) {
      throw StateError('Incomplete firmware image: $padded bytes.');
    }
    for (final region in artista180Flash) {
      machine.attachFlash(JedecFlash.forRegion(region));
    }
    machine.attachKeypad(Keypad());
    machine.attachNeedle(NeedleShaft());
    machine.attachPresserFoot(PresserFoot());
    machine.attachBobbinWinder(BobbinWinder());
    machine.attachFootControl(FootControl());
    machine.attachMainMotor(MainMotor());
    if (enableEeprom) {
      final device = I2cEeprom();
      final file = _eepromFile;
      if (file != null && await file.exists()) {
        final problem = device.fromJson(await file.readAsString());
        if (problem != null) throw FormatException(problem, file.path);
      }
      machine.attachEeprom(device);
    }
    if (_disposed) return;
    machine.reset();
    machine.mem.allocate(0x40000);
    _cpu = machine;
    _serialBaudRate = machine.sci[1].baudAt(11059200).round();
    _ranges = readFirmwareTouchRanges(machine.peekBus);
    _screenBase = 0x40000;
    _cyclesPerSecond = 0;
    _keys.clear();
    _footLowered = false;
    _winderEngaged = false;
    _pedalZone = PedalZone.released;
    _releaseInputs();
    _runner?.dispose();
    _runner = EmulatorRunner(native: native);
    _frameRevision++;
  }

  Future<void> powerOn() => _enqueue(() async {
    if (running) return;
    await _stopExecution();
    if (!_powered || _status == MachineStatus.error) {
      await _persistEeprom();
      await _coldBoot();
    }
    if (_disposed) return;
    _error = null;
    _powered = true;
    _startExecution();
    await _startTcpServer();
  });

  Future<void> powerOff() => _enqueue(() async {
    await _stopTcpServer();
    _powered = false;
    await _stopExecution();
    _detachModule();
    _releaseInputs();
    await _persistEeprom();
    _powered = false;
    _cyclesPerSecond = 0;
    if (_status != MachineStatus.error) {
      _status = hasImage ? MachineStatus.stopped : MachineStatus.empty;
    }
  });

  Future<void> pause() => _enqueue(() async {
    await _stopExecution();
    _releaseInputs();
  });

  Future<void> resume() => _enqueue(() async {
    if (!_powered || _cpu == null) {
      throw StateError('Power on the machine before resuming.');
    }
    if (_status == MachineStatus.error) {
      throw StateError('Reset the machine before resuming after an error.');
    }
    if (!running) _startExecution();
  });

  Future<void> reset() => _enqueue(() async {
    final restart = running;
    await _stopTcpServer();
    await _stopExecution();
    _detachModule();
    _releaseInputs();
    await _persistEeprom();
    await _coldBoot();
    if (_disposed) return;
    _error = null;
    _status = _powered ? MachineStatus.paused : MachineStatus.ready;
    if (restart) _startExecution();
    await _startTcpServer();
  });

  Future<void> selectModuleImage(String path) => _enqueue(() async {
    if (moduleAttached) {
      throw StateError('Stop the embroidery module before selecting an image.');
    }
    _moduleError = null;
    final file = File(path);
    final length = await file.length();
    if (length != 0x1000000) {
      throw FormatException(
        'Unsupported module image size: $length bytes. '
        'Expected exactly 16777216 (full address-space dump).',
      );
    }
    final bytes = await file.readAsBytes();
    if (_disposed) return;
    if (bytes.length != length) {
      throw const FormatException('Module image changed while being read.');
    }
    final firmware = ModuleFirmware(bytes);
    _moduleFirmware = firmware;
    _moduleImagePath = file.absolute.path;
  }, moduleOperation: true);

  Future<void> launchModule() =>
      _enqueue(() => _launchModule(restart: false), moduleOperation: true);

  Future<void> restartModule() =>
      _enqueue(() => _launchModule(restart: true), moduleOperation: true);

  Future<void> _launchModule({required bool restart}) async {
    if (!_powered || (!running && _status != MachineStatus.paused)) {
      throw StateError(
        'Power on the sewing machine before launching the module.',
      );
    }
    if (restart != moduleAttached) {
      throw StateError(
        restart
            ? 'No embroidery module is attached.'
            : 'Module already attached.',
      );
    }
    final firmware = _moduleFirmware;
    if (firmware == null) throw StateError('Select a module image first.');
    _moduleError = null;
    // Validate/build before pausing a healthy machine. A bad image must not
    // tear down the sewing session or disconnect its TCP client.
    final prepared = firmware.boot();
    final wasRunning = running;
    await _stopExecution();
    if (_disposed || _status == MachineStatus.error) return;
    final previous = _module;
    if (previous != null) {
      final hoop = previous.hoop;
      previous.cpu.detachPortWatcher(hoop);
      prepared.cpu.detachPortWatcher(prepared.hoop);
      _detachModule();
      prepared.cpu.attachPortWatcher(hoop);
      hoop.reset();
      _module = EmbroideryModule(prepared.cpu, hoop);
    } else {
      _module = prepared;
      _module!.hoop.code = _hoopCode;
    }
    _module!.connect(_cpu!);
    _moduleFrame = ModuleFrame(_module!, _cpu!);
    _releaseInputs();
    if (wasRunning) _startExecution();
  }

  Future<void> stopModule() => _enqueue(() async {
    _moduleError = null;
    final wasRunning = running;
    await _stopExecution();
    _detachModule();
    if (wasRunning && _status != MachineStatus.error && !_disposed) {
      _startExecution();
    }
  }, moduleOperation: true);

  void _detachModule() {
    final module = _module;
    if (module != null && _cpu != null) module.disconnect(_cpu!);
    _module = null;
    _moduleFrame = null;
  }

  void setModuleHoop(int code) {
    RangeError.checkValueInInterval(code, 0, 7, 'code');
    _hoopCode = code;
    if (_module != null) _moduleInput(SetModuleHoop(code));
    _notify();
  }

  void clearModuleTrail() => _moduleInput(const ClearModuleTrail());

  void _moduleInput(EmulatorInput input) {
    if (_disposed || _module == null || _cpu == null) return;
    applyEmulatorInput(_cpu!, input, module: _module);
    _runner?.input(input);
    if (!(_runner?.ownsMachine ?? false)) {
      _moduleFrame = ModuleFrame(_module!, _cpu!);
    }
    _notify();
  }

  Future<void> configureTcp({required bool enabled, required int port}) async {
    RangeError.checkValueInInterval(port, 1, 65535, 'port');
    await _enqueue(() async {
      await _stopTcpServer();
      _tcpEnabled = enabled;
      _tcpPort = port;
      await _startTcpServer();
    });
  }

  Future<void> _startTcpServer() async {
    if (!_tcpEnabled || !_powered || _disposed || _closing) return;
    final server = _tcpServer ??= SimulatorTcpServer(
      receive: _receiveSerial,
      transmitted: _serialTransmitted.stream,
      baudRate: () => _serialBaudRate,
      machineRunning: () => running && _powered && !_disposed && !_closing,
      onChanged: _notify,
    );
    try {
      await server.start(_tcpPort);
      _tcpStartError = null;
    } catch (error, stack) {
      // A port conflict must not stop the sewing machine.
      _tcpStartError = '$error';
      debugPrintStack(label: 'TCP server: $error', stackTrace: stack);
    }
    _notify();
  }

  Future<void> _stopTcpServer() async {
    await _tcpServer?.stop();
    _tcpStartError = null;
  }

  void _receiveSerial(List<int> bytes) {
    if (!running || !_powered || _disposed || _closing) {
      throw StateError('The machine must be running to receive serial data.');
    }
    final input = ReceiveSciBytes(1, List<int>.of(bytes));
    // Unlike held controls, queued serial bytes must not also be replayed
    // from the detached mirror when ownership returns from the worker.
    if (_runner!.ownsMachine) {
      _runner!.input(input);
    } else {
      applyEmulatorInput(_cpu!, input);
    }
  }

  void _publishSerial(EmulatorEvents events) {
    if (events.baudRates case final rates?) _serialBaudRate = rates[1];
    final bytes = events.transmitted[1];
    if (bytes.isNotEmpty) _serialTransmitted.add(List<int>.of(bytes));
  }

  void _startExecution() {
    final machine = _cpu;
    if (machine == null) throw StateError('Load a firmware image first.');
    _status = MachineStatus.running;
    _execution = _run(machine);
  }

  Future<void> _run(H8Cpu machine) async {
    try {
      final result = await _runner!.run(
        machine,
        targetHz: targetHz,
        screenBase: _screenBase,
        onSerial: _publishSerial,
        module: _module,
        onFrame: (frame) {
          if (_disposed) return;
          frame.applyTo(machine);
          _screenBase = frame.screenBase;
          if (frame.eeprom case final eeprom?) {
            machine.eeprom?.data.setAll(0, eeprom.data);
          }
          if (frame.events.eepromCommitted) _schedulePersistence();
          _publishSerial(frame.events);
          _cyclesPerSecond = frame.cyclesPerSecond;
          _moduleFrame = frame.module;
          _frameRevision++;
          _notify();
        },
      );
      if (_disposed) return;
      _cpu = result.cpu;
      _module = result.module;
      _moduleFrame = _module == null ? null : ModuleFrame(_module!, result.cpu);
      _publishSerial(result.events);
      _cyclesPerSecond = result.cyclesPerSecond;
      _frameRevision++;
      if (result.events.eepromCommitted) _schedulePersistence();
      if (result.stop == EmulatorStop.error ||
          result.stop == EmulatorStop.halted) {
        throw StateError(result.error ?? result.cpu.haltReason);
      }
      if (_status != MachineStatus.error) _status = MachineStatus.paused;
      _notify();
    } catch (error, stack) {
      _fail(error, stack);
    }
  }

  Future<void> _stopExecution() async {
    final execution = _execution;
    if (execution == null) return;
    _runner?.pause();
    await execution;
    _execution = null;
  }

  void _input(EmulatorInput input) {
    if (_disposed || _cpu == null) return;
    // Keep host input state current, including the brief worker startup window.
    applyEmulatorInput(_cpu!, input);
    _runner?.input(input);
  }

  void touch(double normalizedX, double normalizedY) {
    if (!normalizedX.isFinite || !normalizedY.isFinite) return;
    final ranges = _ranges ?? (xMin: 0, xMax: 240, yMin: 0, yMax: 240);
    final x =
        (ranges.xMin + normalizedX.clamp(0, 1) * (ranges.xMax - ranges.xMin))
            .round();
    final y =
        (ranges.yMin + normalizedY.clamp(0, 1) * (ranges.yMax - ranges.yMin))
            .round();
    _driveTouch(x, y);
  }

  void _driveTouch(int x, int y) {
    for (final channel in [1, 5]) {
      _input(SetAnalogInput(channel, x));
    }
    for (final channel in [0, 4]) {
      _input(SetAnalogInput(channel, y));
    }
  }

  void releaseTouch() => _driveTouch(0, 0);

  void pressKey(PanelKey key, bool down) {
    if (_disposed || _cpu == null) return;
    if (!Keypad.panelKeys.any((known) => known.code == key.code)) return;
    if (down) {
      _keys.add(key.code);
    } else {
      _keys.remove(key.code);
    }
    _input(SetPanelKeys(Set.of(_keys), const {}));
    _notify();
  }

  void turnKnob(int index, int detents) {
    if (index < 0 || index >= 2 || detents == 0) return;
    _input(TurnPanelKnob(index, detents));
    _notify();
  }

  void setPedal(PedalZone zone) {
    if (_disposed || _cpu == null) return;
    _pedalZone = zone;
    _input(SetFootControl(zone, true));
    _notify();
  }

  void setFootLowered(bool lowered) {
    if (_disposed || _cpu == null) return;
    _footLowered = lowered;
    _input(
      SetPresserFootPosition(
        lowered ? FootPosition.lowered : FootPosition.raised,
      ),
    );
    _notify();
  }

  void setWinderEngaged(bool engaged) {
    if (_disposed || _cpu == null) return;
    _winderEngaged = engaged;
    _input(
      SetBobbinWinderPosition(
        engaged ? WinderPosition.engaged : WinderPosition.off,
      ),
    );
    _notify();
  }

  void turnHandwheel() {
    _input(const AdvanceHandwheel());
    _notify();
  }

  void _releaseInputs() {
    _keys.clear();
    releaseTouch();
    _input(const SetPanelKeys({}, {}));
    _pedalZone = PedalZone.released;
    _input(const SetFootControl(PedalZone.released, true));
  }

  void releaseInputs() {
    final changed = _keys.isNotEmpty || _pedalZone != PedalZone.released;
    _releaseInputs();
    // Views also release their inputs during teardown, potentially in build.
    if (changed) scheduleMicrotask(_notify);
  }

  File? get _eepromFile {
    if (!enableEeprom || _imagePath == null) return null;
    final home =
        Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'];
    final root =
        stateDirectory ??
        (home == null
            ? null
            : '$home${Platform.pathSeparator}EmbroiderySimulator');
    if (root == null) {
      throw StateError('No app data directory is available for EEPROM.');
    }
    var hash = 0x811c9dc5;
    final path = Platform.isWindows ? _imagePath!.toLowerCase() : _imagePath!;
    for (final code in path.codeUnits) {
      hash = ((hash ^ code) * 0x01000193) & 0xffffffff;
    }
    return File(
      '$root${Platform.pathSeparator}eeprom-${hash.toRadixString(16)}.json',
    );
  }

  void _schedulePersistence() {
    final device = _cpu?.eeprom;
    if (device == null) return;
    final text = device.toJson();
    final file = _eepromFile;
    if (file == null) return;
    _persistence = _persistence
        .then((_) async {
          await file.parent.create(recursive: true);
          await file.writeAsString(text, flush: true);
        })
        .catchError((Object error, StackTrace stack) {
          _persistenceFailure = (error, stack);
          _fail(error, stack);
        });
  }

  Future<void> _persistEeprom() async {
    _schedulePersistence();
    await _persistence;
    if (_persistenceFailure case final failure?) {
      _persistenceFailure = null;
      Error.throwWithStackTrace(failure.$1, failure.$2);
    }
  }

  Future<void> shutdown() {
    if (_disposed || _closing) return _operations;
    final completion = _enqueue(() async {
      await _stopTcpServer();
      _powered = false;
      await _stopExecution();
      _detachModule();
      _releaseInputs();
      await _persistEeprom();
      _runner?.dispose();
      _runner = null;
      _powered = false;
      if (_status != MachineStatus.error) {
        _status = hasImage ? MachineStatus.stopped : MachineStatus.empty;
      }
    }, rethrowErrors: true);
    _closing = true;
    return completion;
  }

  @override
  void dispose() {
    if (_disposed) return;
    // Prefer awaiting shutdown so the acknowledged state is persisted. Synchronous
    // disposal still stops the isolate immediately and suppresses late callbacks.
    _disposed = true;
    _powered = false;
    _tcpServer?.dispose();
    unawaited(_serialTransmitted.close());
    _runner?.dispose();
    _runner = null;
    super.dispose();
  }
}
