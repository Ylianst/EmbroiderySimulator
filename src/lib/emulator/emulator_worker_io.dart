import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'emulator_runner.dart';
import 'embroidery_module.dart';
import 'h8300h.dart';
import 'keypad.dart';
import 'lcd.dart';
import 'native_cpu.dart';

const workerSupported = true;

class PlatformEmulatorRunner implements EmulatorRunner {
  final _messages = ReceivePort();
  final _errors = ReceivePort();
  final _exits = ReceivePort();
  final _ready = Completer<SendPort>();
  Isolate? _isolate;
  Completer<EmulatorRunResult>? _completion;
  void Function(EmulatorFrame)? _onFrame;
  void Function(EmulatorEvents)? _onSerial;
  bool _disposed = false, _pauseRequested = false;
  Object? _failure;
  int _runId = 0;
  int _inputSequence = 0;
  final Map<int, EmulatorInput> _pendingInputs = {};

  @override
  bool ownsMachine = false;

  PlatformEmulatorRunner({
    this.native = const bool.fromEnvironment('H8_NATIVE', defaultValue: true),
  }) {
    _messages.listen(_receive);
    _errors.listen((dynamic error) {
      _fail(StateError('Emulator isolate failed: $error'));
    });
    _exits.listen((dynamic _) {
      if (!_disposed) _fail(StateError('Emulator isolate exited unexpectedly'));
    });
  }

  final bool native;

  Future<SendPort> _start() async {
    if (_isolate == null && !_disposed) {
      _isolate = await Isolate.spawn(
        _workerMain,
        _messages.sendPort,
        onError: _errors.sendPort,
        onExit: _exits.sendPort,
        errorsAreFatal: true,
        debugName: 'H8 emulator',
      );
      if (_disposed) {
        _isolate!.kill(priority: Isolate.immediate);
        throw StateError('Emulator runner disposed during startup');
      }
    }
    return _ready.future;
  }

  void _receive(dynamic message) {
    switch (message) {
      case SendPort port:
        if (!_ready.isCompleted) _ready.complete(port);
      case _Frame(:final id, :final frame, :final lastInput):
        if (id == _runId && _completion != null) {
          _pendingInputs.removeWhere((sequence, _) => sequence <= lastInput);
          try {
            _onFrame!(frame);
          } catch (error, stack) {
            _fail(error, stack);
            return;
          }
          _ready.future.then((port) => port.send(_Ack(id)));
        }
      case _Serial(:final id, :final events):
        if (id == _runId && _completion != null) {
          try {
            _onSerial!(events);
          } catch (error, stack) {
            _fail(error, stack);
            return;
          }
          // Serial readers must finish their microtasks and send their reply
          // before the worker advances a time-limited firmware handshake.
          Timer.run(() {
            if (id == _runId && _completion != null) {
              _ready.future.then((port) => port.send(_SerialAck(id)));
            }
          });
        }
      case _Stopped(:final id, :final result, :final lastInput):
        if (id == _runId && _completion != null) {
          _pendingInputs.removeWhere((sequence, _) => sequence <= lastInput);
          var irqIgnored = result.events.irqIgnored;
          try {
            for (final input in _pendingInputs.values) {
              irqIgnored =
                  applyEmulatorInput(
                    result.cpu,
                    input,
                    module: result.module,
                  ) ||
                  irqIgnored;
            }
          } catch (error, stack) {
            _fail(error, stack);
            return;
          }
          _pendingInputs.clear();
          ownsMachine = false;
          final completion = _completion!;
          _completion = null;
          _onFrame = null;
          _onSerial = null;
          completion.complete(
            EmulatorRunResult(
              result.cpu,
              result.stop,
              EmulatorEvents(
                result.events.transmitted,
                result.events.eepromCommitted,
                irqIgnored: irqIgnored,
                baudRates: result.events.baudRates,
              ),
              result.cyclesPerSecond,
              error: result.error,
              nativeSteps: result.nativeSteps,
              module: result.module,
            ),
          );
        }
    }
  }

