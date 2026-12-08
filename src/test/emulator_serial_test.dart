import 'package:embroidery_simulator/emulator/emulator_runner.dart';
import 'package:embroidery_simulator/emulator/h8300h.dart';
import 'package:embroidery_simulator/emulator/sci.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final native in [false, true]) {
    test(
      'SCI yields for host replies without duplicating bytes; native=$native',
      () async {
        final cpu = H8Cpu();
        for (final entry in {
          0: 0,
          1: 0,
          2: 1,
          3: 0,
          0x100: 0x40,
          0x101: 0xFE,
        }.entries) {
          cpu.mem.poke(entry.key, entry.value);
        }
        cpu.reset();
        final channel = cpu.sci[1];
        channel.write(channel.brrAddr, 17);
        channel.write(channel.scrAddr, SciControl.te | SciControl.re);
        channel.write(channel.tdrAddr, 0x52);
        channel.write(channel.ssrAddr, channel.ssr & ~SciStatus.tdre);
        final runner = EmulatorRunner(native: native);
        addTearDown(runner.dispose);
        final transmitted = <int>[];
        var callbacks = 0;
        final result = await runner
            .run(
              cpu,
              targetHz: 0,
              screenBase: 0x40000,
              onFrame: (frame) =>
                  transmitted.addAll(frame.events.transmitted[1]),
              onSerial: (events) {
                callbacks++;
                transmitted.addAll(events.transmitted[1]);
                expect(events.baudRates![1], 19200);
                runner.input(ReceiveSciBytes(1, [0x45, 0x42]));
                runner.pause();
              },
            )
            .timeout(const Duration(seconds: 5));
        transmitted.addAll(result.events.transmitted[1]);
        expect(result.stop, EmulatorStop.paused);
        expect(callbacks, 1);
        expect(transmitted, [0x52]);
        expect(result.cpu.sci[1].rxQueue, [0x45, 0x42]);
      },
    );
  }
}
