import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:meta/meta.dart';

import 'sse_block.dart';
import 'sse_message.dart';

/// Decodes a `text/event-stream` body into [SseBlock]s, following the WHATWG
/// HTML "Interpreting an event stream" rules; `SseDecoder` keeps the
/// messages of the blocks. See `SseDecoder` for the rules.
final class SseBlockDecoder extends StreamTransformerBase<List<int>, SseBlock> {
  /// Creates a decoder; each bound stream gets its own state, which starts
  /// from [lastEventId] and [retry].
  const SseBlockDecoder({
    this.lastEventId = '',
    this.retry,
    this.onComment,
    this.maxEventLength,
  });

  /// The last event id before the stream starts.
  final String lastEventId;

  /// The reconnection time before the stream starts.
  final Duration? retry;

  /// Called for each comment line (`: ping`), which is no block.
  final void Function()? onComment;

  /// The most characters one block may buffer (its data and the line being
  /// read), or null for no cap. A block that passes it is emitted at once
  /// with [SseBlock.isTooLarge], and the rest of it is dropped up to the
  /// next empty line.
  final int? maxEventLength;

  /// The most characters any block buffered, for tests.
  @visibleForTesting
  static int peakBuffered = 0;

  @override
  Stream<SseBlock> bind(Stream<List<int>> stream) => Stream.eventTransformed(
    // bind, not stream.transform: a Stream<Uint8List> (what Dio gives) does
    // not accept a transformer of List<int> at run time.
    const Utf8Decoder(allowMalformed: true).bind(stream),
    (out) => _SseSink(out, this),
  );
}

/// The parser state of one stream.
final class _SseSink implements EventSink<String> {
  _SseSink(this._out, SseBlockDecoder owner)
    : _lastEventId = owner.lastEventId,
      _retry = owner.retry,
      _onComment = owner.onComment,
      _cap = owner.maxEventLength;

  final EventSink<SseBlock> _out;
  final void Function()? _onComment;
  final int? _cap;
  // Past the cap: the rest of the block is dropped up to an empty line.
  bool _isDropping = false;
  bool _droppedLineHasText = false;
  final StringBuffer _line = StringBuffer();
  final StringBuffer _data = StringBuffer();
  bool _afterCr = false;
  bool _hasData = false;
  String _eventType = '';
  String _lastEventId;
  Duration? _retry;

  @override
  void add(String chunk) {
    // The Utf8Decoder in bind has already stripped a leading BOM; a second
    // U+FEFF is data (it becomes part of the field name).
    var start = 0;
    for (var i = start; i < chunk.length; i++) {
      final unit = chunk.codeUnitAt(i);
      if (unit == 0x0A && _afterCr) {
        _afterCr = false;
        start = i + 1;
      } else if (unit == 0x0A || unit == 0x0D) {
        _append(chunk, start, i);
        _endLine();
        start = i + 1;
        _afterCr = unit == 0x0D;
      } else {
        _afterCr = false;
      }
    }
    _append(chunk, start, chunk.length);
  }

  /// Adds the characters of [chunk] from [start] to [end] to the line, or
  /// drops them past the cap.
  void _append(String chunk, int start, int end) {
    if (start == end) return;
    if (_isDropping) {
      _droppedLineHasText = true;
      return;
    }
    final buffered = _data.length + _line.length + end - start;
    if (_cap case final cap? when buffered > cap) return _overflow();
    _line.write(chunk.substring(start, end));
    SseBlockDecoder.peakBuffered = max(SseBlockDecoder.peakBuffered, buffered);
  }

  /// Emits the block as too large and drops it.
  void _overflow() {
    _out.add(
      SseBlock(
        lastEventId: _lastEventId,
        retry: _retry,
        isTooLarge: true,
        message: SseMessage(
          event: _eventType.isEmpty ? 'message' : _eventType,
          data: '',
          id: _lastEventId,
          retry: _retry,
        ),
      ),
    );
    _line.clear();
    _data.clear();
    _hasData = false;
    _eventType = '';
    _isDropping = true;
    _droppedLineHasText = true;
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _out.addError(error, stackTrace);

  @override
  void close() => _out.close();

  void _endLine() {
    if (_isDropping) {
      _isDropping = _droppedLineHasText;
      _droppedLineHasText = false;
      return;
    }
    final line = _line.toString();
    _line.clear();
    if (line.isEmpty) return _dispatch();
    if (line.startsWith(':')) return _onComment?.call();
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        _eventType = value;
      case 'data':
        _data
          ..write(value)
          ..write('\n');
        _hasData = true;
      case 'id' when !value.contains('\u0000'):
        _lastEventId = value;
      case 'retry' when _digits.hasMatch(value):
        if (int.tryParse(value) case final millis? when millis <= _maxRetry) {
          _retry = Duration(milliseconds: millis);
        }
    }
  }

  void _dispatch() {
    if (!_hasData) {
      _eventType = '';
      _out.add(SseBlock(lastEventId: _lastEventId, retry: _retry));
      return;
    }
    final data = _data.toString();
    _out.add(
      SseBlock(
        lastEventId: _lastEventId,
        retry: _retry,
        message: SseMessage(
          event: _eventType.isEmpty ? 'message' : _eventType,
          data: data.substring(0, data.length - 1),
          id: _lastEventId,
          retry: _retry,
        ),
      ),
    );
    _data.clear();
    _hasData = false;
    _eventType = '';
  }

  /// The most milliseconds a retry may take: a [Duration] counts microseconds,
  /// and 2^53 of them (9007199254740 ms) is the largest count JavaScript
  /// holds exactly, so the same cap applies on every platform.
  static const int _maxRetry = 9007199254740;

  static final RegExp _digits = RegExp(r'^[0-9]+$');
}