  void _fail(Object error, [StackTrace? stack]) {
    _failure = error;
    _isolate?.kill(priority: Isolate.immediate);
    ownsMachine = false;
    final completion = _completion;
    _completion = null;
    _onFrame = null;
    _onSerial = null;
    _pendingInputs.clear();
    if (completion != null && !completion.isCompleted) {
      completion.completeError(error, stack);
    }
  }

  @override
  Future<EmulatorRunResult> run(
    H8Cpu cpu, {
    required int targetHz,
    required int screenBase,
    required void Function(EmulatorFrame) onFrame,
    void Function(EmulatorEvents)? onSerial,
    int? stepLimit,
    EmbroideryModule? module,
  }) {
    if (_disposed || _completion != null || _failure != null) {
      throw StateError('Emulator runner is disposed or already running');
    }
    if (targetHz < 0 || (stepLimit != null && stepLimit < 1)) {
      throw ArgumentError('Invalid clock or step limit');
    }
    final completion = _completion = Completer<EmulatorRunResult>();
    _onFrame = onFrame;
    _onSerial = onSerial;
    _pauseRequested = false;
    _inputSequence = 0;
    _pendingInputs.clear();
    final id = ++_runId;
    unawaited(_sendMachine(cpu, id, targetHz, screenBase, stepLimit, module));
    return completion.future;
  }

  Future<void> _sendMachine(
    H8Cpu cpu,
    int id,
    int hz,
    int screen,
    int? limit,
    EmbroideryModule? module,
  ) async {
    try {
      final port = await _start();
      if (_disposed || _completion == null) return;
      // Only model-internal callbacks cross the boundary. Host callbacks can
      // capture widgets, sockets and native handles, which are not sendable.
      final transmit = [for (final channel in cpu.sci) channel.onTransmit];
      final commit = cpu.eeprom?.onCommit;
      try {
        for (final channel in cpu.sci) {
          channel.onTransmit = null;
        }
        cpu.eeprom?.onCommit = null;
        port.send(
          _Start(id, cpu, hz, screen, limit, native, _onSerial != null, module),
        );
      } finally {
        for (var i = 0; i < cpu.sci.length; i++) {
          cpu.sci[i].onTransmit = transmit[i];
        }
        cpu.eeprom?.onCommit = commit;
      }
      ownsMachine = true;
      if (_pauseRequested) port.send(_Pause(id));
    } catch (error, stack) {
      _fail(error, stack);
    }
  }

  @override
  void pause() {
    _pauseRequested = true;
    if (ownsMachine) _ready.future.then((port) => port.send(_Pause(_runId)));
  }

