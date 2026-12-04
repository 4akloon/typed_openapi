import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'chunk_parser.dart';

/// How a chunk crosses into the decoding isolate.
enum ChunkTransfer {
  /// `SendPort.send` of the `Uint8List` (a copy on send).
  sendPort,

  /// `TransferableTypedData` (a copy into it, none on receipt).
  transferable,
}

/// One way of decoding a JSON body into models, measured by `DecodeBench`.
///
/// Throwaway prototypes that record how the strategy of the request
/// pipeline (0.4.0) was chosen; the client does not use them.
sealed class DecodeStrategy {
  const DecodeStrategy();

  /// The strategy named [name]: `inline`, `spawn-send`, `spawn-ttd`,
  /// `worker-send` or `worker-ttd`.
  static DecodeStrategy named(String name) => switch (name) {
    'inline' => const InlineStrategy(),
    'spawn-send' => const SpawnPerCallStrategy(.sendPort),
    'spawn-ttd' => const SpawnPerCallStrategy(.transferable),
    'worker-send' => WorkerStrategy(.sendPort),
    'worker-ttd' => WorkerStrategy(.transferable),
    _ => throw ArgumentError.value(name, 'strategy'),
  };

  /// Every strategy name, in the order the table lists them.
  static const names = [
    'inline',
    'spawn-send',
    'spawn-ttd',
    'worker-send',
    'worker-ttd',
  ];

  /// Prepares the strategy (a worker spawns its isolate).
  Future<void> start() async {}

  /// Decodes [chunks] into models.
  Future<List<Object?>> decode(Stream<Uint8List> chunks);

  /// Releases what [start] made.
  void close() {}

  /// Sends [chunks] to [port] as [transfer] says, then `done`.
  static Future<void> send(
    Stream<Uint8List> chunks,
    SendPort port,
    ChunkTransfer transfer,
  ) async {
    await for (final chunk in chunks) {
      port.send(switch (transfer) {
        .sendPort => chunk,
        .transferable => TransferableTypedData.fromList([chunk]),
      });
    }
    port.send(ChunkParser.done);
  }
}

/// Parsing and decoding on the main isolate, from the chunks as they come.
final class InlineStrategy extends DecodeStrategy {
  /// Creates the strategy.
  const InlineStrategy();

  @override
  Future<List<Object?>> decode(Stream<Uint8List> chunks) async {
    final parser = ChunkParser();
    await for (final chunk in chunks) {
      parser.add(chunk);
    }
    return parser.close();
  }
}

/// An isolate spawned per call, which returns the models with
/// `Isolate.exit` (no copy back).
final class SpawnPerCallStrategy extends DecodeStrategy {
  /// Creates the strategy with [transfer].
  const SpawnPerCallStrategy(this.transfer);

  /// How chunks cross.
  final ChunkTransfer transfer;

  @override
  Future<List<Object?>> decode(Stream<Uint8List> chunks) async {
    final reply = ReceivePort();
    final messages = StreamIterator<Object?>(reply);
    await Isolate.spawn(_entry, reply.sendPort);
    await messages.moveNext();
    final inbox = messages.current! as SendPort;
    await DecodeStrategy.send(chunks, inbox, transfer);
    await messages.moveNext();
    final models = messages.current! as List<Object?>;
    reply.close();
    return models;
  }

  static void _entry(SendPort reply) {
    final inbox = ReceivePort();
    final parser = ChunkParser();
    reply.send(inbox.sendPort);
    inbox.listen((message) {
      if (!parser.take(message)) return;
      Isolate.exit(reply, parser.close());
    });
  }
}

/// One long-lived isolate; the models of each call are sent back (a copy).
final class WorkerStrategy extends DecodeStrategy {
  /// Creates the strategy with [transfer].
  WorkerStrategy(this.transfer);

  /// How chunks cross.
  final ChunkTransfer transfer;

  // Set by start, before decode is called.
  late final SendPort _inbox;
  late final Isolate _isolate;

  @override
  Future<void> start() async {
    final ready = ReceivePort();
    _isolate = await Isolate.spawn(_entry, ready.sendPort);
    _inbox = await ready.first as SendPort;
  }

  @override
  Future<List<Object?>> decode(Stream<Uint8List> chunks) async {
    final reply = ReceivePort();
    _inbox.send(reply.sendPort);
    await DecodeStrategy.send(chunks, _inbox, transfer);
    return await reply.first as List<Object?>;
  }

  @override
  void close() => _isolate.kill();

  static void _entry(SendPort ready) {
    final inbox = ReceivePort();
    ready.send(inbox.sendPort);
    SendPort? reply;
    var parser = ChunkParser();
    inbox.listen((message) {
      if (message case final SendPort port) {
        reply = port;
        parser = ChunkParser();
      } else if (parser.take(message)) {
        reply?.send(parser.close());
      }
    });
  }
}
