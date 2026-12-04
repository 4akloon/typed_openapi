import 'api_snapshot.dart';
import 'snapshot_identities.dart';

/// Keeps one documentation fingerprint per type of an [ApiSnapshot]: the
/// `doc` facts of the members move into the type's (lock format 2), so a
/// change of documentation is reported for the type, not the member.
final class SnapshotDocs {
  /// Creates the fold.
  const SnapshotDocs();

  /// [type] with no `doc` on its members and, when one of them had one, a
  /// type `doc` that fingerprints its own and theirs. A type whose members
  /// have no `doc` keeps its own, so folding a folded type changes nothing.
  SnapshotType fold(SnapshotType type) {
    final ids = type.members.keys.toList()..sort();
    final memberDocs = [
      for (final id in ids)
        if (type.members[id]!.facts['doc'] case final doc?) '$id=$doc',
    ];
    if (memberDocs.isEmpty) return type;
    final own = type.facts['doc'];
    return SnapshotType(
      type.name,
      type.kind,
      exhaustive: type.exhaustive,
      facts: {
        ...type.facts,
        'doc': SnapshotIdentities.doc([
          if (own != null) 'type=$own',
          ...memberDocs,
        ])!,
      },
      members: {
        for (final MapEntry(:key, :value) in type.members.entries)
          key: SnapshotMember(
            value.name,
            value.kind,
            owner: value.owner,
            facts: {...value.facts}..remove('doc'),
          ),
      },
    );
  }
}
