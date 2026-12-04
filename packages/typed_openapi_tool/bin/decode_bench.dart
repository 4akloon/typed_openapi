import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:typed_openapi_tool/src/bench/bench_row.dart';
import 'package:typed_openapi_tool/src/bench/decode_bench.dart';
import 'package:typed_openapi_tool/src/bench/decode_strategy.dart';

/// Measures how JSON bodies decode inline and in other isolates (the
/// choice of the 0.4.0 request pipeline). Without `--strategy` it runs each
/// strategy and size in a fresh process of its own and prints a table; with
/// it, it runs that one and prints its row as JSON.
Future<void> main(List<String> args) async {
  final options =
      (ArgParser()
            ..addOption('strategy')
            ..addOption('size')
            ..addOption('sizes', defaultsTo: '2048,32768,262144,2097152')
            ..addOption('runs', defaultsTo: '50'))
          .parse(args);
  final runs = int.parse(options.option('runs')!);
  if (options.option('strategy') case final strategy?) {
    final size = int.parse(options.option('size')!);
    final row = await DecodeBench(strategy, size, runs: runs).run();
    stdout.writeln(jsonEncode(row.toJson()));
    return;
  }
  stdout
    ..writeln(
      '| Size | Strategy | p50 ms | p95 ms | Main busy ms | Longest stall ms '
      '| Peak RSS MB |',
    )
    ..writeln('|---|---|---|---|---|---|---|');
  for (final size in options.option('sizes')!.split(',').map(int.parse)) {
    for (final strategy in DecodeStrategy.names) {
      final result = await Process.run(Platform.resolvedExecutable, [
        if (Platform.script.path.endsWith('.dart'))
          Platform.script.toFilePath(),
        '--strategy=$strategy',
        '--size=$size',
        '--runs=$runs',
      ]);
      if (result.exitCode != 0) {
        stderr.writeln('$strategy $size failed:\n${result.stderr}');
        exitCode = 1;
        continue;
      }
      final line = (result.stdout as String).trim().split('\n').last;
      final row = BenchRow.fromJson(jsonDecode(line) as Map<String, Object?>);
      stdout.writeln(row.toTableLine());
    }
  }
}
