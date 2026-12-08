import 'dart:convert';
import 'dart:io';

import 'package:embroidery_simulator/state/simulator_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/tcp_client.dart';

void main() {
  const definedMachine = String.fromEnvironment('FIRMWARE_TEST_IMAGE');
  const definedModule = String.fromEnvironment('MODULE_TEST_IMAGE');
  final machinePath = definedMachine.isNotEmpty
      ? definedMachine
      : Platform.environment['FIRMWARE_TEST_IMAGE'];
  final modulePath = definedModule.isNotEmpty
      ? definedModule
      : Platform.environment['MODULE_TEST_IMAGE'];

  test(
    'V3 firmware late-attaches, identifies the hoop and positions a design',
    () async {
      final machineSource = File(machinePath!);
      final moduleSource = File(modulePath!);
      final machineBytes = await machineSource.readAsBytes();
      final moduleBytes = await moduleSource.readAsBytes();
      expect(
        ascii.decode(machineBytes.sublist(0x200100, 0x200109)),
        'NMMV03.01',
        reason: 'This LCD workflow requires the matching V3.01 pair.',
      );
      expect(
        ascii.decode(moduleBytes.sublist(0x200100, 0x200109)),
        'SRMV03.01',
      );
      final controller = SimulatorController(targetHz: 0);
      TcpTestClient? client;
      addTearDown(() async {
        await client?.dispose();
        await controller.shutdown();
        controller.dispose();
        expect(await machineSource.readAsBytes(), machineBytes);
        expect(await moduleSource.readAsBytes(), moduleBytes);
      });

      Future<void> advance(int seconds) async {
        final target = controller.cpu!.cycles + 11059200 * seconds;
        final deadline = DateTime.now().add(const Duration(seconds: 90));
        while (controller.cpu!.cycles < target) {
          expect(controller.error, isNull);
          expect(controller.moduleError, isNull);
          expect(controller.tcpError, isNull);
          if (DateTime.now().isAfter(deadline)) {
            fail(
              'Firmware timed out: machine PC='
              '${controller.cpu!.pc.toRadixString(16)}, '
              'module PC=${controller.moduleFrame?.pc.toRadixString(16)}, '
              'cycles=${controller.cpu!.cycles}, target=$target',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }

      Future<void> tap(int x, int y, {int settle = 8}) async {
        controller.touch(x / 320, y / 240);
        await advance(1);
        controller.releaseTouch();
        await advance(settle);
      }

      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = reservation.port;
      await reservation.close();
      await controller.configureTcp(enabled: true, port: port);
      await controller.loadImage(machinePath);
      await controller.powerOn();
      await advance(40);
      expect(controller.moduleAttached, isFalse);
      final beforeAttach = controller.cpu!.cycles;
      await controller.selectModuleImage(modulePath);
      expect(controller.moduleVersionMismatch, isFalse);
      await controller.launchModule();
      await advance(40);
      expect(controller.cpu!.cycles, greaterThan(beforeAttach));
      expect(controller.moduleFrame!.cycles, lessThan(controller.cpu!.cycles));
      expect(controller.moduleFrame!.machineToModule, greaterThan(0));
      expect(controller.moduleFrame!.moduleToMachine, greaterThan(0));

      // Select the built-in designs, then frame #8 through the actual LCD.
      await tap(50, 140);
      await tap(120, 200, settle: 10);
      expect(controller.moduleFrame!.measuredHoop, 5);
      expect(controller.moduleFrame!.xSteps, greaterThan(500));
      expect(controller.moduleFrame!.ySteps, greaterThan(500));
      expect(controller.moduleFrame!.trail.length, greaterThan(10));
      expect(controller.moduleFrame!.worstSkew, lessThan(180));

      client = TcpTestClient(
        await Socket.connect(InternetAddress.loopbackIPv4, port),
      );
      var response = await client.request('RSET');
      expect(response.type, 'RACK', reason: latin1.decode(response.data));
      response = await client.request('READ', '210000');
      expect(response.type, 'RDAT', reason: latin1.decode(response.data));
      expect(
        latin1.decode(response.data),
        machineBytes
            .sublist(0x210000, 0x210020)
            .map((byte) => byte.toRadixString(16).toUpperCase().padLeft(2, '0'))
            .join(),
      );

      await controller.pause();
      final machineCycles = controller.cpu!.cycles;
      final moduleCycles = controller.moduleFrame!.cycles;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.cpu!.cycles, machineCycles);
      expect(controller.moduleFrame!.cycles, moduleCycles);
      await controller.resume();
      await advance(1);
      expect(controller.moduleFrame!.cycles, greaterThan(moduleCycles));
      expect(controller.moduleFrame!.measuredHoop, 5);
      expect(controller.moduleFrame!.worstSkew, lessThan(180));

      await controller.pause();
      final position = (controller.moduleFrame!.x, controller.moduleFrame!.y);
      expect(position.$1, greaterThan(0));
      expect(position.$2, greaterThan(0));
      await controller.restartModule();
      expect(controller.moduleFrame!.cycles, 0);
      expect((controller.moduleFrame!.x, controller.moduleFrame!.y), position);
      await controller.stopModule();
      expect(controller.moduleAttached, isFalse);
      expect(controller.powered, isTrue);
      expect(controller.status, MachineStatus.paused);
      expect(controller.cpu!.externalFetchStates, 0);
      expect(controller.error, isNull);
      expect(controller.moduleError, isNull);
    },
    skip: machinePath == null || modulePath == null
        ? 'Set FIRMWARE_TEST_IMAGE and MODULE_TEST_IMAGE to a local V3.01 pair.'
        : false,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
