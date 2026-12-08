/// The main sewing motor, and the shaft it turns.
///
/// Everything the firmware does to make the machine sew comes out of ITU
/// channel 4. `main_motor_speed_set` (H'20DA2E) writes the mark:
///
///     if (speed < 0x0A)          GRA4 = 0x2B98;                 // off
///     else if (GRB4 == 0x2B34)   GRA4 = 0x2B34 - (speed-1)*0x2B;
///     else                       GRA4 = 0x0E67 - (speed-1)*0x0E;
///
/// GRB4 is the millisecond -- H'2B34 is 11,060 states, one millisecond at
/// 11.0592 MHz -- so the channel is a one-kilohertz PWM and the on-time is
/// GRB4 minus GRA4. Below a demand of H'0A the mark is parked at H'2B98,
/// past the period, which is the motor off. The demand itself is H'11A84E,
/// copied from SPEED_TARGET (H'FFFEC8), whose range `speed_target_set`
/// gives as H'19 at the slowest that turns the motor at all and H'DC flat
/// out.
///
/// This model therefore reads the duty and nothing else. It does not look
/// at MOTOR_MODE or at any other firmware variable: the PWM registers are
/// what the hardware has, and a model that read the firmware's own idea of
/// what it was doing could never disagree with it, which is the only way a
/// model is useful.
///
/// WHAT IT DRIVES
///   * The three shaft sensors, through [NeedleShaft], stepping the code at
///     H'FFFEC0 through [phaseOrder] once a revolution. The firmware never
///     writes that code -- `sew_position_sense` only reads the sensors --
///     so without something turning the shaft every wait on a phase is a
///     wait for ever.
///   * A/D channel 3, the tacho. In MOTOR_MODE 1 `main_motor_service` wants
///     `adc_get_result(3) >= 0x32` or it decides the motor is stalled and
///     brakes to mode 4 after H'1388 milliseconds. That threshold is the
///     only thing the ROM says about this channel's scale, which is why the
///     whole turning range here sits above it -- see [tachoFloor].
///
/// THE BOBBIN WINDER TAKES THE DRIVE
/// On a real artista 180 the winder is driven by the same motor with the
/// handwheel declutched: the motor turns, the needle does not. MOTOR_MODE 5
/// is the winding state and `sew_phase_tick` leaves the phases alone in it.
/// So when [BobbinWinder] says it is engaged the shaft here does not turn,
/// however hard the PWM is driving. That is read off this simulator's own
/// winder switch, not off MOTOR_MODE.
///
/// WHAT IS A CHOICE AND NOT A FACT
/// Two things, both marked where they are defined: how fast a revolution is
/// for a given duty ([maxStitchesPerMinute]), and the tacho's scale. The
/// ROM fixes neither. Everything else here is read off the registers.
library;

import 'needle.dart';

