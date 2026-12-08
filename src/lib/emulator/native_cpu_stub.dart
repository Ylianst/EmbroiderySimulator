import 'h8300h.dart';
import 'native_cpu.dart';

const nativeSupported = false;

class PlatformNativeCpu implements NativeCpu {
  PlatformNativeCpu(H8Cpu cpu) {
    throw UnsupportedError('Native CPU acceleration requires desktop Dart');
  }
  @override
  int run(int maxSteps, {int? cycleBudget}) =>
      throw StateError('Native CPU unavailable');
  @override
  int get executedSteps => 0;
  @override
  void dispose() {}
}
