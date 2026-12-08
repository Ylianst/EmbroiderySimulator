/// The presser foot lever, as the firmware senses it.
///
/// One switch, on bit 7 of the same bus latch at H'080000 that carries two
/// of the needle's three sensors -- `app.h` calls it INPUT_LATCH, "the
/// switches, on the bus". `analog_scan` (H'209A..) copies it straight
/// across once a pass:
///
///     if (INPUT_LATCH & 0x80) MACHINE_FLAGS |=  0x08;
///     else                    MACHINE_FLAGS &= ~0x08;
///
/// so bit 3 of MACHINE_FLAGS (H'FFFEC1) is the foot, and everything that
/// cares reads that rather than the latch.
///
/// WHICH WAY ROUND
/// Bit set is the foot DOWN. Two independent places in the ROM agree, and
/// driving the line both ways against the real firmware confirms it:
///
///   * the embroidery precondition check H'244D64 asks for message 2,
///     "Raise presser foot", when the bit is set, and accepts when clear;
///   * `link_owner_waiting` (H'2179..) counts message 1, "Lower presser
///     foot", as answered once the bit is set, and message 2 as answered
///     once it is clear.
///
/// WHY THIS EXISTS
/// Nothing drove the line. It fell through to whatever the memory image
/// held at H'080000 -- H'70 in the V3 dump, so the foot read as raised and
/// could never be put down. See [NeedleShaft] for the same problem on the
/// needle's sensors, and for why the two must be able to drive their own
/// bits of this latch without treading on each other.
///
/// NOT the pin pin_roles.dart currently calls "presser switch" (port B bit
/// 1). That one is copied into bit 3 of H'FFFEF8, not into MACHINE_FLAGS,
/// and `handwheel_track` reads it as one of the handwheel's two quadrature
/// sensors -- which is a different thing with a name that needs revisiting.
/// Nor is it `presser_switch_read()`, which despite its name reads latch
/// bit 3 into SPEED_FLAGS.
library;

import 'needle.dart';

/// Where the presser foot lever is.
enum FootPosition {
  /// Up. Latch bit 7 clear, MACHINE_FLAGS bit 3 clear -- what the
  /// embroidery check at H'244D64 requires before a run may start.
  raised(false, 'raised'),

  /// Down on the fabric. Latch bit 7 set.
  lowered(true, 'lowered');

  const FootPosition(this.lineHigh, this.label);

  /// What bit 7 of the switch latch is held at.
  final bool lineHigh;
  final String label;
}

/// The lever, wired to the one line the firmware reads it on.
class PresserFoot {
  /// The switch latch, shared with the needle's two sensors.
  static const int latchBase = NeedleShaft.latchBase;

  /// Which line of it is the foot.
  static const int latchBit = 7;

  /// Hold the latch line at a level. Set on attach.
  void Function(int bit, bool high)? holdLatch;

  FootPosition _position = FootPosition.raised;

  /// Where the lever is. Writing it drives the switch.
  FootPosition get position => _position;
  set position(FootPosition p) {
    _position = p;
    apply();
  }

  /// True when the foot is up, which is what an embroidery run wants.
  bool get isRaised => _position == FootPosition.raised;

  /// Puts the foot up, which is where a machine waiting for work has it.
  void reset() => position = FootPosition.raised;

  /// Drives the line to match [position]. Called on every change and once
  /// on attach, so the switch is already right when the firmware's bring-up
  /// first reads the latch.
  void apply() => holdLatch?.call(latchBit, _position.lineHigh);
}
