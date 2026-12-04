import 'dart:convert';

import 'package:typed_openapi_core/src/snapshot/api_snapshot.dart';

/// Writes snapshots as `typed_openapi.lock` format 1, as 0.3.x did: the
/// encoder the core had before format 2, kept to test reading old locks.
final class Format1Text {
  /// Creates the writer.
  const Format1Text();

  /// The version of the format.
  static const version = 1;

  /// The text of [clients], by client name.
  String encode(Map<String, ApiSnapshot> clients) {
    final out = StringBuffer('{\n  "version": $version,\n  "clients": {');
    final names = clients.keys.toList()..sort();
    for (final (i, name) in names.indexed) {
      out.write('${i == 0 ? '' : ','}\n    ${_encode(name)}: {');
      final types = clients[name]!.types;
      final ids = types.keys.toList()..sort();
      for (final (j, id) in ids.indexed) {
        out
          ..write('${j == 0 ? '' : ','}\n      ${_encode(id)}: ')
          ..write(_type(types[id]!));
      }
      out.write(ids.isEmpty ? '}' : '\n    }');
    }
    out.write(names.isEmpty ? '}\n}\n' : '\n  }\n}\n');
    return '$out';
  }

  static final _unsafe = RegExp(
    '[\u007f-\u009f\u061c\u200e\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069]',
  );

  /// [value] as JSON with the characters `jsonEncode` leaves raw but a
  /// committed file must not hold (line separators, bidirectional controls)
  /// written as `\uXXXX`; lone surrogates are escaped by `jsonEncode`.
  static String _encode(Object? value) => jsonEncode(value).replaceAllMapped(
    _unsafe,
    (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
  );

  String _type(SnapshotType type) {
    final lines = [
      '"name": ${_encode(type.name)}',
      '"kind": ${_encode(type.kind.name)}',
      if (!type.exhaustive) '"exhaustive": false',
      if (type.facts.isNotEmpty) '"facts": ${_encode(_sorted(type.facts))}',
      if (type.members.isNotEmpty) '"members": ${_members(type.members)}',
    ];
    return '{\n        ${lines.join(',\n        ')}\n      }';
  }

  String _members(Map<String, SnapshotMember> members) {
    final ids = members.keys.toList()..sort();
    final lines = [
      for (final id in ids) '${_encode(id)}: ${_encode(_member(members[id]!))}',
    ];
    return '{\n          ${lines.join(',\n          ')}\n        }';
  }

  static Map<String, Object?> _member(SnapshotMember member) => {
    'name': member.name,
    'kind': member.kind.name,
    'owner': ?member.owner,
    if (member.facts.isNotEmpty) 'facts': _sorted(member.facts),
  };

  static Map<String, String> _sorted(Map<String, String> facts) => {
    for (final key in facts.keys.toList()..sort()) key: facts[key]!,
  };
}
