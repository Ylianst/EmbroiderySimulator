import 'h8300h.dart';
import 'native_cpu_stub.dart'
    if (dart.library.io) 'native_cpu_io.dart'
    as platform;

/// Native CPU/RAM batches; device operations and event boundaries use Dart.
/// Device wiring stays fixed for a session. Dispose before transferring the
/// machine to another isolate so its memory no longer contains native views.
abstract class NativeCpu {
  factory NativeCpu(H8Cpu cpu) = platform.PlatformNativeCpu;
  static bool get supported => platform.nativeSupported;

  /// Returns zero when the next instruction must use the Dart interpreter.
  int run(int maxSteps, {int? cycleBudget});
  int get executedSteps;
  void dispose();
}
