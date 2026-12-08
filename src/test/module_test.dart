import 'dart:typed_data';

import 'package:embroidery_simulator/emulator/embroidery_module.dart';
import 'package:embroidery_simulator/emulator/emulator_runner.dart';
import 'package:embroidery_simulator/emulator/h8300h.dart';
import 'package:embroidery_simulator/emulator/hoop.dart';
import 'package:embroidery_simulator/emulator/sci.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List moduleImage({String version = 'SRMV03.01'}) {
  final bytes = Uint8List(0x1000000);
  bytes.setRange(0, 4, [0, 0, 1, 0]);
  bytes.setRange(0x100, 0x102, [0x40, 0xFE]);
  bytes.setRange(0x200100, 0x200109, version.codeUnits);
  return bytes;
}

H8Cpu loopCpu() {
  final cpu = H8Cpu();
  cpu.mem.writeRange(0, Uint8List.fromList([0, 0, 1, 0]));
  cpu.mem.writeRange(0x100, Uint8List.fromList([0x40, 0xFE]));
  cpu.reset();
  return cpu;
}

void transmit(SciChannel channel, int byte) {
  channel.write(channel.brrAddr, 5);
  channel.write(channel.scrAddr, SciControl.te | SciControl.re);
  channel.write(channel.tdrAddr, byte);
  channel.write(channel.ssrAddr, channel.ssr & ~SciStatus.tdre);
}

