import 'dart:io';

import 'package:embroidery_simulator/emulator/lcd.dart';
import 'package:embroidery_simulator/state/simulator_controller.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

Future<int> imageHash(File file) async {
  var hash = 0x811c9dc5;
  await for (final chunk in file.openRead()) {
    for (final byte in chunk) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
  }
  return hash;
}

void main() {
  const definedPath = String.fromEnvironment('FIRMWARE_TEST_IMAGE');
  final path = definedPath.isNotEmpty
      ? definedPath
      : Platform.environment['FIRMWARE_TEST_IMAGE'];

  test(
    'external firmware boots, responds to controls and preserves source image',
    () async {
      final source = File(path!);
      final originalHash = await imageHash(source);
      final fixture = Directory(
        'test${Platform.pathSeparator}.firmware-$pid-${DateTime.now().microsecondsSinceEpoch}',
      );
      await fixture.create(recursive: true);
      final controller = SimulatorController(
        targetHz: 0,
        stateDirectory: fixture.path,
      );
      final deadline = DateTime.now().add(const Duration(seconds: 110));
      addTearDown(() async {
        await controller.shutdown();
        controller.dispose();
        await fixture.delete(recursive: true);
        expect(
          await imageHash(source),
          originalHash,
          reason:
              'Loading, booting and settings writes must never change firmware',
        );
      });
      Future<void> waitUntil(
        bool Function() predicate,
        String description,
      ) async {
        final phaseDeadline = DateTime.now().add(const Duration(seconds: 20));
        while (!predicate()) {
          expect(controller.error, isNull);
          if (DateTime.now().isAfter(deadline) ||
              DateTime.now().isAfter(phaseDeadline)) {
            fail(
              'Timed out: $description; PC=${controller.cpu!.pc.toRadixString(16)}, '
              'cycles=${controller.cpu!.cycles}, status=${controller.status}, '
              'pedal=${controller.cpu!.mem.peek(0xFFFEC3)}, '
              'pedalFlags=0x${controller.cpu!.mem.peek(0xFFFEC4).toRadixString(16)}, '
              'motor=${controller.cpu!.mem.peek(0xFFFEC6)}',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
      }

      List<int> screen() =>
          controller.cpu!.mem.readRange(controller.screenBase, LcdFormat.bytes);
      expect(await source.length(), 0x1000000);
      await controller.loadImage(path);
      expect(controller.status, MachineStatus.ready, reason: controller.error);
      expect(
        controller.cpu!.mem
            .readRange(0x40000, LcdFormat.bytes)
            .every((byte) => byte == 0),
        isTrue,
      );
      await controller.powerOn();
      await waitUntil(
        () =>
            controller.cpu!.cycles > 11059200 * 40 &&
            controller.cpu!.mem
                .readRange(controller.screenBase, LcdFormat.bytes)
                .any((byte) => byte != 0),
        'LCD changes from cold blank frame',
      );
      expect(controller.running, isTrue);
      expect(controller.cpu!.halted && !controller.cpu!.sleeping, isFalse);
      final before = controller.frameRevision;
      // These are firmware-published raw touch bytes in the supported artista
      // application, not ADC values injected into the host mirror.
      controller.touch(0.5, 0.5);
      await waitUntil(
        () =>
            controller.cpu!.mem.peek(0xFFFED9) != 0 &&
            controller.cpu!.mem.peek(0xFFFEDA) != 0,
        'firmware sees calibrated touch',
      );
      controller.releaseTouch();
      await waitUntil(
        () =>
            controller.cpu!.mem.peek(0xFFFED9) == 0 &&
            controller.cpu!.mem.peek(0xFFFEDA) == 0,
        'firmware releases touch',
      );
      controller.setFootLowered(true);
      controller.setPedal(PedalZone.slow);
      await waitUntil(
        () => controller.cpu!.mem.peek(0xFFFEC3) == 2,
        'firmware classifies slow pedal zone',
      );
      // Zone 2 deliberately requests zero speed in this firmware. Zone 1
      // requests its minimum sewing speed; do not mistake zone 2 for a stall.
      final observedPhases = <int>{controller.motorPhase};
      var peakDuty = 0.0;
      void observeMotor() {
        observedPhases.add(controller.motorPhase);
        if (controller.motorDuty > peakDuty) peakDuty = controller.motorDuty;
      }

      controller.addListener(observeMotor);
      controller.setPedal(PedalZone.touch);
      await waitUntil(
        () => controller.cpu!.mem.peek(0xFFFEC3) == 1,
        'firmware classifies the minimum sewing-speed pedal zone',
      );
      final startStitches = controller.stitches;
      final startCycles = controller.cpu!.cycles;
      await waitUntil(
        () => controller.cpu!.cycles > startCycles + 11059200 * 2,
        'observe two simulated seconds of pedal-driven motor activity',
      );
      controller.removeListener(observeMotor);
      if (observedPhases.length > 1 || controller.stitches > startStitches) {
        expect(controller.cpu!.needle!.isDriven, isTrue);
        expect(peakDuty, greaterThan(0));
        debugPrint(
          'Pedal drove the motor/needle: phases=$observedPhases, '
          'peakDuty=$peakDuty, stitches=${controller.stitches}.',
        );
      } else {
        // No firmware-memory gate is patched to manufacture a sewing result.
        // A disconnected embroidery module or active setup screen may inhibit it.
        debugPrint(
          'Motor sewing not proven for this image/state: '
          'mode=${controller.cpu!.mem.peek(0xFFFEC6)}, '
          'pedalFlags=0x${controller.cpu!.mem.peek(0xFFFEC4).toRadixString(16)}, '
          'peakDuty=$peakDuty, phases=$observedPhases, '
          'parkingSpeed=${controller.cpu!.mem.peek(0xFFFECA)}, '
          'stitches=${controller.stitches}.',
        );
      }
      controller.setPedal(PedalZone.released);
      await waitUntil(
        () => controller.cpu!.mem.peek(0xFFFEC3) == 0,
        'firmware releases pedal',
      );
      final straight = Keypad.panelKeys.firstWhere((key) => key.code == 0x71);
      controller.pressKey(straight, true);
      var settleCycles = controller.cpu!.cycles + 11059200;
      await waitUntil(
        () => controller.cpu!.cycles >= settleCycles,
        'normal stitch-selection key',
      );
      controller.pressKey(straight, false);
      controller.setFootLowered(true);
      controller.setWinderEngaged(false);
      var continuousSewing = false;
      for (final zone in [PedalZone.medium, PedalZone.fast, PedalZone.floor]) {
        final sewingStart = controller.stitches;
        controller.setPedal(zone);
        settleCycles = controller.cpu!.cycles + 11059200 * 3;
        await waitUntil(
          () =>
              controller.stitches >= sewingStart + 3 ||
              controller.cpu!.cycles >= settleCycles,
          'observe normal sewing with ${zone.name} pedal',
        );
        debugPrint(
          'Sewing probe ${zone.name}: pedal=${controller.cpu!.mem.peek(0xFFFEC3)}, '
          'motor=${controller.cpu!.mem.peek(0xFFFEC6)}, '
          'duty=${controller.motorDuty}, stitches=${controller.stitches}, '
          'stepperFlags=${[0xFFFED2, 0xFFFED4, 0xFFFED6].map(controller.cpu!.mem.peek).toList()}.',
        );
        controller.setPedal(PedalZone.released);
        await waitUntil(
          () => controller.cpu!.mem.peek(0xFFFEC3) == 0,
          'release ${zone.name} pedal',
        );
        if (controller.stitches >= sewingStart + 3) {
          continuousSewing = true;
          break;
        }
      }
      if (!continuousSewing) {
        final sewingStart = controller.stitches;
        final reverse = Keypad.panelKeys.firstWhere((key) => key.code == 0x7B);
        controller.pressKey(reverse, true);
        controller.setPedal(PedalZone.floor);
        settleCycles = controller.cpu!.cycles + 11059200 * 3;
        await waitUntil(
          () =>
              controller.stitches >= sewingStart + 3 ||
              controller.cpu!.cycles >= settleCycles,
          'observe reverse plus full pedal',
        );
        debugPrint(
          'Sewing probe reverse/full: pedal=${controller.cpu!.mem.peek(0xFFFEC3)}, '
          'motor=${controller.cpu!.mem.peek(0xFFFEC6)}, '
          'stitches=${controller.stitches}, '
          'flags=0x${controller.cpu!.mem.peek(0xFFFEC4).toRadixString(16)}.',
        );
        continuousSewing = controller.stitches >= sewingStart + 3;
        controller.pressKey(reverse, false);
        controller.setPedal(PedalZone.released);
        await waitUntil(
          () => controller.cpu!.mem.peek(0xFFFEC3) == 0,
          'release reverse/full pedal',
        );
      }
      if (!continuousSewing) {
        debugPrint(
          'Continuous sewing remains unverified: normal screen, lowered foot, '
          'winder off, Medium/Fast/Full and Reverse/Full did not complete three '
          'shaft revolutions. No firmware gates were patched.',
        );
      }
      expect(
        continuousSewing,
        isTrue,
        reason:
            'A supported firmware image must complete at least three shaft '
            'revolutions during one uninterrupted pedal hold.',
      );
      final beforeKey = screen();
      final setup = Keypad.panelKeys.firstWhere((key) => key.code == 0x79);
      controller.pressKey(setup, true);
      await waitUntil(() {
        final current = screen();
        for (var i = 0; i < current.length; i++) {
          if (current[i] != beforeKey[i]) return true;
        }
        return false;
      }, 'post-boot setup key changes LCD (not just splash drawing)');
      controller.pressKey(setup, false);
      await controller.pause();
      expect(controller.status, MachineStatus.paused, reason: controller.error);
      expect(controller.frameRevision, greaterThan(before));
      expect(controller.cpu!.halted && !controller.cpu!.sleeping, isFalse);
      await controller.shutdown();
      final settings = SimulatorController(
        native: false,
        enableEeprom: true,
        stateDirectory: fixture.path,
      );
      try {
        await settings.loadImage(path);
        expect(settings.status, MachineStatus.ready, reason: settings.error);
        settings.cpu!.eeprom!.data[12] = 0x42;
        await settings.shutdown();
        expect(
          fixture.listSync().whereType<File>(),
          isNotEmpty,
          reason: 'EEPROM settings were persisted separately',
        );
      } finally {
        settings.dispose();
      }
      expect(await imageHash(source), originalHash);
      debugPrint(
        'Source image unchanged; FNV-1a hash ${originalHash.toRadixString(16)}.',
      );
    },
    skip: path == null || path.isEmpty
        ? 'Set FIRMWARE_TEST_IMAGE to a full dump'
        : false,
    timeout: const Timeout(Duration(seconds: 120)),
  );
}
