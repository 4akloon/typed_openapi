/// Tells which JSON numbers read as a Dart [int].
final class JsonIntegers {
  const JsonIntegers._();

  /// The largest magnitude up to which every whole double is exactly an
  /// integer: 2^53. No int literal beyond it may appear here, since it
  /// would not work in JavaScript.
  static const int maxSafe = 9007199254740992;

  /// [value] as an [int], or null when it is not one.
  ///
  /// An [int] is itself. A whole double of magnitude at most [maxSafe] is
  /// accepted too (`1.0`, `1e3`): servers in languages without an integer
  /// type write integers that way. A fraction, a larger magnitude (which may
  /// have lost digits) and a value that is not finite are not integers.
  static int? of(Object? value) => switch (value) {
    final int number => number,
    final double number
        when number.isFinite &&
            number == number.truncateToDouble() &&
            number.abs() <= maxSafe =>
      number.toInt(),
    _ => null,
  };
}
