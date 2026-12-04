import 'dart:convert';

/// One token of a line of API lock format 2: a value, or a `key=value`
/// fact.
final class LockToken {
  /// Creates a token of [value]; [key] for a fact.
  const LockToken(this.value, {this.key, this.isQuoted = false});

  /// The key of a `key=value` token; null for a positional one.
  final String? key;

  /// The value, unescaped.
  final String value;

  /// Whether the value was written as a JSON string.
  final bool isQuoted;
}

/// Writes and reads the tokens of API lock format 2: words separated by one
/// space, a value that is not a plain word written as a JSON string.
final class LockTokens {
  /// Creates the token rules.
  const LockTokens();

  /// [value] bare when it is a plain word, else quoted ([quote]).
  String write(String value) => _isBare(value) ? value : quote(value);

  /// The fact [key] with [value]: `key=value`.
  String fact(String key, String value) => '$key=${write(value)}';

  /// [value] as a JSON string with the characters `jsonEncode` leaves raw
  /// but a committed file must not hold (line separators, bidirectional
  /// controls) written as `\uXXXX`; lone surrogates are escaped by
  /// `jsonEncode`.
  static String quote(String value) => escapeUnsafe(jsonEncode(value));

  /// [json] with the characters a committed file must not hold (line
  /// separators, bidirectional controls) written as `\uXXXX`.
  static String escapeUnsafe(String json) => json.replaceAllMapped(
    _unsafe,
    (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
  );

  /// The tokens of [line] (without its indentation), the [lineNumber]th of
  /// the text. Throws a [FormatException] naming the line for an empty
  /// token or a JSON string that is not closed or not valid.
  List<LockToken> split(String line, int lineNumber) {
    final tokens = <LockToken>[];
    var at = 0;
    while (true) {
      final (token, end) = _token(line, at, lineNumber);
      tokens.add(token);
      if (end == line.length) return tokens;
      if (line[end] != ' ') throw _error(lineNumber, 'a space is missing');
      at = end + 1;
    }
  }

  /// The token that starts at [start] and the index just after it.
  (LockToken, int) _token(String line, int start, int lineNumber) {
    if (start >= line.length || line[start] == ' ') {
      throw _error(lineNumber, 'an empty token');
    }
    if (line[start] == '"') {
      final (value, end) = _string(line, start, lineNumber);
      return (LockToken(value, isQuoted: true), end);
    }
    var end = start;
    while (end < line.length && line[end] != ' ' && line[end] != '=') {
      if (line[end] == '"') throw _error(lineNumber, 'a quote inside a word');
      end++;
    }
    if (end == line.length || line[end] == ' ') {
      return (LockToken(line.substring(start, end)), end);
    }
    final key = line.substring(start, end);
    if (key.isEmpty) throw _error(lineNumber, 'a fact without a key');
    final (value, valueEnd) = _token(line, end + 1, lineNumber);
    if (value.key != null) throw _error(lineNumber, 'two "=" in one fact');
    return (
      LockToken(value.value, key: key, isQuoted: value.isQuoted),
      valueEnd,
    );
  }

  /// The JSON string that starts at [start], unescaped, and the index just
  /// after its closing quote.
  (String, int) _string(String line, int start, int lineNumber) {
    var end = start + 1;
    while (end < line.length && line[end] != '"') {
      end += line[end] == r'\' ? 2 : 1;
    }
    if (end >= line.length) throw _error(lineNumber, 'a quote is not closed');
    final Object? value;
    try {
      value = jsonDecode(line.substring(start, end + 1));
    } on FormatException catch (e) {
      throw _error(lineNumber, 'not a JSON string: ${e.message}');
    }
    return (value! as String, end + 1);
  }

  static FormatException _error(int lineNumber, String problem) =>
      FormatException('line $lineNumber: $problem');

  static bool _isBare(String value) =>
      value.isNotEmpty && !value.contains(_notBare);

  // Whitespace, a quote, an equals sign, a control, a line separator, a
  // bidirectional control or a surrogate (a lone one is not UTF-8).
  static final _notBare = RegExp(
    '[\\s"=\u0000-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028\u2029'
    '\u202a-\u202e\u2066-\u2069\ud800-\udfff]',
  );

  static final _unsafe = RegExp(
    '[\u007f-\u009f\u061c\u200e\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069]',
  );
}