  @override
  void input(EmulatorInput input) {
    if (ownsMachine) {
      final sequence = ++_inputSequence;
      _pendingInputs[sequence] = input;
      final id = _runId;
      _ready.future.then((port) => port.send(_Input(id, sequence, input)));
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _isolate?.kill(priority: Isolate.immediate);
    _fail(StateError('Emulator runner disposed'));
    _messages.close();
    _errors.close();
    _exits.close();
  }
}

class _Start {
  const _Start(
    this.id,
    this.cpu,
    this.hz,
    this.screen,
    this.limit,
    this.native,
    this.serial,
    this.module,
  );
  final int id, hz, screen;
  final H8Cpu cpu;
  final int? limit;
  final bool native;
  final bool serial;
  final EmbroideryModule? module;
}

class _Serial {
  const _Serial(this.id, this.events);
  final int id;
  final EmulatorEvents events;
}

class _SerialAck {
  const _SerialAck(this.id);
  final int id;
}

class _Pause {
  const _Pause(this.id);
  final int id;
}

class _Ack {
  const _Ack(this.id);
  final int id;
}

class _Input {
  const _Input(this.id, this.sequence, this.input);
  final int id, sequence;
  final EmulatorInput input;
}

class _Frame {
  const _Frame(this.id, this.frame, this.lastInput);
  final int id, lastInput;
  final EmulatorFrame frame;
}

class _Stopped {
  const _Stopped(this.id, this.result, this.lastInput);
  final int id, lastInput;
  final EmulatorRunResult result;
}

void _workerMain(SendPort parent) {
  final inbox = ReceivePort();
  final worker = _Worker(parent);
  inbox.listen(worker.receive);
  parent.send(inbox.sendPort);
}

class _Worker {
  _Worker(this.parent);
  final SendPort parent;
  H8Cpu? _cpu;
  NativeCpu? _native;
  EmbroideryModule? _module;
  NativeCpu? _moduleNative;
  int _id = 0, _hz = 0, _screen = 0, _startCycles = 0, _steps = 0;
  int _paceCycles = 0, _paceUs = 0;
  int? _limit;
  int _lastInput = 0;
  bool _first = true, _awaitingFrame = false, _eepromDirty = false;
  bool _moduleFirst = true;
  bool _irqIgnored = false;
  bool _serialUpdates = false, _awaitingSerial = false;
  int _lastFrame = -32000, _lastHeavy = -300000;
  final _wall = Stopwatch();
  List<List<int>> _transmitted = [[], []];
  Timer? _timer;

  void receive(dynamic message) {
    try {
      switch (message) {
        case _Start(
          :final id,
          :final cpu,
          :final hz,
          :final screen,
          :final limit,
          :final native,
          :final serial,
          :final module,
        ):
          if (_cpu != null) throw StateError('Worker already owns a machine');
          _id = id;
          _cpu = cpu;
          _module = module;
          _hz = hz;
          _screen = screen;
          _limit = limit;
          _steps = 0;
          _lastInput = 0;
          _first = true;
          _moduleFirst = true;
          _awaitingFrame = false;
          _serialUpdates = serial;
          _awaitingSerial = false;
          _eepromDirty = false;
          _irqIgnored = false;
          _lastFrame = -32000;
          _lastHeavy = -300000;
          _transmitted = [[], []];
          _startCycles = cpu.cycles;
          _paceCycles = cpu.cycles;
          _paceUs = 0;
          _wall
            ..reset()
            ..start();
          cpu.mem.dirtyPages = {};
          for (var i = 0; i < cpu.sci.length; i++) {
            cpu.sci[i].onTransmit = (byte) => _transmitted[i].add(byte);
          }
          if (module != null) {
            cpu.sci[0].onTransmit = (byte) {
              _transmitted[0].add(byte);
              module.machineToModule++;
              module.cpu.sci[0].receive([byte]);
            };
            module.cpu.sci[0].onTransmit = (byte) {
              module.moduleToMachine++;
              cpu.sci[0].receive([byte]);
            };
          }
          cpu.eeprom?.onCommit = () => _eepromDirty = true;
          if (native && NativeCpu.supported) {
            _native = NativeCpu(cpu);
            if (module != null) _moduleNative = NativeCpu(module.cpu);
          }
          _schedule();
        case _Pause(:final id):
          if (_cpu != null && id == _id) _stop(EmulatorStop.paused);
        case _Ack(:final id):
          if (id == _id) _awaitingFrame = false;
        case _SerialAck(:final id):
          if (id == _id && _cpu != null && _awaitingSerial) {
            _awaitingSerial = false;
            _schedule();
          }
        case _Input(:final id, :final sequence, :final input):
          if (id == _id && _cpu != null) {
            _lastInput = sequence;
            if (input case SetScreenBase(:final address)) {
              _screen = address;
            } else if (input case SetTargetHz(:final hz)) {
              _hz = hz;
              _paceCycles = _cpu!.cycles;
              _paceUs = _wall.elapsedMicroseconds;
            } else {
              _irqIgnored =
                  applyEmulatorInput(_cpu!, input, module: _module) ||
                  _irqIgnored;
            }
          }
      }
    } catch (error, stack) {
      if (_cpu == null) rethrow;
      _stop(EmulatorStop.error, '$error\n$stack');
    }
  }

