/// The artista 180's main shaft, as the firmware senses it.
///
/// Three sensors say where the needle is in its stroke. The millisecond
/// service `sew_position_sense` (H'20A47C) reads them and packs them into a
/// three-bit code at H'FFFEC0:
///
///     code bit 2  <-  port B bit 0         (data register H'FFFFD6)
///     code bit 1  <-  bit 1 of the latch at H'080000
///     code bit 0  <-  bit 2 of the same latch
///
/// This is the sensor that lets the machine tell the needle has been moved
/// by hand on the handwheel rather than by a button, which is why turning
/// the wheel clears a prompt that a button press also clears.
///
/// WHICH CODES ARE THE STOP POSITION
/// H'04 and H'06, and no others. The embroidery precondition check at
/// H'244D64 is the authority:
///
///     MOV.B @H'FFFEC0:24,R6L
///     CMP.B #H'04,R6L
///     BEQ   accept
///     CMP.B #H'06,R6L
///     BEQ   accept
///     MOV.B #H'03,R6L          ; "Needle must be in the stop position"
///     BSR   H'24662C
///
/// Calling that routine against the real ROM once for each of the eight
/// codes returns 1 for H'04 and H'06 and asks for message 3 for the other
/// six, which is where [stopCodes] comes from.
///
/// Do not confuse this with bit 7 of H'11A6AE, which `sew_running_flags`
/// raises for codes H'00 and H'01. That is a panel-redraw gate, a different
/// question about a different part of the stroke; an earlier version of
/// this file read it as "the needle is at rest" and drove H'01 for "up",
/// which is one of the six codes the stop check rejects.
///
/// WHY THIS EXISTS
/// Nothing was driving those three lines. Port B's data register reads back
/// whatever the firmware last wrote to it and the latch fell through to
/// whatever the memory image held, so the needle was wherever the dump left
/// it and could never be moved. On a real machine you turn the handwheel;
/// here there was no handwheel to turn, and firmware waiting for the stop
/// position waited for ever.
///
/// WHAT IS STILL NOT KNOWN
/// Which code corresponds to which angle of the shaft -- that is the pattern
/// on the sensor disc, and no part of the firmware says. [down] is therefore
/// a code the stop check rejects rather than a measured bottom-of-stroke.
///
/// The ORDER the codes come round in is a separate question, and that one
/// the firmware does pin down far enough to recover: see
/// [defaultPhaseOrder] in main_motor.dart. Knowing the order does not say
/// which end of the stroke any of them is at, so this stays as it is.
library;

/// Where the needle is, as the three sensors report it.
enum NeedlePosition {
  /// The stop position: up, and what the embroidery precondition check at
  /// H'244D64 demands before a run may start. Code H'04; H'06 passes the
  /// same check and is the other half of [stopCodes].
  up(0x04, 'up (stop position)'),

  /// Not the stop position. Code H'00, which is where an untouched memory
  /// image leaves the sensors and one of the six codes H'244D64 answers
  /// with "Needle must be in the stop position".
  down(0x00, 'down');

  const NeedlePosition(this.code, this.label);

  /// The value this leaves in H'FFFEC0.
  final int code;
  final String label;
}

/// The codes the firmware accepts as the needle being in its stop position,
/// measured by calling H'244D64 against the real ROM for all eight.
const Set<int> stopCodes = {0x04, 0x06};

/// The shaft, wired to the three sensors the firmware reads.
///
/// Attached like the keypad: it is handed the two ways of holding a line --
/// a port pin and a latch bit -- and from then on moving the needle drives
/// them, and the firmware finds out the next time its millisecond service
/// comes round.
class NeedleShaft {
  /// Port B's data register, whose bit 0 is the top bit of the code.
  static const int portBdr = 0xFFFFD6;
  static const int portBbit = 0;

  /// The latch the other two sensors hang off, and which bits they are.
  static const int latchBase = 0x080000;
  static const int latchBitHigh = 1; // code bit 1
  static const int latchBitLow = 2; // code bit 0

  /// Hold a port pin at a level. Set on attach.
  void Function(int drAddr, int bit, bool high)? holdPin;

  /// Hold a latch line at a level. Set on attach.
  void Function(int bit, bool high)? holdLatch;

  NeedlePosition _position = NeedlePosition.up;

  /// A code something else is holding the shaft at, or null when the manual
  /// control has it.
  ///
  /// The main motor turns the shaft through all eight codes, which is more
  /// than the two [NeedlePosition] offers, so it drives this instead. The
  /// manual control takes the shaft back the moment [position] is written:
  /// a hand on the handwheel wins over a motor that has stopped, and the
  /// motor is the only thing that writes this while it is running.
  int? _driven;

  /// Where the needle is. Writing it drives the sensors, and takes the
  /// shaft back from whatever was driving it.
  NeedlePosition get position => _position;
  set position(NeedlePosition p) {
    _position = p;
    _driven = null;
    apply();
  }

  /// Puts the sensors at any one of the eight codes. What the main motor
  /// does on every phase of every revolution.
  void drive(int code) {
    _driven = code & 0x07;
    apply();
  }

  /// Gives the shaft back to the manual control, where it was.
  void letGo() {
    _driven = null;
    apply();
  }

  /// True while something other than the manual control is holding the
  /// shaft -- which is to say, while the motor has it.
  bool get isDriven => _driven != null;

  /// The code the firmware will read out of H'FFFEC0.
  int get code => _driven ?? _position.code;

  /// True when the firmware would let an embroidery run start -- that is,
  /// when H'244D64 accepts the code rather than asking for message 3.
  bool get inStopPosition => stopCodes.contains(code);

  /// Puts the needle in its stop position, which is where a machine that
  /// has just finished a seam leaves it.
  void reset() => position = NeedlePosition.up;

  /// Drives the three lines to match [position]. Called on every change and
  /// once on attach, so the sensors are already right when the firmware's
  /// bring-up first looks at them.
  void apply() {
    final c = code;
    holdPin?.call(portBdr, portBbit, (c & 0x04) != 0);
    holdLatch?.call(latchBitHigh, (c & 0x02) != 0);
    holdLatch?.call(latchBitLow, (c & 0x01) != 0);
  }
}
