import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'api_snapshot.dart';
import 'lock_tokens.dart';

/// The value tables of one client in API lock format 2: the values of
/// every enum written once per distinct set, named by a hash of their
/// lines.
final class ValueTables {
  /// Creates empty tables.
  ValueTables();

  final Map<String, Map<String, SnapshotMember>> _tables = {};
  final Map<String, String> _textByHash = {};

  static const _tokens = LockTokens();

  /// Adds the [values] of an enum, by id, and returns the hash of their
  /// table: the first 12 hex digits of the SHA-256 of its lines. Equal
  /// values share one table.
  ///
  /// Throws a [StateError] when two different tables get one hash.
  String add(Map<String, SnapshotMember> values) {
    final ids = values.keys.toList()..sort();
    final text = [for (final id in ids) lineOf(id, values[id]!)].join('\n');
    final hash = '${sha256.convert(utf8.encode(text))}'.substring(0, 12);
    final known = _textByHash[hash];
    if (known != null && known != text) {
      throw StateError('Two value tables have the hash $hash.');
    }
    _textByHash[hash] = text;
    _tables[hash] = {for (final id in ids) id: values[id]!};
    return hash;
  }

  /// The tables by hash, sorted by hash.
  Map<String, Map<String, SnapshotMember>> get tables => {
    for (final hash in _tables.keys.toList()..sort()) hash: _tables[hash]!,
  };

  /// The line of the value [id]: the id (already JSON, written as it is but
  /// for what [LockTokens.escapeUnsafe] escapes), its name, then its facts
  /// sorted by key.
  static String lineOf(String id, SnapshotMember value) {
    final keys = value.facts.keys.toList()..sort();
    return [
      LockTokens.escapeUnsafe(id),
      _tokens.write(value.name),
      for (final key in keys) _tokens.fact(key, value.facts[key]!),
    ].join(' ');
  }
}
