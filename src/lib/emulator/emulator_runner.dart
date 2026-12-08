import 'dart:typed_data';

import 'bobbin_winder.dart';
import 'embroidery_module.dart';
import 'emulator_worker_stub.dart'
    if (dart.library.io) 'emulator_worker_io.dart'
    as platform;
import 'flash.dart';
import 'foot_control.dart';
import 'h8300h.dart';
import 'i2c_eeprom.dart';
import 'keypad.dart';
import 'needle.dart';
import 'presser_foot.dart';
import 'sparse_memory.dart';

/// The UI owns the paused machine; the worker exclusively executes it in Run.
abstract class EmulatorRunner {
  factory EmulatorRunner({bool native}) = platform.PlatformEmulatorRunner;

  static const supported = platform.workerSupported;
  bool get ownsMachine;

  Future<EmulatorRunResult> run(
    H8Cpu cpu, {
    required int targetHz,
    required int screenBase,
    required void Function(EmulatorFrame) onFrame,
    void Function(EmulatorEvents)? onSerial,
    int? stepLimit,
    EmbroideryModule? module,
  });

  void pause();
  void input(EmulatorInput input);
  void dispose();
}

enum EmulatorStop {
  paused,
  instructionBreak,
  dataBreak,
  condition,
  halted,
  limit,
  error,
}

class EmulatorEvents {
  const EmulatorEvents(
    this.transmitted,
    this.eepromCommitted, {
    this.irqIgnored = false,
    this.baudRates,
  });

  final List<List<int>> transmitted;
  final bool eepromCommitted;
  final bool irqIgnored;
  final List<int>? baudRates;
}

class EmulatorRunResult {
  const EmulatorRunResult(
    this.cpu,
    this.stop,
    this.events,
    this.cyclesPerSecond, {
    this.error,
    this.nativeSteps = 0,
    this.module,
  });

  final H8Cpu cpu;
  final EmulatorStop stop;
  final EmulatorEvents events;
  final double cyclesPerSecond;
  final String? error;
  final int nativeSteps;
  final EmbroideryModule? module;
}

/// Detached display data. At most one ordinary frame is awaiting acknowledgement.
class EmulatorFrame {
  const EmulatorFrame({
    required this.state,
    required this.haltReason,
    required this.memory,
    required this.screenBase,
    required this.screen,
    required this.pins,
    required this.levels,
    required this.knobs,
    required this.events,
    required this.cyclesPerSecond,
    required this.heavy,
    this.eeprom,
    this.txLogs,
    this.writes,
    this.flashWrites,
    this.counters,
    this.motor,
    this.needle,
    this.module,
  });

  final List<int> state;
  final String haltReason;
  final Map<int, Uint8List> memory;
  final int screenBase;
  final Map<int, Uint8List> screen;
  final Map<int, int> pins, levels;
  final List<(int, int, double)> knobs;
  final EmulatorEvents events;
  final double cyclesPerSecond;
  final bool heavy;
  final I2cEeprom? eeprom;
  final List<List<int>>? txLogs;
  final List<WriteRecord>? writes;
  final List<Map<int, FlashBankWrites>>? flashWrites;
  final (SparseCounters, SparseCounters)? counters;
  final ({int phase, int stitches, int demand, double duty})? motor;
  final ({int code, bool driven})? needle;
  final ModuleFrame? module;

  void applyTo(H8Cpu mirror) {
    mirror.restoreState(state);
    mirror.clearBreakHit();
    mirror.conditionHit = false;
    mirror.haltReason = haltReason;
    for (final entry in memory.entries) {
      mirror.mem.writeRange(entry.key << 8, entry.value);
    }
    for (final entry in screen.entries) {
      mirror.mem.writeRange(entry.key, entry.value);
    }
    mirror.pinDriven
      ..clear()
      ..addAll(pins);
    mirror.pinLevel
      ..clear()
      ..addAll(levels);
    final panel = mirror.keypad;
    if (panel != null) {
      for (var i = 0; i < knobs.length; i++) {
        panel.knobs[i]
          ..phase = knobs[i].$1
          ..pending = knobs[i].$2
          ..angle = knobs[i].$3;
      }
    }
    if (txLogs case final logs?) {
      for (var i = 0; i < logs.length; i++) {
        mirror.sci[i].txLog
          ..clear()
          ..addAll(logs[i]);
      }
    }
    if (writes case final log?) {
      mirror.writeLog
        ..clear()
        ..addAll(log);
    }
    if (flashWrites case final logs?) {
      for (var i = 0; i < logs.length; i++) {
        mirror.flash[i].written
          ..clear()
          ..addAll(logs[i]);
      }
    }
    if (counters case final counts?) {
      mirror.dataAccessCount.replaceWith(counts.$1);
      mirror.instrExecCount.replaceWith(counts.$2);
    }
    if (motor case final state?) {
      final model = mirror.mainMotor!;
      model
        ..phase = state.phase
        ..stitches = state.stitches
        ..demand = state.demand
        ..duty = state.duty;
    }
    if (needle case final state?) {
      final model = mirror.needle!;
      if (state.driven) {
        model.drive(state.code);
      } else {
        model.letGo();
      }
    }
  }
}

