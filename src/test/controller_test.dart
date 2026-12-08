import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_simulator/emulator/flash.dart';
import 'package:embroidery_simulator/emulator/touch_map.dart';
import 'package:embroidery_simulator/state/simulator_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'module_test.dart' show moduleImage;

Future<void> waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for emulator');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory fixture;
  late File image;
  late SimulatorController controller;

  setUp(() async {
    fixture = Directory(
      'test${Platform.pathSeparator}.controller-$pid-${DateTime.now().microsecondsSinceEpoch}',
    );
    await fixture.create(recursive: true);
    final bytes = Uint8List(flashImageSize());
    bytes.setRange(0, 4, [0, 0, 1, 0]);
    bytes.setRange(0x100, 0x102, [0x40, 0xFE]); // BRA to itself.
    final coefficients = ByteData(16)
      ..setFloat32(0, -1.4, Endian.big)
      ..setFloat32(4, -1, Endian.big)
      ..setFloat32(8, 340, Endian.big)
      ..setFloat32(12, 240, Endian.big);
    bytes.setRange(0x287FA0, 0x287FB0, coefficients.buffer.asUint8List());
    image = File('${fixture.path}${Platform.pathSeparator}firmware.bin');
    await image.writeAsBytes(bytes);
    controller = SimulatorController(
      stateDirectory: fixture.path,
      native: false,
      targetHz: 0,
    );
  });

  tearDown(() async {
    await controller.shutdown();
    controller.dispose();
    await fixture.delete(recursive: true);
  });

  Future<int> unusedPort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  Future<void> expectNotListening(int port) async {
    await expectLater(
      Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 300),
      ),
      throwsA(isA<SocketException>()),
    );
  }

  Future<(Socket, Future<void>)> connect(int port) async {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    final closed = Completer<void>();
    socket.listen(
      (_) {},
      onDone: () {
        if (!closed.isCompleted) closed.complete();
      },
      onError: (Object error) {
        if (!closed.isCompleted) closed.complete();
      },
    );
    return (socket, closed.future);
  }

  test(
    'module launch, pause, restart and disconnect preserve the sewing session',
    () async {
      final moduleFile = File(
        '${fixture.path}${Platform.pathSeparator}module.bin',
      );
      final bytes = moduleImage();
      await moduleFile.writeAsBytes(bytes);
      final compact = await image.readAsBytes();
      compact.setRange(0x8100, 0x8109, 'NMMV03.01'.codeUnits);
      await image.writeAsBytes(compact);
      await controller.loadImage(image.path);
      await controller.selectModuleImage(moduleFile.path);
      expect(controller.moduleVersionMismatch, isFalse);
      await controller.launchModule();
      expect(controller.moduleAttached, isFalse);
      expect(controller.moduleError, contains('Power on'));
      expect(controller.status, MachineStatus.ready);
      await controller.powerOn();
      await waitFor(() => controller.cpu!.cycles > 1000000);
      final before = controller.cpu!.cycles;
      await controller.launchModule();
      await waitFor(() => (controller.moduleFrame?.cycles ?? 0) > 1000);
      expect(controller.error, isNull);
      expect(controller.moduleError, isNull);
      expect(controller.cpu!.cycles, greaterThanOrEqualTo(before));
      expect(controller.moduleFrame!.cycles, lessThan(controller.cpu!.cycles));
      expect(controller.moduleFrame!.worstSkew, lessThan(180));
      controller.setModuleHoop(3);
      await controller.pause();
      final machineCycles = controller.cpu!.cycles;
      final moduleCycles = controller.moduleFrame!.cycles;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(controller.cpu!.cycles, machineCycles);
      expect(controller.moduleFrame!.cycles, moduleCycles);
      await controller.restartModule();
      expect(controller.running, isFalse);
      expect(controller.moduleFrame!.cycles, 0);
      expect(controller.hoopCode, 3);
      expect(controller.cpu!.cycles, machineCycles);
      await controller.resume();
      await waitFor(() => controller.moduleFrame!.cycles > 1000);
      await controller.stopModule();
      expect(controller.running, isTrue);
      expect(controller.moduleAttached, isFalse);
      expect(controller.cpu!.externalFetchStates, 0);
      await controller.launchModule();
      await controller.reset();
      expect(controller.running, isTrue);
      expect(controller.moduleAttached, isFalse);
      expect(controller.moduleImagePath, moduleFile.absolute.path);
      await controller.launchModule();
      await controller.powerOff();
      expect(controller.moduleAttached, isFalse);
      await controller.powerOn();
      expect(controller.moduleAttached, isFalse);
      expect(await moduleFile.readAsBytes(), bytes);
    },
  );

  test('invalid module selection does not disturb machine or TCP', () async {
    final port = await unusedPort();
    await controller.configureTcp(enabled: true, port: port);
    await controller.loadImage(image.path);
    await controller.powerOn();
    final client = await connect(port);
    addTearDown(client.$1.destroy);
    final bad = File('${fixture.path}${Platform.pathSeparator}bad-module.bin');
    await bad.writeAsBytes([1, 2]);
    await controller.selectModuleImage(bad.path);
    expect(controller.moduleError, contains('2 bytes'));
    expect(controller.running, isTrue);
    expect(controller.error, isNull);
    expect(controller.tcpListening, isTrue);
    expect(controller.tcpClient, isNotNull);
    await controller.powerOff();
    await client.$2;
  });

  test(
    'TCP follows power, pause, port changes, image replacement and shutdown',
    () async {
      final port = await unusedPort();
      await controller.configureTcp(enabled: true, port: port);
      expect(controller.tcpListening, isFalse);
      await expectNotListening(port);
      await controller.loadImage(image.path);
      await expectNotListening(port);
      await controller.powerOn();
      expect(controller.error, isNull);
      expect(controller.tcpError, isNull);
      expect(controller.tcpListening, isTrue);
      var client = await connect(port);
      await controller.pause();
      expect(controller.powered, isTrue);
      expect(controller.tcpListening, isTrue);
      await controller.resume();
      // Interrupt a command waiting for the firmware's first echo.
      client.$1.add('READ0000000100000006000000'.codeUnits);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await controller.powerOff().timeout(const Duration(seconds: 2));
      await client.$2.timeout(const Duration(seconds: 2));
      await expectNotListening(port);
      await controller.powerOn();
      expect(controller.tcpListening, isTrue);
      client = await connect(port);
      final nextPort = await unusedPort();
      await controller.configureTcp(enabled: true, port: nextPort);
      await client.$2.timeout(const Duration(seconds: 2));
      await expectNotListening(port);
      expect(controller.tcpListening, isTrue);
      client = await connect(nextPort);
      await controller.reset();
      await client.$2.timeout(const Duration(seconds: 2));
      expect(controller.tcpListening, isTrue);
      client = await connect(nextPort);
      await controller.loadImage(image.path);
      await client.$2.timeout(const Duration(seconds: 2));
      await expectNotListening(nextPort);
      await controller.powerOn();
      await controller.configureTcp(enabled: false, port: nextPort);
      await expectNotListening(nextPort);
      expect(controller.running, isTrue);
      await controller.configureTcp(enabled: true, port: nextPort);
      client = await connect(nextPort);
      await controller.shutdown();
      await client.$2.timeout(const Duration(seconds: 2));
      await expectNotListening(nextPort);
    },
  );

  test('TCP bind failure is explicit without stopping the machine', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(occupied.close);
    await controller.configureTcp(enabled: true, port: occupied.port);
    await controller.loadImage(image.path);
    await controller.powerOn();
    expect(controller.running, isTrue);
    expect(controller.error, isNull);
    expect(controller.tcpListening, isFalse);
    expect(controller.tcpError, isNotEmpty);
    await controller.configureTcp(enabled: false, port: occupied.port);
    expect(controller.tcpError, isNull);
    expect(controller.running, isTrue);
    await expectLater(
      controller.configureTcp(enabled: true, port: 65536),
      throwsRangeError,
    );
    expect(controller.tcpEnabled, isFalse);
  });

  test('synchronous disposal closes the TCP listener', () async {
    final port = await unusedPort();
    await controller.configureTcp(enabled: true, port: port);
    await controller.loadImage(image.path);
    await controller.powerOn();
    final client = await connect(port);
    controller.dispose();
    await client.$2.timeout(const Duration(seconds: 2));
    await expectNotListening(port);
  });

  test(
    'rejects unsupported and truncated images with complete errors',
    () async {
      expect(controller.status, MachineStatus.empty);
      for (final length in [0, 4, 0x208000, 0x308001, 0x600000]) {
        final invalid = File('${fixture.path}${Platform.pathSeparator}bad.bin');
        await invalid.writeAsBytes(Uint8List(length));
        await controller.loadImage(invalid.path);
        expect(controller.status, MachineStatus.error);
        expect(controller.error, contains('$length bytes'));
        expect(controller.error, contains('simulator_controller.dart'));
        expect(controller.hasImage, isFalse);
        expect(controller.busy, isFalse);
      }
      await controller.loadImage(
        '${fixture.path}${Platform.pathSeparator}missing',
      );
      expect(controller.error, contains('Exception'));
    },
  );

  test(
    'load is ready, cold boot ignores dumped RAM and attaches devices',
    () async {
      final compact = await image.readAsBytes();
      final full = Uint8List(0x1000000);
      for (final region in artista180Flash) {
        final offset = flashImageOffset(region, false);
        full.setRange(
          region.base,
          region.end,
          compact.sublist(offset, offset + region.size),
        );
      }
      full[0x40000] = 0xAA;
      full[0x110000] = 0xBB;
      await image.writeAsBytes(full);
      await controller.loadImage(image.path);
      expect(controller.status, MachineStatus.ready, reason: controller.error);
      expect(controller.powered, isFalse);
      expect(controller.cpu!.cycles, 0);
      expect(controller.cpu!.pc, 0x100);
      expect(controller.cpu!.mem.peek(0x40000), 0);
      expect(controller.cpu!.mem.peek(0x110000), 0);
      expect(controller.cpu!.flash.length, 3);
      expect(controller.cpu!.keypad, isNotNull);
      expect(controller.cpu!.needle, isNotNull);
      expect(controller.cpu!.mainMotor, isNotNull);
      expect(controller.cpu!.footControl!.isReleased, isTrue);
      expect(controller.cpu!.presserFoot!.isRaised, isTrue);
      expect(controller.cpu!.bobbinWinder!.isOff, isTrue);
      expect(controller.enableEeprom, isTrue);
      expect(controller.cpu!.eeprom, isNotNull);
      expect(controller.screenBase, 0x40000);
    },
  );

  test('calibrated touch drives both ADC pairs, clamps and releases', () async {
    await controller.loadImage(image.path);
    final cpu = controller.cpu!;
    final ranges = readFirmwareTouchRanges(cpu.peekBus)!;
    expect(controller.calibrationDescription, contains('Firmware'));
    controller.touch(-4, 3);
    expect(cpu.adc.inputs[1] >> 2, ranges.xMin);
    expect(cpu.adc.inputs[5], cpu.adc.inputs[1]);
    expect(cpu.adc.inputs[0] >> 2, ranges.yMax);
    expect(cpu.adc.inputs[4], cpu.adc.inputs[0]);
    controller.touch(double.nan, double.infinity);
    expect(cpu.adc.inputs[1] >> 2, ranges.xMin);
    controller.releaseTouch();
    expect(
      [
        for (final i in [0, 1, 4, 5]) cpu.adc.inputs[i],
      ],
      [0, 0, 0, 0],
    );
    expect(readFirmwareTouchRanges((_) => 0xFF), isNull);
    expect(readFirmwareTouchRanges((_) => 0), isNull);
    final bytes = await image.readAsBytes();
    bytes.fillRange(0x287FA0, 0x287FB0, 0);
    await image.writeAsBytes(bytes);
    await controller.loadImage(image.path);
    expect(controller.calibrationDescription, contains('Default'));
    controller.touch(1, 0.5);
    expect(controller.cpu!.adc.inputs[5] >> 2, 240);
    expect(controller.cpu!.adc.inputs[4] >> 2, 120);
  });

  test(
    'shutdown surfaces persistence failure without consulting stale errors',
    () async {
      controller.dispose();
      controller = SimulatorController(
        stateDirectory: image.path,
        enableEeprom: true,
        native: false,
      );
      await controller.loadImage(image.path);
      expect(controller.status, MachineStatus.ready, reason: controller.error);
      await expectLater(
        controller.shutdown(),
        throwsA(isA<FileSystemException>()),
      );
      expect(controller.status, MachineStatus.error);
      expect(controller.error, contains('Exception'));
    },
  );

  test(
    'native isolate lifecycle acknowledges pause and clears held inputs',
    () async {
      controller.dispose();
      controller = SimulatorController(
        stateDirectory: fixture.path,
        targetHz: 0,
      );
      await controller.loadImage(image.path);
      await controller.powerOn();
      await waitFor(
        () => controller.cpu!.cycles > 0 || controller.error != null,
      );
      expect(
        controller.status,
        MachineStatus.running,
        reason: controller.error,
      );
      final revision = controller.frameRevision;
      controller.pressKey(Keypad.panelKeys.first, true);
      controller.setPedal(PedalZone.slow);
      controller.touch(0.5, 0.5);
      await controller.pause();
      expect(controller.status, MachineStatus.paused, reason: controller.error);
      expect(controller.powered, isTrue);
      expect(controller.cpu!.keypad!.down, isEmpty);
      expect(controller.cpu!.footControl!.zone, PedalZone.released);
      expect(controller.cpu!.adc.inputs[5], 0);
      final cycles = controller.cpu!.cycles;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.cpu!.cycles, cycles);
      expect(controller.frameRevision, greaterThan(revision));
      await controller.resume();
      controller.setFootLowered(true);
      controller.setWinderEngaged(true);
      await controller.reset();
      expect(controller.running, isTrue);
      expect(controller.footLowered, isFalse);
      expect(controller.winderEngaged, isFalse);
      await controller.powerOff();
      expect(
        controller.status,
        MachineStatus.stopped,
        reason: controller.error,
      );
      expect(controller.powered, isFalse);
      await controller.powerOn();
      await controller.shutdown();
      expect(controller.status, MachineStatus.stopped);
    },
  );

  test(
    'separate EEPROM survives reset without writing original image',
    () async {
      controller.dispose();
      controller = SimulatorController(
        stateDirectory: fixture.path,
        enableEeprom: true,
        native: false,
      );
      final original = await image.readAsBytes();
      await controller.loadImage(image.path);
      controller.cpu!.eeprom!.data[12] = 0x42;
      controller.turnKnob(-1, 3);
      controller.turnKnob(3, 3);
      final initialPhase = controller.motorPhase;
      controller.turnHandwheel();
      expect(controller.motorPhase, (initialPhase + 1) % 8);
      await controller.reset();
      expect(controller.status, MachineStatus.ready, reason: controller.error);
      expect(controller.cpu!.eeprom!.data[12], 0x42);
      expect(controller.motorPhase, initialPhase);
      expect(await image.readAsBytes(), original);
      expect(
        fixture.listSync().whereType<File>().where(
          (file) => file.path.endsWith('.json'),
        ),
        hasLength(1),
      );
    },
  );

  test(
    'execution errors are visible and disposal is safe during startup',
    () async {
      await controller.loadImage(image.path);
      await controller.powerOn();
      await controller.pause();
      controller.cpu!.mem.poke(0x100, 0x01);
      controller.cpu!.mem.poke(0x101, 0xFF);
      await controller.resume();
      await waitFor(() => controller.status == MachineStatus.error);
      expect(controller.error, isNotEmpty);
      expect(controller.powered, isTrue);
      await controller.reset();
      expect(controller.error, isNull);
      await controller.powerOff();
      final starting = controller.powerOn();
      controller.dispose();
      await starting;
      await controller.shutdown();
      controller.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 30));
    },
  );
}
