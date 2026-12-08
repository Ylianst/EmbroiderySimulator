import 'dart:typed_data';

import 'lcd.dart';

typedef TouchRanges = ({int xMin, int xMax, int yMin, int yMax});

/// Inverts the artista's four big-endian calibration floats in data flash.
/// Returns null when memory does not contain a usable calibration record.
TouchRanges? readFirmwareTouchRanges(int Function(int address) peek) {
  final data = ByteData(16);
  for (var i = 0; i < data.lengthInBytes; i++) {
    data.setUint8(i, peek(0x57FFA0 + i));
  }

  ({int start, int end})? axis(double scale, double offset, int lastPixel) {
    if (!scale.isFinite || scale == 0 || !offset.isFinite) return null;
    final start = -offset / scale;
    final end = (lastPixel - offset) / scale;
    if (!start.isFinite || !end.isFinite) return null;
    // Allow one ADC count of rounding at either end of the physical range.
    if (start < -1 || start > 256 || end < -1 || end > 256) return null;
    final first = start.round().clamp(0, 255);
    final last = end.round().clamp(0, 255);
    if (first == last) return null;
    return (start: first, end: last);
  }

  final x = axis(
    data.getFloat32(0, Endian.big),
    data.getFloat32(8, Endian.big),
    LcdFormat.width - 1,
  );
  final y = axis(
    data.getFloat32(4, Endian.big),
    data.getFloat32(12, Endian.big),
    LcdFormat.height - 1,
  );
  if (x == null || y == null) return null;
  return (xMin: x.start, xMax: x.end, yMin: y.start, yMax: y.end);
}