sealed class EmulatorInput {
  const EmulatorInput();
}

class SetAnalogInput extends EmulatorInput {
  const SetAnalogInput(this.channel, this.value);
  final int channel, value;
}

class SetPanelKeys extends EmulatorInput {
  const SetPanelKeys(this.down, this.latched);
  final Set<int> down, latched;
}

class TurnPanelKnob extends EmulatorInput {
  const TurnPanelKnob(this.index, this.detents);
  final int index, detents;
}

class SetInputPin extends EmulatorInput {
  const SetInputPin(this.address, this.bit, this.high);
  final int address, bit;
  final bool? high;
}

class SetExternalInput extends EmulatorInput {
  const SetExternalInput(this.base, this.value);
  final int base;
  final int? value;
}

class ReceiveSciBytes extends EmulatorInput {
  const ReceiveSciBytes(this.channel, this.bytes);
  final int channel;
  final List<int> bytes;
}

class RaiseInterrupt extends EmulatorInput {
  const RaiseInterrupt({required this.nmi});
  final bool nmi;
}

class SetScreenBase extends EmulatorInput {
  const SetScreenBase(this.address);
  final int address;
}

class SetTargetHz extends EmulatorInput {
  const SetTargetHz(this.hz);
  final int hz;
}

class SetNeedlePosition extends EmulatorInput {
  const SetNeedlePosition(this.position);
  final NeedlePosition position;
}

class SetPresserFootPosition extends EmulatorInput {
  const SetPresserFootPosition(this.position);
  final FootPosition position;
}

class SetBobbinWinderPosition extends EmulatorInput {
  const SetBobbinWinderPosition(this.position);
  final WinderPosition position;
}

class SetFootControl extends EmulatorInput {
  const SetFootControl(this.zone, this.pluggedIn);
  final PedalZone zone;
  final bool pluggedIn;
}

class AdvanceHandwheel extends EmulatorInput {
  const AdvanceHandwheel();
}

class SetModuleHoop extends EmulatorInput {
  const SetModuleHoop(this.code);
  final int code;
}

class ClearModuleTrail extends EmulatorInput {
  const ClearModuleTrail();
}

/// Returns whether IRQ0 was masked. Also used for inputs crossing a stop
/// acknowledgement, so a last key release or serial packet cannot be lost.
bool applyEmulatorInput(
  H8Cpu cpu,
  EmulatorInput input, {
  EmbroideryModule? module,
}) {
  switch (input) {
    case SetAnalogInput(:final channel, :final value):
      cpu.adc.setInput8(channel, value);
    case SetPanelKeys(:final down, :final latched):
      final panel = cpu.keypad!;
      for (final key in Keypad.panelKeys) {
        if (panel.isDown(key.code) != down.contains(key.code)) {
          panel.setDown(key, down.contains(key.code));
        }
      }
      panel.latched
        ..clear()
        ..addAll(latched);
    case TurnPanelKnob(:final index, :final detents):
      final panel = cpu.keypad!;
      panel.turn(panel.knobs[index], detents);
    case SetInputPin(:final address, :final bit, :final high):
      if (high == null) {
        cpu.releasePin(address, bit);
      } else {
        cpu.setPin(address, bit, high);
      }
    case SetExternalInput(:final base, :final value):
      cpu.externalInputs.firstWhere((e) => e.base == base).value = value;
    case ReceiveSciBytes(:final channel, :final bytes):
      cpu.sci[channel].receive(bytes);
    case RaiseInterrupt(:final nmi):
      if (nmi) {
        cpu.nmi();
      } else {
        return !cpu.irq();
      }
    case SetScreenBase() || SetTargetHz():
      break;
    case SetNeedlePosition(:final position):
      cpu.needle!.position = position;
    case SetPresserFootPosition(:final position):
      cpu.presserFoot!.position = position;
    case SetBobbinWinderPosition(:final position):
      cpu.bobbinWinder!.position = position;
    case SetFootControl(:final zone, :final pluggedIn):
      cpu.footControl!
        ..zone = zone
        ..pluggedIn = pluggedIn;
    case AdvanceHandwheel():
      final motor = cpu.mainMotor!;
      motor.phase = (motor.phase + 1) % motor.phaseOrder.length;
      if (motor.phase == 0) motor.stitches++;
      motor.apply();
    case SetModuleHoop(:final code):
      if (module == null) throw StateError('No embroidery module is attached.');
      module.hoop.code = code;
    case ClearModuleTrail():
      if (module == null) throw StateError('No embroidery module is attached.');
      module.hoop.trail.clear();
  }
  return false;
}