/// The order the three sensors' eight codes come round in, as far as the
/// firmware pins it down.
///
/// The ROM never enumerates this -- it only ever waits for particular codes
/// -- so it has to be recovered from what it waits for. Four facts, each
/// from a routine that would not work otherwise:
///
///   1. **H'05 is immediately before H'01.** `sew_position_sense` captures
///      the stitch time with
///
///          if (REG8(0xFFFEC0) == 0x05 && code == 0x01) { ... }
///
///      comparing the code it is about to write against the one still
///      standing. Sampling once a millisecond, that can only fire if H'01
///      follows H'05 with nothing in between.
///
///   2. **H'06, then H'07, then H'05.** The settling sub-machine in
///      `module_state_machine` (H'114D65 steps 1, 2 and 3) waits for H'06,
///      then for H'07, then for H'05, each step advancing the moment its
///      code arrives. Those three are in that rotational order.
///
///   3. **H'06 arms and H'04 fires**, and **H'01 arms and H'02 fires.**
///      MOTOR_MODE 3 in `main_motor_service` is the hunt for a stopping
///      place, and it does it twice over: one pair sets a bit at H'06 and
///      brakes when H'04 comes up, the other sets a bit at H'01 and brakes
///      at H'02. An arm-then-fire pair is adjacent -- a gap would let the
///      brake land somewhere else.
///
///   4. H'04 and H'06 are the stop position, which is the authority
///      [stopCodes] rests on, and fact 3 has them next to each other.
///
///   5. **The four phase bodies each cover one arc.** The millisecond
///      service dispatches on the code through a jump table at H'20A748,
///      and the eight bodies between them call only four different sets of
///      the auxiliary motors' demand routines:
///
///          codes 0, 1, 2  ->  H'20A652, H'20A5BE, H'20A6BA
///          codes 3, 5     ->  H'20A6BA
///          codes 4, 6     ->  H'20A61A, H'20A568, H'20A6BA
///          code  7        ->  H'20A568, H'20A6BA
///
///      which is to say: hook position and feed may move in one group,
///      nothing but the thread tension in another, hook width and the
///      needle's sideways position in a third, and the needle alone in the
///      fourth. That is an interlock table -- which motors it is safe to
///      move at which part of the stroke -- and an interlock is over a
///      continuous arc of the revolution, not over scattered sectors.
///
/// Facts 1 to 4 leave twelve possible cycles. Fact 5 leaves exactly one of
/// those twelve, which is this:
///
///     H'06  H'04 | H'07 | H'03  H'05 | H'01  H'02  H'00
///     \__ hook width,  \__ needle   \__ thread   \__ hook position
///         needle           alone         only          and feed
///
/// The four arcs tile the revolution in order and nothing is left over.
/// test/main_motor_test.dart does that count rather than taking it on
/// trust, and takes all five facts out of the image as bytes rather than
/// off the reconstruction, whose comments have been wrong before.
///
/// WHAT THIS STILL DOES NOT SAY
/// Which arc is the needle at the top of its stroke and which at the
/// bottom. The firmware fixes the order and not the phase; [NeedlePosition]
/// says the same thing about the two codes it names.
const List<int> defaultPhaseOrder = [
  0x06, 0x04, // hook width and the needle's sideways position may move
  0x07, //       the needle alone
  0x03, 0x05, // nothing but the thread tension
  0x01, 0x02, 0x00, // hook position and the feed
];

/// Stitches a minute at the fastest the firmware will ask for, demand H'DC.
///
/// A CHOICE, not a fact: the ROM has no idea how fast its motor actually
/// turns, and nothing in it could tell us. The artista 180's own published
/// maximum is a thousand stitches a minute, which is what this is. Changing
/// it changes how long a seam takes and nothing else.
const double maxStitchesPerMinute = 1000;

/// The lowest demand `main_motor_speed_set` treats as the motor on.
const int demandOff = 0x0A;

/// What the tacho reads at the slowest the shaft turns at all.
///
/// A CHOICE in its value, but not in its shape. `main_motor_service` in
/// MOTOR_MODE 1 reads channel 3 and takes anything from H'32 up as "still
/// turning"; below that it counts to H'1388 milliseconds and brakes. That
/// one threshold is everything the ROM says about this channel, so the
/// model puts its whole turning range above it rather than inventing a
/// calibration the firmware could then disagree with.
const int tachoFloor = 0x40;

/// The sewing motor and the shaft it turns.
class MainMotor {
  /// ITU channel 4, the PWM.
  static const int pwmChannel = 4;

  /// A/D channel 3, the tacho.
  static const int tachoChannel = 3;

  /// The millisecond period `main_motor_speed_set` works back from, and the
  /// mark it parks past it to mean off.
  static const int sewingPeriod = 0x2B34;
  static const int markOff = 0x2B98;

  /// The order the eight codes come round in. Settable so that the
  /// derivation in [defaultPhaseOrder] can be re-run, or a different disc
  /// tried, without touching the code.
  List<int> phaseOrder = List.of(defaultPhaseOrder);

  /// Where in [phaseOrder] the shaft is standing.
  int phase = 0;

  /// Reads the PWM's mark and period, and whether its channel is running.
  /// Set on attach.
  int Function()? readMark;
  int Function()? readPeriod;
  bool Function()? readRunning;

  /// Puts the three shaft sensors at a code. Set on attach.
  void Function(int code)? driveCode;

  /// Drives an A/D channel to an eight-bit reading. Set on attach.
  void Function(int channel, int value)? holdChannel;