  void _schedule([int delayMs = 0]) {
    _timer = Timer(Duration(milliseconds: delayMs), _slice);
  }

  void _slice() {
    final cpu = _cpu;
    if (cpu == null || _awaitingSerial) return;
    try {
      // Bound serial buffering too, without dropping bytes if the UI is slow.
      if (_awaitingFrame && _transmitted.any((bytes) => bytes.length >= 4096)) {
        _schedule(1);
        return;
      }
      final until = _wall.elapsedMicroseconds + 2000;
      while (_wall.elapsedMicroseconds < until) {
        if (_hz > 0 &&
            cpu.cycles - _paceCycles >=
                (_wall.elapsedMicroseconds - _paceUs) * _hz ~/ 1000000) {
          _publish();
          _schedule(1);
          return;
        }
        for (var i = 0; i < 64; i++) {
          final module = _module;
          final isModule = module != null && module.skew(cpu) <= 0;
          final side = isModule ? module.cpu : cpu;
          final first = isModule ? _moduleFirst : _first;
          final remaining = _limit == null
              ? 64 - i
              : (_limit! - _steps).clamp(1, 64 - i);
          final accelerator = isModule ? _moduleNative : _native;
          final nativeSteps =
              accelerator?.run(
                remaining,
                cycleBudget: module == null ? null : 128,
              ) ??
              0;
          if (nativeSteps > 0) {
            if (isModule) {
              _moduleFirst = false;
            } else {
              _first = false;
              _steps += nativeSteps;
            }
            module?.recordSkew(cpu);
            i += nativeSteps - 1;
            if (_limit != null && _steps >= _limit!) {
              _stop(EmulatorStop.limit);
              return;
            }
            if (_publishSerial()) return;
            continue;
          }
          if (!first && side.instrBreaks.contains(side.pc)) {
            _stop(EmulatorStop.instructionBreak);
            return;
          }
          side.clearBreakHit();
          if (first && side.conditionHit && !side.halted) {
            side.stepPastCondition();
          } else {
            side.step();
          }
          if (isModule) {
            _moduleFirst = false;
          } else {
            _first = false;
            _steps++;
          }
          module?.recordSkew(cpu);
          if (side.halted && !side.sleeping) {
            _stop(
              EmulatorStop.halted,
              '${isModule ? "Embroidery module" : "Sewing machine"}: '
              '${side.haltReason}',
            );
            return;
          }
          if (side.breakHit || side.conditionHit) {
            _stop(
              side.breakHit ? EmulatorStop.dataBreak : EmulatorStop.condition,
            );
            return;
          }
          if (_limit != null && _steps >= _limit!) {
            _stop(EmulatorStop.limit);
            return;
          }
          if (_publishSerial()) return;
        }
      }
      _publish();
      _schedule();
    } catch (error, stack) {
      _stop(EmulatorStop.error, '$error\n$stack');
    }
  }

  double get _speed => _wall.elapsedMicroseconds == 0
      ? 0
      : (_cpu!.cycles - _startCycles) * 1e6 / _wall.elapsedMicroseconds;

  List<int> get _baudRates => [
    for (final channel in _cpu!.sci) channel.baudAt(11059200).round(),
  ];

  bool _publishSerial() {
    if (!_serialUpdates || _transmitted[1].isEmpty) return false;
    final events = EmulatorEvents(_transmitted, false, baudRates: _baudRates);
    _transmitted = [[], []];
    _awaitingSerial = true;
    parent.send(_Serial(_id, events));
    return true;
  }