void main() {
  test(
    'module cold boot validates images and excludes dumped RAM and cards',
    () {
      final bytes = moduleImage()
        ..[0x20123] = 0xAA
        ..[0x800000] = 0xBB
        ..[0xFFFED6] = 7;
      final firmware = ModuleFirmware(bytes);
      final module = firmware.boot();
      expect(module.cpu.pc, 0x100);
      expect(module.cpu.externalFetchStates, 1);
      expect(module.cpu.mem.peek(0x8000 + 0x100), 0x40);
      expect(module.cpu.mem.peek(0x20123), 0);
      expect(module.cpu.mem.peek(0x800000), 0);
      expect(module.cpu.mem.peek(0xFFFED6), 0);
      expect(module.cpu.externalInputs, isEmpty);
      expect(module.cpu.keypad, isNull);
      expect(module.cpu.eeprom, isNull);
      expect(module.cpu.mainMotor, isNull);
      expect(module.cpu.flash, hasLength(2));
      expect(() => ModuleFirmware(Uint8List(4)), throwsFormatException);
      bytes.setRange(0x200100, 0x200109, 'NMMV03.01'.codeUnits);
      expect(() => ModuleFirmware(bytes), throwsFormatException);
      bytes.setRange(0x200100, 0x200109, 'SRMV03.01'.codeUnits);
      bytes[3] = 1;
      expect(() => ModuleFirmware(bytes), throwsFormatException);
    },
  );

  test('V1 module flash is mirrored without a sewing-machine data device', () {
    final bytes = moduleImage(version: 'SRMV01.48')
      ..[0x200200] = 0x42
      ..[0x300200] = 0x99;
    final module = ModuleFirmware(bytes).boot();
    expect(module.cpu.peekBus(0x300200), 0x42);
    expect(module.cpu.mem.peek(0x500000), 0);
  });

  test('programming module flash updates instruction-fetch aliases', () {
    final module = ModuleFirmware(moduleImage(version: 'SRMV01.48')).boot();
    final cpu = module.cpu;
    cpu.writeB(0x355555, 0xAA);
    cpu.writeB(0x352AAA, 0x55);
    cpu.writeB(0x355555, 0xA0);
    cpu.writeB(0x350123, 0x42);
    cpu.writeB(0x350223, 0xF0);
    expect(cpu.readB(0x250123), 0x42);
    expect(cpu.mem.peek(0x350123), 0x42);
    cpu.writeB(0x15555, 0xAA);
    cpu.writeB(0x12AAA, 0x55);
    cpu.writeB(0x15555, 0xA0);
    cpu.writeB(0x10123, 0x57);
    cpu.writeB(0x10223, 0xF0);
    for (final base in [0, 0x8000, 0x10000, 0x18000]) {
      expect(cpu.mem.peek(base + 0x123), 0x57);
    }
  });

  test('phase ports drive opposite axes, sensors, holds, stops and reset', () {
    final cpu = H8Cpu();
    final hoop = Hoop();
    cpu.attachPortWatcher(hoop);
    cpu.reset();
    cpu.writeB(0xFFFFCD, 0xFC);
    expect(cpu.readB(p8dr) & 3, 0);
    for (var i = 0; i <= 500; i++) {
      cpu.writeB(padr, phaseForward[i & 7]);
      cpu.writeB(pbdr, phaseReverse[(-i) & 7]);
    }
    expect(hoop.x.position, 500);
    expect(hoop.y.position, 500);
    expect(cpu.readB(p8dr) & 3, 3);
    cpu.writeB(padr, 0x0C);
    expect(hoop.x.held, isTrue);
    expect(hoop.x.position, 500);
    final before = (hoop.x.position, hoop.y.position);
    cpu.reset();
    cpu.writeB(padr, phaseForward[3]);
    cpu.writeB(pbdr, phaseReverse[2]);
    expect((hoop.x.position, hoop.y.position), before);
    expect(hoop.trail.length, lessThanOrEqualTo(Hoop.trailLimit));
    hoop.y.position = Hoop.yHomeWindow + 0x5A;
    hoop.code = 5;
    expect(hoop.sensorYClosed, isTrue);
    hoop.code = 0;
    expect(hoop.sensorYClosed, isFalse);
    cpu.detachPortWatcher(hoop);
    expect(cpu.pinDriven[p8dr] ?? 0, 0);
  });

  for (final native in [false, true]) {
    test(
      'late pair preserves SCI1, wire and hoop state; native=$native',
      () async {
        final machine = loopCpu()..cycles = 440000000;
        final moduleCpu = loopCpu()..externalFetchStates = 1;
        final hoop = Hoop();
        moduleCpu.attachPortWatcher(hoop);
        final code = <int>[
          for (var i = 0; i <= 8; i++) ...[
            0xF8,
            phaseForward[i & 7],
            0x38,
            0xD3,
            0xF8,
            phaseReverse[(-i) & 7],
            0x38,
            0xD6,
          ],
          0x40,
          0xFE,
        ];
        moduleCpu.mem.writeRange(0x100, Uint8List.fromList(code));
        final module = EmbroideryModule(moduleCpu, hoop)..connect(machine);
        transmit(machine.sci[0], 0x4D);
        transmit(moduleCpu.sci[0], 0x45);
        transmit(machine.sci[1], 0x52);
        final runner = EmulatorRunner(native: native);
        addTearDown(runner.dispose);
        final sci0 = <int>[], sci1 = <int>[];
        void collect(EmulatorEvents events) {
          sci0.addAll(events.transmitted[0]);
          sci1.addAll(events.transmitted[1]);
        }

        final result = await runner
            .run(
              machine,
              module: module,
              targetHz: 0,
              screenBase: 0x40000,
              stepLimit: 4000,
              onFrame: (frame) => collect(frame.events),
              onSerial: (events) {
                collect(events);
                runner.input(const ReceiveSciBytes(1, [0x42]));
              },
            )
            .timeout(const Duration(seconds: 10));
        collect(result.events);
        expect(result.stop, EmulatorStop.limit, reason: result.error);
        final returned = result.module!;
        expect(result.cpu.sci[0].rdr, 0x45);
        expect(returned.cpu.sci[0].rdr, 0x4D);
        expect(result.cpu.sci[1].rdr, 0x42);
        expect(sci0, [0x4D]);
        expect(sci1, [0x52]);
        expect(returned.cpu.cycles, lessThan(100000));
        expect(returned.worstSkew, lessThan(180));
        expect(returned.hoop.x.position, 8);
        expect(returned.hoop.y.position, 8);
        expect(returned.hoop.x.jumps + returned.hoop.y.jumps, 0);
        expect(result.cpu.mem.hasExternalBacking, isFalse);
        expect(returned.cpu.mem.hasExternalBacking, isFalse);
        if (native) expect(result.nativeSteps, greaterThan(0));
        final resumed = await runner
            .run(
              result.cpu,
              module: returned,
              targetHz: 0,
              screenBase: 0x40000,
              stepLimit: 1000,
              onFrame: (_) {},
            )
            .timeout(const Duration(seconds: 10));
        expect(resumed.stop, EmulatorStop.limit, reason: resumed.error);
        expect(resumed.module!.machineOrigin, 440000000);
        expect(resumed.module!.machineToModule, 1);
        expect(resumed.module!.moduleToMachine, 1);
        expect(resumed.module!.hoop.x.position, 8);
        resumed.module!.disconnect(resumed.cpu);
        expect(resumed.cpu.externalFetchStates, 0);
      },
    );

    test(
      'a halted module stops both CPUs explicitly; native=$native',
      () async {
        final machine = loopCpu();
        final cpu = loopCpu();
        cpu.mem.writeRange(0x100, Uint8List.fromList([0x01, 0xFF]));
        final hoop = Hoop();
        cpu.attachPortWatcher(hoop);
        final module = EmbroideryModule(cpu, hoop)..connect(machine);
        final runner = EmulatorRunner(native: native);
        addTearDown(runner.dispose);
        final result = await runner
            .run(
              machine,
              module: module,
              targetHz: 0,
              screenBase: 0x40000,
              onFrame: (_) {},
            )
            .timeout(const Duration(seconds: 5));
        expect(result.stop, EmulatorStop.halted);
        expect(result.error, startsWith('Embroidery module:'));
        expect(result.cpu.cycles, lessThan(200));
      },
    );
  }
}
