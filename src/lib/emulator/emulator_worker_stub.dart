import 'emulator_runner.dart';
import 'embroidery_module.dart';
import 'h8300h.dart';

const workerSupported = false;

class PlatformEmulatorRunner implements EmulatorRunner {
  PlatformEmulatorRunner({
    bool native = const bool.fromEnvironment('H8_NATIVE', defaultValue: true),
  });
  @override
  bool get ownsMachine => false;
  @override
  Future<EmulatorRunResult> run(
    H8Cpu cpu, {
    required int targetHz,
    required int screenBase,
    required void Function(EmulatorFrame) onFrame,
    void Function(EmulatorEvents)? onSerial,
    int? stepLimit,
    EmbroideryModule? module,
  }) => Future.error(UnsupportedError('Worker execution requires dart:io'));
  @override
  void pause() {}
  @override
  void input(EmulatorInput input) =>
      throw UnsupportedError('Worker execution requires dart:io');
  @override
  void dispose() {}
}