  EmulatorEvents _events() {
    final events = EmulatorEvents(
      _transmitted,
      _eepromDirty,
      irqIgnored: _irqIgnored,
      baudRates: _baudRates,
    );
    _transmitted = [[], []];
    _eepromDirty = false;
    _irqIgnored = false;
    return events;
  }

  void _publish() {
    final now = _wall.elapsedMicroseconds;
    if (_awaitingFrame || now - _lastFrame < 32000) return;
    final cpu = _cpu!;
    final heavy = now - _lastHeavy >= 300000;
    final memory = {
      if (heavy)
        for (final page in cpu.mem.dirtyPages!)
          page: cpu.mem.readRange(page << 8, 256),
    };
    if (heavy) {
      cpu.mem.dirtyPages!.clear();
      _lastHeavy = now;
    }
    final eeprom = heavy || _eepromDirty ? cpu.eeprom?.viewCopy() : null;
    parent.send(
      _Frame(
        _id,
        EmulatorFrame(
          state: cpu.saveState(),
          haltReason: cpu.haltReason,
          memory: memory,
          screenBase: _screen,
          screen: _screenBytes(cpu),
          pins: cpu.pinDriven,
          levels: cpu.pinLevel,
          knobs: [
            for (final knob in cpu.keypad?.knobs ?? <PanelKnob>[])
              (knob.phase, knob.pending, knob.angle),
          ],
          motor: switch (cpu.mainMotor) {
            final motor? => (
              phase: motor.phase,
              stitches: motor.stitches,
              demand: motor.demand,
              duty: motor.duty,
            ),
            null => null,
          },
          needle: switch (cpu.needle) {
            final needle? => (code: needle.code, driven: needle.isDriven),
            null => null,
          },
          module: _module == null ? null : ModuleFrame(_module!, cpu),
          events: _events(),
          cyclesPerSecond: _speed,
          heavy: heavy,
          eeprom: eeprom,
          txLogs: heavy ? [for (final s in cpu.sci) s.txLog] : null,
          writes: heavy ? cpu.writeLog : null,
          flashWrites: heavy ? [for (final f in cpu.flash) f.written] : null,
          counters: heavy && cpu.profiling
              ? (cpu.dataAccessCount, cpu.instrExecCount)
              : null,
        ),
        _lastInput,
      ),
    );
    _awaitingFrame = true;
    _lastFrame = now;
  }

  Map<int, Uint8List> _screenBytes(H8Cpu cpu) {
    final ranges = <int, Uint8List>{};
    var offset = 0;
    while (offset < LcdFormat.bytes) {
      final address = (_screen + offset) & 0xFFFFFF;
      final count = (LcdFormat.bytes - offset).clamp(
        0,
        0x10000 - (address & 0xFFFF),
      );
      if (cpu.mem.isAllocated(address)) {
        ranges[address] = cpu.mem.readRange(address, count);
      }
      offset += count;
    }
    return ranges;
  }

  void _stop(EmulatorStop reason, [String? error]) {
    _timer?.cancel();
    final cpu = _cpu!;
    final speed = _speed;
    final nativeSteps =
        (_native?.executedSteps ?? 0) + (_moduleNative?.executedSteps ?? 0);
    _native?.dispose();
    _native = null;
    _moduleNative?.dispose();
    _moduleNative = null;
    _wall.stop();
    cpu.mem.dirtyPages = null;
    for (final channel in cpu.sci) {
      channel.onTransmit = null;
    }
    if (_module case final module?) {
      for (final channel in module.cpu.sci) {
        channel.onTransmit = null;
      }
    }
    cpu.eeprom?.onCommit = null;
    parent.send(
      _Stopped(
        _id,
        EmulatorRunResult(
          cpu,
          reason,
          _events(),
          speed,
          error: error,
          nativeSteps: nativeSteps,
          module: _module,
        ),
        _lastInput,
      ),
    );
    _cpu = null;
    _module = null;
  }
}
