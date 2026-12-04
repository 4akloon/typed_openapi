/// The measurements of one strategy over one body size.
final class BenchRow {
  /// Creates a row.
  const BenchRow({
    required this.strategy,
    required this.size,
    required this.p50,
    required this.p95,
    required this.mainBusy,
    required this.longestStall,
    required this.peakRss,
  });

  /// Reads a row that [toJson] wrote.
  factory BenchRow.fromJson(Map<String, Object?> json) => BenchRow(
    strategy: json['strategy']! as String,
    size: json['size']! as int,
    p50: Duration(microseconds: json['p50']! as int),
    p95: Duration(microseconds: json['p95']! as int),
    mainBusy: Duration(microseconds: json['mainBusy']! as int),
    longestStall: Duration(microseconds: json['longestStall']! as int),
    peakRss: json['peakRss']! as int,
  );

  /// The strategy's name.
  final String strategy;

  /// The body size in bytes.
  final int size;

  /// The median latency from the first chunk to the models.
  final Duration p50;

  /// The 95th percentile latency.
  final Duration p95;

  /// The median time per call the main isolate's event loop was held
  /// (`Heartbeat`).
  final Duration mainBusy;

  /// The median of each call's longest single hold of the event loop.
  final Duration longestStall;

  /// The peak resident set size of the process, in bytes.
  final int peakRss;

  /// The row as JSON, one line on a child's stdout.
  Map<String, Object?> toJson() => {
    'strategy': strategy,
    'size': size,
    'p50': p50.inMicroseconds,
    'p95': p95.inMicroseconds,
    'mainBusy': mainBusy.inMicroseconds,
    'longestStall': longestStall.inMicroseconds,
    'peakRss': peakRss,
  };

  /// The row as a line of a Markdown table: size, strategy, p50, p95,
  /// main-isolate time and longest stall in milliseconds, peak RSS in MB.
  String toTableLine() =>
      '| $size | $strategy | ${_ms(p50)} | ${_ms(p95)} | ${_ms(mainBusy)} | '
      '${_ms(longestStall)} | '
      '${(peakRss / (1024 * 1024)).toStringAsFixed(1)} |';

  static String _ms(Duration d) => (d.inMicroseconds / 1000).toStringAsFixed(2);
}
