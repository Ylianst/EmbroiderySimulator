/// The foot control -- the pedal the sewist presses to sew.
///
/// Two separate inputs, and the firmware wants both:
///
///   * A/D channel 2 is the pedal's own potentiometer. `pedal_scan`
///     (H'20946E) reads it with `adc_get_result(2)` and turns it into the
///     zone byte PEDAL_MODE (H'FFFEC3).
///   * P4 bit 5 is the presence line. `analog_scan` copies it into bit 4 of
///     PEDAL_FLAGS (H'FFFEC4), and every non-zero zone in `pedal_scan` is
///     gated on that bit. With the line low, the reading is ignored and the
///     mode stays at 0 however hard the pedal is pressed -- a pedal that is
///     not plugged in cannot start the machine.
///
/// THE ZONES, from the comparisons in `pedal_scan`:
///
///     H'00-H'23   mode 0, off
///     H'24-H'41   mode 1, on the second reading (see the hold bit below)
///     H'42-H'56   mode 2
///     H'57-H'63   mode 3 if `idle`, else mode 1
///     H'64-H'D1   mode 4 if `idle`, else mode 1
///     H'D2-H'FF   mode 5 if `idle`, else mode 1
///
/// `idle` is the flag the routine builds at the top, and it is not what the
/// reconstruction's comment calls it. The code asks for H'FFFED2, H'FFFED4
/// and H'FFFED6 all to be NON-zero, with their enable bits in H'114DC6 --
/// that is every one of those three BUSY, not idle. Standing still they are
/// zero, so the flag is clear and the top three zones all come out as mode
/// 1. Driving the real firmware agrees: with nothing moving the six zones
/// give modes 0, 1, 2, 1, 1, 1 and only the bottom three are distinct.
///
/// Mode 1 also takes two passes to arrive. Bit 0 of SPEED_STATE (H'114DD7)
/// is a hold: the first reading in the zone sets it and does nothing, and
/// the reading after that acts. So a pedal pressed and let go inside one
/// A/D round robin never registers.
///
/// AND THE REVERSE KEY NEEDS IT TOO
/// `pedal_hold_service` (H'2099FA) is how an embroidery run is started
/// without the pedal: hold the reverse button and after half a second it
/// forces PEDAL_MODE to 5 and latches it. Among its gates is PEDAL_FLAGS
/// bit 4 -- this class's presence line. With nothing driving P4 bit 5 the
/// routine clears its counter on every pass and the reverse button does
/// nothing at all, which is exactly what it did before this existed.
///
/// WHY THIS EXISTS
/// Nothing drove either input. Channel 2 read whatever the A/D model's
/// default was and P4 bit 5 whatever the dump left, so the pedal could
/// never be pressed -- and an embroidery run is started either by the
/// pedal or, on the real machine, by the reverse key. See [NeedleShaft]
/// and [PresserFoot] for the same problem on the other sensors.
library;

/// How far the pedal is pressed, in the zones `pedal_scan` sorts the
/// reading into. The values are a reading comfortably inside each zone, not
/// a boundary, so nothing turns on an off-by-one.
///
/// The names are how far the pedal has travelled, which is what the
/// operator does. They are deliberately not the mode the firmware picks:
/// that depends on the busy bytes as well, and standing still the top three
/// zones all give mode 1.
enum PedalZone {
  /// Let go. Below H'24, which is mode 0 whatever the presence line says.
  released(0x00, 'released'),

  /// H'24-H'41. Mode 1, on the pass after the one that set the hold bit.
  touch(0x30, 'touched'),

  /// H'42-H'56. Mode 2 -- the only zone with a mode of its own that is
  /// reachable from standing still.
  slow(0x4C, 'slow'),

  /// H'57-H'63. Mode 3 while the three busy bytes are all non-zero, mode 1
  /// otherwise -- so mode 1 in practice.
  medium(0x5D, 'medium'),

  /// H'64-H'D1. Mode 4 or, in practice, mode 1.
  fast(0x9A, 'fast'),

  /// H'D2 up, the pedal to the floor. Mode 5 or, in practice, mode 1.
  floor(0xE8, 'full');

  const PedalZone(this.reading, this.label);

  /// What channel 2 is driven to for this zone.
  final int reading;

  final String label;
}

/// The pedal, wired to the two inputs the firmware reads it on.
class FootControl {
  /// The A/D channel the potentiometer is on.
  static const int pedalChannel = 2;

  /// The presence line: port 4's data register, bit 5.
  static const int gateDr = 0xFFFFC7;
  static const int gateBit = 5;

  /// Drive the A/D channel to an eight-bit reading. Set on attach.
  void Function(int channel, int value)? holdChannel;

  /// Hold the presence pin at a level. Set on attach.
  void Function(int addr, int bit, bool high)? holdPin;

  PedalZone _zone = PedalZone.released;
  bool _pluggedIn = true;

  /// How far the pedal is pressed. Writing it drives the channel.
  PedalZone get zone => _zone;
  set zone(PedalZone z) {
    _zone = z;
    apply();
  }

  /// Whether the pedal is plugged in at all. False holds P4 bit 5 low,
  /// which makes `pedal_scan` ignore the reading entirely.
  bool get pluggedIn => _pluggedIn;
  set pluggedIn(bool v) {
    _pluggedIn = v;
    apply();
  }

  /// True when the pedal is not being pressed.
  bool get isReleased => _zone == PedalZone.released;

  /// Lets the pedal go, which is where a machine waiting for work has it.
  void reset() => zone = PedalZone.released;

  /// Drives both inputs to match [zone] and [pluggedIn]. Called on every
  /// change and once on attach, so the pedal is already right when the
  /// firmware's bring-up takes its seven baseline A/D passes.
  void apply() {
    holdChannel?.call(pedalChannel, _zone.reading);
    holdPin?.call(gateDr, gateBit, _pluggedIn);
  }
}
