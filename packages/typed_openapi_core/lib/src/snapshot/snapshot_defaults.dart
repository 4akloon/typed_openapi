import 'api_snapshot.dart';

/// What API lock format 2 leaves out because it can be derived, and how it
/// is restored on reading: the writer and the reader share these rules, so
/// a snapshot reads back exactly as it was.
final class SnapshotDefaults {
  /// Creates the rules.
  const SnapshotDefaults();

  /// The keys a member line writes itself; no fact may use them.
  static const reservedKeys = {'name', 'is', 'owner'};

  /// The kind a member of an [owner] type has unless its line says
  /// otherwise; a member nested under another (an argument of a method) is
  /// a parameter.
  MemberKind impliedKind(TypeKind owner, {required bool isNested}) {
    if (isNested) return .parameter;
    return switch (owner) {
      .model || .parts => .field,
      .enumeration => .value,
      .union => .variant,
      .statusType => .statusCase,
      .eventUnion => .event,
      .group => .method,
      .root => .groupField,
    };
  }

  /// The facts of [member] without those [restoredFacts] gives back:
  /// `required` when false, `json` and `wire` when equal to [localId].
  ///
  /// Throws a [StateError] for a fact with a [reservedKeys] key: a bug of
  /// the snapshot builder.
  Map<String, String> strippedFacts(SnapshotMember member, String localId) {
    for (final key in member.facts.keys) {
      if (reservedKeys.contains(key)) {
        throw StateError('The member $localId has a fact named "$key".');
      }
    }
    final kind = member.kind;
    return {
      for (final MapEntry(:key, :value) in member.facts.entries)
        if (!_isDefault(kind, key, value, localId)) key: value,
    };
  }

  /// [facts] of a member of [kind] whose local id is [localId], with the
  /// facts [strippedFacts] left out put back.
  Map<String, String> restoredFacts(
    MemberKind kind,
    Map<String, String> facts,
    String localId,
  ) => {
    if (_carriesRequired(kind)) 'required': 'false',
    if (kind == .field) 'json': localId,
    if (kind == .parameter) 'wire': localId,
    ...facts,
  };

  /// The facts of [type] without the default helper names of an enum.
  Map<String, String> strippedTypeFacts(SnapshotType type) => {
    for (final MapEntry(:key, :value) in type.facts.entries)
      if (!(type.kind == .enumeration && value == _helper(type.name, key)))
        key: value,
  };

  /// [facts] of a type of [kind] named [name], with the facts
  /// [strippedTypeFacts] left out put back.
  Map<String, String> restoredTypeFacts(
    TypeKind kind,
    String name,
    Map<String, String> facts,
  ) => {
    if (kind == .enumeration) ...{
      'known': '${name}Known',
      'unknown': '${name}Unknown',
    },
    ...facts,
  };

  static bool _isDefault(
    MemberKind kind,
    String key,
    String value,
    String localId,
  ) => switch (key) {
    'required' => _carriesRequired(kind) && value == 'false',
    'json' => kind == .field && value == localId,
    'wire' => kind == .parameter && value == localId,
    _ => false,
  };

  static bool _carriesRequired(MemberKind kind) =>
      kind == .field || kind == .parameter || kind == .body;

  static String? _helper(String name, String key) => switch (key) {
    'known' => '${name}Known',
    'unknown' => '${name}Unknown',
    _ => null,
  };
}
