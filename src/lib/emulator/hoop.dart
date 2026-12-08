// Adapted from sim_embroiderymodule/lib/hoop.dart. Motion is decoded from
// stepper phase writes, not from firmware coordinates or serial commands.
import 'h8300h.dart';

const int padr = 0xFFFFD3;
const int pbdr = 0xFFFFD6;
const int p8dr = 0xFFFFCF;
const List<int> phaseForward = [0x00, 0x07, 0x01, 0x39, 0x21, 0x26, 0x20, 0x18];
const List<int> phaseReverse = [0x00, 0x06, 0x01, 0x19, 0x21, 0x27, 0x20, 0x38];

final Map<int, int> _phaseIndex = () {
  final indices = <int, int>{};
  for (var i = 0; i < 8; i++) {
    for (final table in [phaseForward, phaseReverse]) {
      final previous = indices[table[i]];
      if (previous != null && previous != i) {
        throw StateError('Ambiguous stepper phase ${table[i]}');
      }
      indices[table[i]] = i;
    }
  }
  return indices;
}();
const _holdPhases = {0x0C, 0x0D, 0x2C, 0x2D};

class StepperAxis {
  int position = 0;
  int index = -1;
  int steps = 0;
  int stalls = 0;
  int unknownWrites = 0;
  int jumps = 0;
  bool held = false;
}

class HoopKind {
  const HoopKind(this.code, this.width, this.height);

  final int code, width, height;

  // Width/height are the inferred last pair of ready_sequence's bounds.
  static const known = [
    HoopKind(1, 0x0258, 0x0190),
    HoopKind(3, 0x03E8, 0x0514),
    HoopKind(5, 0x060E, 0x0A28),
    HoopKind(7, 0x060E, 0x07D0),
  ];
}

class Hoop extends PortWatcher {
  Hoop({int code = 5}) : _code = code {
    RangeError.checkValueInInterval(code, 0, 7, 'code');
  }

  static const travelX = 3000;
  static const travelY = 3500;
  static const yHomeWindow = 240;
  static const _idSamples = [0x5A, 0x10E, 0x1C2];
  static const trailLimit = 4000;
  final x = StepperAxis();
  final y = StepperAxis();
  final List<(int, int)> trail = [];
  int _code;

  int get code => _code;
  set code(int value) {
    RangeError.checkValueInInterval(value, 0, 7, 'code');
    _code = value;
    _refreshSensors();
  }

  bool get sensorXClosed => x.position <= 4;

  // The actual hoop tabs are not measured. Present the sensor windows which
  // make the firmware measure the selected code, as the reference model does.
  bool get sensorYClosed {
    if (y.position <= yHomeWindow) return true;
    for (var bit = 0; bit < 3; bit++) {
      if ((_code & (1 << bit)) != 0 &&
          (y.position - yHomeWindow - _idSamples[bit]).abs() <= 24) {
        return true;
      }
    }
    return false;
  }

  @override
  bool watchesPort(int addr) => addr == padr || addr == pbdr;

  @override
  void portWritten(int addr, int value) {
    if (addr == padr) {
      _decode(x, value, false, travelX);
    } else {
      _decode(y, value, true, travelY);
    }
    _refreshSensors();
    final point = (x.position, y.position);
    if (trail.isNotEmpty &&
        (point.$1 - trail.last.$1).abs() < 6 &&
        (point.$2 - trail.last.$2).abs() < 6) {
      return;
    }
    trail.add(point);
    if (trail.length > trailLimit) {
      trail.removeRange(0, trail.length - trailLimit);
    }
  }

  void _decode(StepperAxis axis, int value, bool invert, int travel) {
    if (_holdPhases.contains(value)) {
      axis.held = true;
      return;
    }
    final index = _phaseIndex[value];
    if (index == null) {
      axis.unknownWrites++;
      return;
    }
    axis.held = false;
    final previous = axis.index;
    axis.index = index;
    if (previous < 0) return;
    var delta = (index - previous) & 7;
    if (delta == 0) return;
    if (delta == 7) delta = -1;
    if (delta != 1 && delta != -1) {
      axis.jumps++;
      return;
    }
    final next = axis.position + (invert ? -delta : delta);
    if (next < 0 || next > travel) {
      axis.stalls++;
      return;
    }
    axis.position = next;
    axis.steps++;
  }

  void _refreshSensors() {
    hold(p8dr, 0, !sensorXClosed);
    hold(p8dr, 1, !sensorYClosed);
  }

  @override
  void attach() => _refreshSensors();

  @override
  void detach() {
    release(p8dr, 0);
    release(p8dr, 1);
  }

  @override
  void reset() {
    // Resetting electronics does not physically move the carriage.
    x.index = y.index = -1;
    x.held = y.held = false;
    _refreshSensors();
  }
}