  /// Whether the bobbin winder has taken the drive. Set on attach; a null
  /// answer is taken as "no winder, so the shaft gets it".
  bool Function()? winderHasDrive;

  /// Revolutions completed since the last [resetCount] -- one revolution is
  /// one stitch.
  int stitches = 0;

  /// How far through the current phase the shaft is, 0 to 1. Kept so that a
  /// slow shaft advances smoothly rather than in whole phases.
  double _within = 0;

  /// The cycle count the last [tick] was given. [tick] takes a running
  /// total, as [Itu.tick] does, so this is the baseline the next interval
  /// is measured from.
  int _lastCycles = 0;

  int? _pwmMark, _pwmPeriod;
  double _pwmDuty = 0;
  int _pwmDemand = 0;
  double? _tachoDuty, _rateDuty, _rateHz;
  int _tachoValue = 0;
  double _rateValue = 0;

  /// The demand recovered from the PWM on the last tick, H'00 when off.
  int demand = 0;

  /// What the shaft is doing, in stitches a minute. Zero when it is still.
  double get stitchesPerMinute =>
      demand < demandOff ? 0 : maxStitchesPerMinute * duty / _fullDuty;

  /// The duty the PWM is running at, 0 to 1.
  double duty = 0;

  /// The duty at demand H'DC, which is what [maxStitchesPerMinute] is the
  /// speed of: (0xDC - 1) * 0x2B out of the H'2B34 period.
  static final double _fullDuty = (0xDC - 1) * 0x2B / sewingPeriod;

  /// True when the shaft is turning -- the PWM is on and the winder has not
  /// taken the drive.
  bool get turning => demand >= demandOff && !(winderHasDrive?.call() ?? false);

  /// The code the three sensors are presenting.
  int get code => phaseOrder[phase % phaseOrder.length];

  /// Puts the shaft back at the start of its order and forgets the count.
  /// Not called on a CPU reset: resetting the processor does not move a
  /// shaft.
  void resetCount() => stitches = 0;

  /// Reads the PWM and advances the shaft to [cycles].
  ///
  /// Takes a running total rather than an interval, like the ITU. An
  /// interval that spans a stretch where the motor was off is simply not
  /// counted: the baseline moves on either way, so a long idle cannot come
  /// back as a sudden lurch the first time the motor starts.
  void tick(int cycles) {
    final elapsed = cycles - _lastCycles;
    _lastCycles = cycles;

    final mark = readMark?.call() ?? markOff;
    final period = readPeriod?.call() ?? sewingPeriod;
    final running = readRunning?.call() ?? false;

    if (!running || period <= 0 || mark >= period) {
      duty = 0;
      demand = 0;
      holdChannel?.call(tachoChannel, 0);
      return;
    }

    if (_pwmMark != mark || _pwmPeriod != period) {
      _pwmDuty = (period - mark) / period;
      // The two scales are the periods main_motor_speed_set works back from.
      final step = period == sewingPeriod ? 0x2B : 0x0E;
      _pwmDemand = ((period - mark) / step).round() + 1;
      _pwmMark = mark;
      _pwmPeriod = period;
    }
    duty = _pwmDuty;
    demand = _pwmDemand;

    if (!turning) {
      // The winder has the drive: the motor turns, the shaft does not, and
      // the tacho still reads the motor.
      holdChannel?.call(tachoChannel, _tacho());
      return;
    }

    holdChannel?.call(tachoChannel, _tacho());

    if (elapsed <= 0) return;

    // One revolution is one stitch, and the order has eight phases in it.
    final cyclesPerStitch = _cyclesPerStitch;
    if (cyclesPerStitch <= 0) return;
    final phases = phaseOrder.length;
    final advance = elapsed / cyclesPerStitch * phases;

    _within += advance;
    while (_within >= 1) {
      _within -= 1;
      phase++;
      if (phase >= phases) {
        phase = 0;
        stitches++;
      }
    }
    driveCode?.call(code);
  }

  /// States per revolution at the current duty.
  double get _cyclesPerStitch {
    if (demand < demandOff) return 0;
    if (_rateDuty != duty || _rateHz != cpuHz) {
      final spm = stitchesPerMinute;
      _rateValue = spm <= 0 ? 0 : cpuHz * 60 / spm;
      _rateDuty = duty;
      _rateHz = cpuHz;
    }
    return _rateValue;
  }

