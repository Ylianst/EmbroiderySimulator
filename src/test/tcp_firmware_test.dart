import 'dart:convert';
import 'dart:io';

import 'package:embroidery_simulator/state/simulator_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/tcp_client.dart';

void main() {
  const definedPath = String.fromEnvironment('FIRMWARE_TEST_IMAGE');
  final path = definedPath.isNotEmpty
      ? definedPath
      : Platform.environment['FIRMWARE_TEST_IMAGE'];

  test(
    'TCP commands execute through the running firmware SCI1',
    () async {
      final source = File(path!);
      final original = await source.readAsBytes();
      final fixture = await Directory.systemTemp.createTemp('simulator-tcp-');
      final controller = SimulatorController(
        targetHz: 0,
        stateDirectory: fixture.path,
      );
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = reservation.port;
      await reservation.close();
      TcpTestClient? client;
      addTearDown(() async {
        await client?.dispose();
        await controller.shutdown();
        controller.dispose();
        await fixture.delete(recursive: true);
        expect(await source.readAsBytes(), original);
      });
      Future<void> waitFor(bool Function() condition) async {
        final deadline = DateTime.now().add(const Duration(seconds: 40));
        while (!condition()) {
          expect(controller.error, isNull);
          expect(controller.tcpError, isNull);
          if (DateTime.now().isAfter(deadline)) {
            fail(
              'Firmware not ready: status=${controller.status}, '
              'PC=${controller.cpu!.pc.toRadixString(16)}, '
              'cycles=${controller.cpu!.cycles}',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }

      await controller.configureTcp(enabled: true, port: port);
      await controller.loadImage(path);
      await controller.powerOn();
      await waitFor(
        () =>
            controller.cpu!.cycles > 11059200 * 40 &&
            (controller.cpu!.sci[1].scr & 0x10) != 0,
      );
      client = TcpTestClient(
        await Socket.connect(InternetAddress.loopbackIPv4, port),
      );
      var response = await client.request('RSET');
      expect(response.type, 'RACK', reason: latin1.decode(response.data));
      response = await client.request('GCFG');
      expect(response.type, 'RCFG');
      final config = jsonDecode(utf8.decode(response.data)) as Map;
      expect(config['baudRate'], 19200);
      expect(config['baudChange'], isTrue);
      expect(config['firmwareUpload'], isNot(true));

      for (final rate in [115200, 57600, 19200]) {
        response = await client.request('BAUD', '$rate');
        expect(response.type, 'BACK', reason: latin1.decode(response.data));
        response = await client.request('GCFG');
        expect(
          (jsonDecode(utf8.decode(response.data)) as Map)['baudRate'],
          rate,
        );
        response = await client.request('READ', '210000');
        expect(response.type, 'RDAT', reason: latin1.decode(response.data));
        expect(
          latin1.decode(response.data),
          original
              .sublist(0x210000, 0x210020)
              .map(
                (byte) => byte.toRadixString(16).toUpperCase().padLeft(2, '0'),
              )
              .join(),
        );
      }

      response = await client.request('LRED', '210000');
      expect(response.type, 'LDAT', reason: latin1.decode(response.data));
      expect(response.data, original.sublist(0x210000, 0x210100));
      response = await client.request('CSUM', '210000000100');
      expect(response.type, 'RSUM', reason: latin1.decode(response.data));
      expect(
        int.parse(latin1.decode(response.data), radix: 16),
        original.sublist(0x210000, 0x210100).fold<int>(0, (a, b) => a + b),
      );

      // Restore scratch RAM after testing writes through the firmware.
      response = await client.request('READ', '11F000');
      expect(response.type, 'RDAT', reason: latin1.decode(response.data));
      final saved = latin1.decode(response.data).substring(0, 4);
      try {
        response = await client.request('WRIT', '11F0004142');
        expect(response.type, 'WACK', reason: latin1.decode(response.data));
        response = await client.request('READ', '11F000');
        expect(response.type, 'RDAT', reason: latin1.decode(response.data));
        expect(latin1.decode(response.data).substring(0, 4), '4142');
      } finally {
        response = await client.request('WRIT', '11F000$saved');
        expect(response.type, 'WACK', reason: latin1.decode(response.data));
      }

      await controller.pause();
      response = await client.request('READ', '210000');
      expect(response.type, 'ERRO');
      await controller.resume();
      response = await client.request('RSET');
      expect(response.type, 'RACK', reason: latin1.decode(response.data));
      response = await client.request('READ', '210000');
      expect(response.type, 'RDAT', reason: latin1.decode(response.data));
      expect(controller.error, isNull);
      expect(controller.tcpError, isNull);
    },
    skip: path == null
        ? 'Set FIRMWARE_TEST_IMAGE to a local 16 MiB dump.'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
