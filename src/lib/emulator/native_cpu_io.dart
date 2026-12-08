import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'h8300h.dart';
import 'keypad.dart';
import 'native_cpu.dart';

const _assetId = 'package:embroidery_simulator/emulator/native_cpu_io.dart';

bool get nativeSupported =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

@Native<Pointer<Uint32> Function()>(symbol: 'h8_create', assetId: _assetId)
external Pointer<Uint32> _create();
@Native<Void Function(Pointer<Uint32>)>(symbol: 'h8_destroy', assetId: _assetId)
external void _destroy(Pointer<Uint32> cpu);
@Native<Pointer<Uint8> Function(Pointer<Uint32>)>(
  symbol: 'h8_memory',
  assetId: _assetId,
)
external Pointer<Uint8> _memory(Pointer<Uint32> cpu);
@Native<Pointer<Uint8> Function(Pointer<Uint32>)>(
  symbol: 'h8_banks',
  assetId: _assetId,
)
external Pointer<Uint8> _banks(Pointer<Uint32> cpu);
@Native<Pointer<Uint32> Function(Pointer<Uint32>)>(
  symbol: 'h8_dirty',
  assetId: _assetId,
)
external Pointer<Uint32> _dirtyPages(Pointer<Uint32> cpu);
@Native<Uint32 Function(Pointer<Uint32>, Uint32, Uint32, Uint32, Uint32)>(
  symbol: 'h8_run',
  assetId: _assetId,
  isLeaf: true,
)
external int _run(
  Pointer<Uint32> cpu,
  int limit,
  int cycleBudget,
  int fetchExtra,
  int dataExtra,
);

class PlatformNativeCpu implements NativeCpu, Finalizable {
  PlatformNativeCpu(this.cpu) {
    if (!nativeSupported) {
      throw UnsupportedError('Native CPU acceleration requires desktop Dart');
    }
    if (cpu.mem.hasExternalBacking) {
      throw StateError('Machine already has a native execution session');
    }
    _pointer = _create();
    if (_pointer == nullptr) throw StateError('Native CPU allocation failed');
    _finalizer.attach(
      this,
      _pointer.cast(),
      detach: this,
      externalSize: 1 << 24,
    );
    _state = _pointer.asTypedList(14);
    _memoryPointer = _memory(_pointer);
    _bankFlags = _banks(_pointer).asTypedList(256)..fillRange(0, 256, 6);
    _dirty = _dirtyPages(_pointer).asTypedList(8193);
    for (final device in cpu.flash) {
      _block(device.base, device.decodes);
    }
    for (final input in cpu.externalInputs) {
      _block(input.base, input.size);
    }
    final keypad = cpu.keypad;
    if (keypad != null) {
      _block(Keypad.latchBase, Keypad.latchSize);
    }
    final eeprom = cpu.eeprom;
    if (eeprom != null) {
      for (final address in [eeprom.drAddr, eeprom.ddrAddr]) {
        if (address < 0xFFFF10) _block(address, 1);
      }
    }
    cpu.mem.attachBacking(
      (bank) {
        final bytes = (_memoryPointer + (bank << 16)).asTypedList(65536);
        bytes.fillRange(0, 65536, 0);
        _bankFlags[bank] |= 1;
        return bytes;
      },
      () {
        for (var bank = 0; bank < 256; bank++) {
          _bankFlags[bank] &= ~1;
        }
      },
    );
  }

  final H8Cpu cpu;
  late final Pointer<Uint32> _pointer;
  late final Uint32List _state;
  late final Pointer<Uint8> _memoryPointer;
  late final Uint8List _bankFlags;
  late final Uint32List _dirty;
  static final _finalizer = NativeFinalizer(
    Native.addressOf<NativeFunction<Void Function(Pointer<Uint32>)>>(
      _destroy,
    ).cast(),
  );
  bool _disposed = false;
  final Set<int> _shortBlocks = {};
  @override
  int executedSteps = 0;

  void _block(int address, int size) {
    for (var bank = address >> 16; bank <= (address + size - 1) >> 16; bank++) {
      _bankFlags[bank] = 0;
    }
  }

  @override
  int run(int maxSteps, {int? cycleBudget}) {
    if (_disposed) throw StateError('Native execution session disposed');
    RangeError.checkValueInInterval(maxSteps, 1, 4096, 'maxSteps');
    if (maxSteps > 1 && _shortBlocks.contains(cpu.pc)) return 0;
    if (cpu.halted ||
        cpu.profiling ||
        cpu.undo != null ||
        cpu.writeWatches.isNotEmpty ||
        cpu.mem.undoLog != null ||
        cpu.stopWhen != null ||
        cpu.instrBreaks.isNotEmpty ||
        cpu.dataBreaks.isNotEmpty ||
        cpu.breakHit ||
        cpu.conditionHit ||
        cpu.dmac.anyEnabled) {
      return 0;
    }
    // A turning shaft needs the interpreter's per-instruction tick order.
    // MMIO barriers ensure changes to its PWM cannot occur inside a batch.
    final motor = cpu.mainMotor;
    if (motor != null && motor.readRunning?.call() == true) {
      final period = motor.readPeriod?.call() ?? 0;
      final mark = motor.readMark?.call() ?? 0;
      if (period > 0 && mark < period) return 0;
    }
    if ((cpu.ccr & H8Flag.i) == 0 &&
        (cpu.sci.any((s) => s.pendingVector() != null) ||
            cpu.itu.pendingVector() != null ||
            cpu.adc.pendingVector() != null)) {
      return 0;
    }
    var budget = cycleBudget ?? 0x7FFFFFFF;
    for (final deadline in [
      for (final s in cpu.sci) s.nextEventCycle,
      cpu.adc.nextEventCycle,
      cpu.itu.nextEventCycle,
    ]) {
      if (deadline != null && deadline - cpu.cycles < budget) {
        budget = deadline - cpu.cycles;
      }
    }
    if (budget <= 0) return 0;
    _state.setRange(0, 8, cpu.er);
    _state[8] = cpu.pc;
    _state[9] = cpu.ccr;
    final steps = _run(
      _pointer,
      maxSteps,
      budget,
      cpu.externalFetchStates,
      cpu.externalDataStates,
    );
    // Tier short/device-heavy paths back to Dart for this session. This is
    // only a performance hint: modified code still executes through Dart.
    if (maxSteps >= 4 &&
        steps < 4 &&
        _state[12] == 0 &&
        _state[10] < budget &&
        _shortBlocks.length < 8192) {
      _shortBlocks.add(cpu.pc);
    }
    if (steps == 0) return 0;
    // Peripherals see the start of the final instruction, not its end.
    // No device event can occur inside this batch.
    final lastStart = cpu.cycles + _state[10] - _state[11];
    for (final s in cpu.sci) {
      if (s.active) s.tick(lastStart);
    }
    cpu.itu.tick(lastStart);
    if (cpu.adc.running) cpu.adc.tick(lastStart);
    motor?.tick(lastStart);
    final dirtyPages = cpu.mem.dirtyPages;
    if (dirtyPages != null) {
      for (var i = 1; i <= _dirty[0]; i++) {
        dirtyPages.add(_dirty[i]);
      }
    }
    cpu.completeNativeBatch(
      _state,
      _state[8],
      _state[9],
      _state[10],
      _state[13],
    );
    executedSteps += steps;
    return steps;
  }

  @override
  void dispose() {
    if (_disposed) return;
    cpu.mem.detachBacking();
    _disposed = true;
    _finalizer.detach(this);
    _destroy(_pointer);
  }
}
