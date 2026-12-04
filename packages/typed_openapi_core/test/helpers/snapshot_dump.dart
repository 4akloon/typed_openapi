import 'package:typed_openapi_core/src/snapshot/api_snapshot.dart';

/// Everything [snapshot] holds as plain sorted maps, so two snapshots can
/// be compared with `equals` whatever their text.
Map<String, Object?> dumpSnapshot(ApiSnapshot snapshot) => {
  for (final id in snapshot.types.keys.toList()..sort())
    id: _type(snapshot.types[id]!),
};

Map<String, Object?> _type(SnapshotType type) => {
  'name': type.name,
  'kind': type.kind.name,
  'exhaustive': type.exhaustive,
  'facts': _sorted(type.facts),
  'members': {
    for (final id in type.members.keys.toList()..sort())
      id: {
        'name': type.members[id]!.name,
        'kind': type.members[id]!.kind.name,
        'owner': type.members[id]!.owner,
        'facts': _sorted(type.members[id]!.facts),
      },
  },
};

Map<String, String> _sorted(Map<String, String> facts) => {
  for (final key in facts.keys.toList()..sort()) key: facts[key]!,
};