  /// The clock the shaft's speed is reckoned against. The artista 180 runs
  /// at 11.0592 MHz, which is also what the GRB4 period of H'2B34 is a
  /// millisecond of.
  double cpuHz = 11059200;

  /// The tacho reading for the current duty: the whole turning range above
  /// the firmware's own H'32 threshold. See [tachoFloor].
  int _tacho() {
    if (_tachoDuty != duty) {
      final frac = (duty / _fullDuty).clamp(0.0, 1.0);
      _tachoValue =
          (tachoFloor + (0xFF - tachoFloor) * frac).round().clamp(0, 0xFF);
      _tachoDuty = duty;
    }
    return _tachoValue;
  }

  /// Drives the sensors and the tacho to match where the shaft is standing.
  /// Called once on attach so the firmware's bring-up sees a real shaft.
  void apply() {
    driveCode?.call(code);
    holdChannel?.call(tachoChannel, turning ? _tacho() : 0);
  }

  /// Puts the shaft at the phase whose code is [c], if the order has one.
  /// Used by the manual needle control so that turning the handwheel and
  /// then starting the motor carries on from where the needle was left.
  bool seekCode(int c) {
    final i = phaseOrder.indexOf(c);
    if (i < 0) return false;
    phase = i;
    _within = 0;
    return true;
  }
}

/// The codes the shaft order must contain, which is all eight of them. Kept
/// here rather than in a test so that a hand-set [MainMotor.phaseOrder] can
/// be checked against it.
bool isCompleteOrder(List<int> order) {
  if (order.length != 8) return false;
  return Set<int>.of(order).length == 8 &&
      order.every((c) => c >= 0 && c <= 7);
}

/// The four sets of demand routines the eight phase bodies call, read off
/// the jump table at H'20A748 -- fact 5 on [defaultPhaseOrder]. Codes the
/// firmware treats alike are in the same group.
const List<List<int>> phaseGroups = [
  [0x00, 0x01, 0x02], // hook position, feed, thread
  [0x03, 0x05], //       thread only
  [0x04, 0x06], //       hook width, needle, thread
  [0x07], //             needle, thread
];

/// Whether every group of [phaseGroups] is one unbroken arc of [order] read
/// as a cycle -- fact 5. An interlock covers a stretch of the revolution,
/// not sectors scattered round it.
bool keepsPhaseGrouping(List<int> order) {
  if (!isCompleteOrder(order)) return false;
  final n = order.length;
  for (final group in phaseGroups) {
    final at = {for (final c in group) order.indexOf(c)};
    var found = false;
    for (var start = 0; start < n && !found; start++) {
      final arc = {for (var k = 0; k < group.length; k++) (start + k) % n};
      if (arc.length == at.length && arc.containsAll(at)) found = true;
    }
    if (!found) return false;
  }
  return true;
}

/// Whether [order], read as a cycle, keeps every ordering the firmware
/// forces. The first four facts are set out on [defaultPhaseOrder]; this is
/// them written down so that both the model and its test can ask. Fact 5 is
/// [keepsPhaseGrouping], kept apart because it is a different kind of
/// evidence -- what the firmware does in a phase rather than what it waits
/// for.
bool keepsFirmwareOrder(List<int> order) {
  if (!isCompleteOrder(order)) return false;
  int at(int code) => order.indexOf(code);
  bool adjacent(int a, int b) => (at(a) + 1) % order.length == at(b);
  // 1. the stitch capture: H'05 then H'01, nothing in between.
  if (!adjacent(0x05, 0x01)) return false;
  // 3. the two arm-and-fire pairs in MOTOR_MODE 3.
  if (!adjacent(0x06, 0x04)) return false;
  if (!adjacent(0x01, 0x02)) return false;
  // 2. H'06, then H'07, then H'05, going round.
  final from6 = [
    for (var i = 1; i < order.length; i++) order[(at(0x06) + i) % order.length]
  ];
  if (from6.indexOf(0x07) > from6.indexOf(0x05)) return false;
  return true;
}
