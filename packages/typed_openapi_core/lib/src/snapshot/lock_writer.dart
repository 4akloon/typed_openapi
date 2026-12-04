import 'api_snapshot.dart';
import 'lock_tokens.dart';
import 'snapshot_defaults.dart';
import 'value_tables.dart';

/// Writes snapshots as the text of API lock format 2: a line per type and
/// per member, the arguments of a method nested under it, the values of
/// enums in shared tables, and what can be derived left out
/// ([SnapshotDefaults]).
final class LockWriter {
  /// Creates the writer.
  const LockWriter();

  /// The first line of every format 2 text.
  static const header = 'typed_openapi lock 2';

  static const _tokens = LockTokens();
  static const _defaults = SnapshotDefaults();

  /// The text of [clients], by client name.
  ///
  /// Throws a [StateError] for a fact named as a member line's own keys
  /// ([SnapshotDefaults.reservedKeys]).
  String write(Map<String, ApiSnapshot> clients) {
    final lines = [header];
    for (final name in clients.keys.toList()..sort()) {
      lines
        ..add('client ${_tokens.write(name)}')
        ..addAll(_client(clients[name]!));
    }
    return '${lines.join('\n')}\n';
  }

  /// The lines of one client: its types, then its value tables.
  List<String> _client(ApiSnapshot snapshot) {
    final tables = ValueTables();
    final lines = <String>[];
    for (final id in snapshot.types.keys.toList()..sort()) {
      final type = snapshot.types[id]!;
      final hash = type.kind == .enumeration ? tables.add(type.members) : null;
      lines.add(_typeLine(id, type, hash));
      if (hash == null) lines.addAll(_members(type));
    }
    for (final MapEntry(key: hash, value: values) in tables.tables.entries) {
      lines.add('values $hash');
      for (final MapEntry(:key, :value) in values.entries) {
        lines.add('  ${ValueTables.lineOf(key, value)}');
      }
    }
    return lines;
  }

  String _typeLine(String id, SnapshotType type, String? hash) {
    final facts = _defaults.strippedTypeFacts(type);
    return [
      type.kind.name,
      _tokens.write(id),
      _tokens.write(type.name),
      if (!type.exhaustive) 'open',
      if (hash != null) 'values=$hash',
      for (final key in facts.keys.toList()..sort())
        _tokens.fact(key, facts[key]!),
    ].join(' ');
  }

  /// The member lines of [type]: each member in id order, followed by the
  /// members nested under it in id order.
  List<String> _members(SnapshotType type) {
    final nested = <String, List<String>>{};
    final top = <String>[];
    for (final id in type.members.keys.toList()..sort()) {
      final owner = _nestingOwner(type, id);
      if (owner == null) {
        top.add(id);
      } else {
        (nested[owner] ??= []).add(id);
      }
    }
    return [
      for (final id in top) ...[
        _memberLine(type, id, isNested: false),
        for (final child in nested[id] ?? const <String>[])
          _memberLine(type, child, isNested: true),
      ],
    ];
  }

  /// The owner [id] is nested under: an owner that is a member of [type]
  /// and whose id prefixes [id].
  static String? _nestingOwner(SnapshotType type, String id) {
    final owner = type.members[id]!.owner;
    if (owner == null || !id.startsWith('$owner/')) return null;
    return type.members.containsKey(owner) ? owner : null;
  }

  String _memberLine(SnapshotType type, String id, {required bool isNested}) {
    final member = type.members[id]!;
    final localId = isNested ? id.substring(member.owner!.length + 1) : id;
    final facts = _defaults.strippedFacts(member, localId);
    final memberType = facts.remove('type');
    final isRequired = facts['required'] == 'true';
    if (isRequired) facts.remove('required');
    final implied = _defaults.impliedKind(type.kind, isNested: isNested);
    final indent = isNested ? '    ' : '  ';
    return indent +
        [
          _tokens.write(localId),
          if (member.name != localId) _tokens.fact('name', member.name),
          if (member.kind != implied) 'is=${member.kind.name}',
          if (member.owner case final owner? when !isNested)
            _tokens.fact('owner', owner),
          ?_typeToken(memberType),
          if (isRequired) 'required',
          for (final key in facts.keys.toList()..sort())
            _tokens.fact(key, facts[key]!),
        ].join(' ');
  }

  /// The positional type token; a type that reads like the `required` flag
  /// is quoted.
  static String? _typeToken(String? type) => switch (type) {
    null => null,
    'required' => LockTokens.quote(type),
    final type => _tokens.write(type),
  };
}
