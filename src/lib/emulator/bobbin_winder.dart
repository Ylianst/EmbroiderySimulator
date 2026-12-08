/// The bobbin winder switch, as the firmware senses it.
///
/// One switch, on bit 3 of the bus latch at H'080000 -- the same INPUT_LATCH
/// that carries two of the needle's sensors and the presser foot lever.
/// `presser_switch_read` (H'209444) reads it once a pass, and despite its
/// name it has nothing to do with the presser foot:
///
///     if (!(INPUT_LATCH & 0x08)) SPEED_FLAGS |=  0x01;
///     else                       SPEED_FLAGS &= ~0x01;
///
/// so the line is ACTIVE LOW: pulled down is the winder engaged, and bit 0
/// of SPEED_FLAGS (H'FFFEC7) is what the rest of the machine reads.
///
/// WHICH WAY ROUND
/// Driving the line both ways against the real firmware settles it. With
/// the bit held low, SPEED_FLAGS reads H'03 and MOTOR_MODE (H'FFFEC6)
/// parks at H'05, and pressing the pedal raises message H'1A, "The bobbin
/// winder is on". Holding it high takes SPEED_FLAGS to H'02, MOTOR_MODE to
/// H'00, and the pedal then starts the motor.
///
/// WHY THIS EXISTS
/// Nothing drove the line, so it fell through to the memory image -- H'70
/// in the V3 dump, which has bit 3 CLEAR. The machine therefore believed
/// the bobbin winder was engaged from the moment it booted and refused
/// every attempt to sew. This class defaults the other way, to a winder
/// that is swung out of the way, because that is how a machine someone is
/// about to sew on is set up.
library;

import 'needle.dart';

/// Where the bobbin winder is.
enum WinderPosition {
  /// Swung away. Latch bit 3 held high, SPEED_FLAGS bit 0 clear -- what
  /// sewing and an embroidery run both require.
  off(true, 'off'),

  /// Engaged against the bobbin. Latch bit 3 pulled low, which parks
  /// MOTOR_MODE at H'05 and answers the pedal with message H'1A.
  engaged(false, 'engaged');

  const WinderPosition(this.lineHigh, this.label);

  /// What bit 3 of the switch latch is held at. Note the inversion: the
  /// switch is active low, so `off` is the high level.
  final bool lineHigh;
  final String label;
}

/// The winder, wired to the one line the firmware reads it on.
class BobbinWinder {
  /// The switch latch, shared with the needle's sensors and the foot lever.
  static const int latchBase = NeedleShaft.latchBase;

  /// Which line of it is the winder.
  static const int latchBit = 3;

  /// Hold the latch line at a level. Set on attach.
  void Function(int bit, bool high)? holdLatch;

  WinderPosition _position = WinderPosition.off;

  /// Where the winder is. Writing it drives the switch.
  WinderPosition get position => _position;
  set position(WinderPosition p) {
    _position = p;
    apply();
  }

  /// True when the winder is out of the way, which is what sewing wants.
  bool get isOff => _position == WinderPosition.off;

  /// Swings the winder away, which is where a machine about to sew has it.
  void reset() => position = WinderPosition.off;

  /// Drives the line to match [position]. Called on every change and once
  /// on attach, so the switch is already right when the firmware's
  /// bring-up first reads the latch.
  void apply() => holdLatch?.call(latchBit, _position.lineHigh);
}
