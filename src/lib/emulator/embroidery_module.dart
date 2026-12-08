import 'dart:typed_data';

import 'flash.dart';
import 'h8300h.dart';
import 'hoop.dart';

class ModuleFirmware {
  ModuleFirmware(Uint8List image) : bytes = image.asUnmodifiableView() {
    if (image.length != 0x1000000) {
      throw FormatException(
        'Unsupported module image size: ${image.length} bytes. '
        'Expected exactly 16777216 (full address-space dump).',
      );
    }
    version = String.fromCharCodes(image.sublist(0x200100, 0x200109));
    if (version != 'SRMV01.48' && version != 'SRMV03.01') {
      throw const FormatException(
        'Unsupported embroidery module firmware. '
        'Expected SRMV01.48 or SRMV03.01 at 0x200100.',
      );
    }
    final vector = ByteData.sublistView(image).getUint32(0);
    if (vector.isOdd ||
        !((vector >= 0x100 && vector < 0x20000) ||
            (vector >= 0x200000 && vector < 0x400000))) {
      throw FormatException(
        'Invalid module reset vector: 0x${vector.toRadixString(16)}.',
      );
    }
  }

  final Uint8List bytes;
  late final String version;
  String get linkVersion => version.substring(3, 8);

  EmbroideryModule boot({Hoop? hoop}) {
    final cpu = H8Cpu()..externalFetchStates = 1;
    cpu.externalInputs.clear();
    final regions = [
      const FlashRegion('boot', 0, 0x8000, decodes: 0x20000),
      FlashRegion(
        'application',
        0x200000,
        version == 'SRMV01.48' ? 0x100000 : 0x200000,
        decodes: 0x200000,
      ),
    ];
    applyFlashImage(bytes, cpu.mem.poke, regions: regions, addressed: true);
    for (final region in regions) {
      final device = JedecFlash.forRegion(region);
      cpu.attachFlash(device);
      if (region.mirrored) {
        final storage = cpu.mem.readRange(region.base, region.size);
        for (
          var base = region.end;
          base < region.decodedEnd;
          base += region.size
        ) {
          cpu.mem.writeRange(base, storage);
        }
        // Instruction fetches read memory directly, so aliases must follow
        // programming as well as ordinary bus reads through the flash model.
        device.poke = (address, value) {
          final offset = address - region.base;
          for (
            var base = region.base;
            base < region.decodedEnd;
            base += region.size
          ) {
            cpu.mem.poke(base + offset, value);
          }
        };
      }
    }
    final board = hoop ?? Hoop();
    cpu.attachPortWatcher(board);
    cpu.reset();
    return EmbroideryModule(cpu, board);
  }
}

/// Both CPUs keep their own time origin. A late attachment is not a request
/// to run the module through the sewing machine's entire execution history.
class EmbroideryModule {
  EmbroideryModule(this.cpu, this.hoop);

  final H8Cpu cpu;
  final Hoop hoop;
  int machineOrigin = 0, moduleOrigin = 0;
  int machineFetchStates = 0;
  int machineToModule = 0, moduleToMachine = 0;
  int worstSkew = 0;

  void connect(H8Cpu machine) {
    machineOrigin = machine.cycles;
    moduleOrigin = cpu.cycles;
    machineFetchStates = machine.externalFetchStates;
    machine.externalFetchStates = 1;
  }

  void disconnect(H8Cpu machine) {
    machine.externalFetchStates = machineFetchStates;
  }

  int skew(H8Cpu machine) =>
      (cpu.cycles - moduleOrigin) - (machine.cycles - machineOrigin);

  void recordSkew(H8Cpu machine) {
    final value = skew(machine).abs();
    if (value > worstSkew) worstSkew = value;
  }
}

/// Detached display data; never gives a widget ownership of the live board.
class ModuleFrame {
  ModuleFrame(EmbroideryModule module, H8Cpu machine)
    : x = module.hoop.x.position,
      y = module.hoop.y.position,
      xSteps = module.hoop.x.steps,
      ySteps = module.hoop.y.steps,
      xHome = module.hoop.sensorXClosed,
      yHome = module.hoop.sensorYClosed,
      trail = List.of(module.hoop.trail),
      pc = module.cpu.pc,
      cycles = module.cpu.cycles,
      measuredHoop = module.cpu.peekBus(0xFFFED6),
      status =
          (module.cpu.peekBus(0xFFFED4) << 8) | module.cpu.peekBus(0xFFFED5),
      machineToModule = module.machineToModule,
      moduleToMachine = module.moduleToMachine,
      skew = module.skew(machine),
      worstSkew = module.worstSkew,
      unknownWrites = module.hoop.x.unknownWrites + module.hoop.y.unknownWrites,
      stalls = module.hoop.x.stalls + module.hoop.y.stalls;

  ModuleFrame.fromMap(Map<Object?, Object?> data)
    : x = data['x'] as int,
      y = data['y'] as int,
      xSteps = data['xSteps'] as int,
      ySteps = data['ySteps'] as int,
      xHome = data['xHome'] as bool,
      yHome = data['yHome'] as bool,
      trail = [
        for (final point in (data['trail'] as List).cast<List>())
          (point[0] as int, point[1] as int),
      ],
      pc = data['pc'] as int,
      cycles = data['cycles'] as int,
      measuredHoop = data['measuredHoop'] as int,
      status = data['status'] as int,
      machineToModule = data['machineToModule'] as int,
      moduleToMachine = data['moduleToMachine'] as int,
      skew = data['skew'] as int,
      worstSkew = data['worstSkew'] as int,
      unknownWrites = data['unknownWrites'] as int,
      stalls = data['stalls'] as int;

  Map<String, Object> toMap() => {
    'x': x,
    'y': y,
    'xSteps': xSteps,
    'ySteps': ySteps,
    'xHome': xHome,
    'yHome': yHome,
    'trail': [
      for (final (x, y) in trail) [x, y],
    ],
    'pc': pc,
    'cycles': cycles,
    'measuredHoop': measuredHoop,
    'status': status,
    'machineToModule': machineToModule,
    'moduleToMachine': moduleToMachine,
    'skew': skew,
    'worstSkew': worstSkew,
    'unknownWrites': unknownWrites,
    'stalls': stalls,
  };

  final int x, y, xSteps, ySteps, pc, cycles, measuredHoop, status;
  final int machineToModule, moduleToMachine, skew, worstSkew;
  final int unknownWrites, stalls;
  final bool xHome, yHome;
  final List<(int, int)> trail;
}
