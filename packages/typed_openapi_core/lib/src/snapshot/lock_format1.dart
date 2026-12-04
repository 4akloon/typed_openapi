import 'dart:convert';

import 'api_snapshot.dart';
import 'snapshot_docs.dart';
import 'snapshot_text.dart';

/// Reads `typed_openapi.lock` format 1, the JSON 0.3.x wrote, so a lock
/// committed before 0.4.0 still reads; `generate` writes format 2
/// ([SnapshotText]) the next time it records a snapshot.
final class LockFormat1 {
  /// Creates the reader.
  const LockFormat1();

  /// The version of the format.
  static const version = 1;

  /// The snapshots of [text] by client name, the documentation of each
  /// type folded as format 2 keeps it ([SnapshotDocs]).
  ///
  /// Throws a [FormatException] when [text] is not JSON of this format.
  Map<String, ApiSnapshot> decode(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException catch (e) {
      throw FormatException('not JSON: ${e.message}');
    }
    if (json case {
      'version': version,
      'clients': final Map<String, Object?> clients,
    }) {
      return {
        for (final MapEntry(:key, :value) in clients.entries)
          key: ApiSnapshot({
            for (final MapEntry(key: id, value: type) in _types(
              _map(value, key),
            ).entries)
              id: const SnapshotDocs().fold(type),
          }),
      };
    }
    throw const FormatException(
      'expected an object with "version": $version and "clients"',
    );
  }

  static Map<String, SnapshotType> _types(Map<String, Object?> json) => {
    for (final MapEntry(:key, :value) in json.entries)
      key: switch (value) {
        {
              'name': final String name,
              'kind': final String kind,
            } &&
            final Map<String, Object?> type =>
          SnapshotType(
            name,
            _enum(TypeKind.values, kind, key),
            exhaustive: _exhaustive(type['exhaustive'], key),
            facts: _facts(type['facts'], key),
            members: {
              for (final MapEntry(key: id, :value) in _map(
                type['members'],
                key,
              ).entries)
                id: _memberOf(value, '$key $id'),
            },
          ),
        _ => throw FormatException('type "$key" has no name or kind'),
      },
  };

  static bool _exhaustive(Object? json, String at) => switch (json) {
    null => true,
    final bool value => value,
    _ => throw FormatException('"exhaustive" of "$at" is not a bool'),
  };

  static SnapshotMember _memberOf(Object? json, String at) => switch (json) {
    {'name': final String name, 'kind': final String kind} &&
        final Map<String, Object?> member =>
      SnapshotMember(
        name,
        _enum(MemberKind.values, kind, at),
        owner: switch (member['owner']) {
          final String owner => owner,
          null => null,
          _ => throw FormatException('member "$at" has an owner not a string'),
        },
        facts: _facts(member['facts'], at),
      ),
    _ => throw FormatException('member "$at" has no name or kind'),
  };

  static Map<String, String> _facts(Object? json, String at) => {
    for (final MapEntry(:key, :value) in _map(json, at).entries)
      key: value is String
          ? value
          : throw FormatException('fact "$key" of "$at" is not a string'),
  };

  /// [json] as an object; an absent one is empty.
  static Map<String, Object?> _map(Object? json, String at) => switch (json) {
    null => const {},
    final Map<String, Object?> map => map,
    _ => throw FormatException('"$at" is not an object'),
  };

  static T _enum<T extends Enum>(List<T> values, String name, String at) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    throw FormatException('"$at" has an unknown kind "$name"');
  }
}
