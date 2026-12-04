import 'dart:io';

import 'bench_body.dart';
import 'bench_row.dart';
import 'decode_strategy.dart';
import 'heartbeat.dart';

/// Runs one decode strategy over one body size and measures it.
final class DecodeBench {
  /// Creates a run of [strategy] over a body of [size] bytes: [warmup]
  /// calls are not measured, then [runs] calls are.
  const DecodeBench(
    this.strategy,
    this.size, {
    this.runs = 50,
    this.warmup = 5,
  });

  /// The strategy's name (`DecodeStrategy.names`).
  final String strategy;

  /// The body size in bytes.
  final int size;

  /// The measured calls.
  final int runs;

  /// The calls before measuring, so the code is warm.
  final int warmup;

  /// Measures the strategy; the peak RSS is that of the whole process, so
  /// run one bench per process.
  Future<BenchRow> run() async {
    final decoder = DecodeStrategy.named(strategy);
    await decoder.start();
    final body = BenchBody.of(size);
    final latencies = <Duration>[];
    final busy = <Duration>[];
    final stalls = <Duration>[];
    for (var i = 0; i < warmup + runs; i++) {
      final heartbeat = Heartbeat()..start();
      final clock = Stopwatch()..start();
      await decoder.decode(BenchBody.chunks(body));
      clock.stop();
      final held = heartbeat.stop();
      if (i < warmup) continue;
      latencies.add(clock.elapsed);
      busy.add(held.busy);
      stalls.add(held.longest);
    }
    decoder.close();
    return BenchRow(
      strategy: strategy,
      size: size,
      p50: _percentile(latencies, 50),
      p95: _percentile(latencies, 95),
      mainBusy: _percentile(busy, 50),
      longestStall: _percentile(stalls, 50),
      peakRss: ProcessInfo.maxRss,
    );
  }

  static Duration _percentile(List<Duration> values, int percent) {
    final sorted = [...values]..sort();
    final index = ((sorted.length - 1) * percent / 100).round();
    return sorted[index];
  }
}
