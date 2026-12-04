import 'dart:convert';

import 'api_snapshot.dart';
import 'lock_tokens.dart';
import 'lock_writer.dart';
import 'snapshot_defaults.dart';

/// Reads the text of API lock format 2 back into snapshots, restoring what
/// [LockWriter] left out ([SnapshotDefaults]).
final class LockReader {
  /// Creates the reader.
  const LockReader();

  static const _tokens = LockTokens();

  /// The snapshots of [text] by client name.
  ///
  /// Throws a [FormatException] whose message names the line of the first
  /// problem.
  Map<String, ApiSnapshot> read(String text) {
    final lines = text.split('\n');
    if (lines.first != LockWriter.header) {
      throw const FormatException(
        'line 1: expected "${LockWriter.header}"',
      );
    }
    final clients = <String, ApiSnapshot>{};
    _ClientDraft? client;
    for (var i = 1; i < lines.length; i++) {
      if (lines[i].isEmpty) continue;
      final number = i + 1;
      final indent = _indent(lines[i], number);
      final tokens = _tokens.split(lines[i].substring(indent), number);
      if (indent == 0 && _isWord(tokens.first, 'client')) {
        if (client != null) clients[client.name] = client.build();
        client = _ClientDraft(_clientName(tokens, number, clients));
      } else if (client == null) {
        throw _error(number, 'a line before any "client" line');
      } else {
        client.add(indent, tokens, number);
      }
    }
    if (client != null) clients[client.name] = client.build();
    return clients;
  }

  static int _indent(String line, int number) {
    var indent = 0;
    while (indent < line.length && line[indent] == ' ') {
      indent++;
    }
    if (indent != 0 && indent != 2 && indent != 4) {
      throw _error(number, 'an indentation of $indent spaces');
    }
    return indent;
  }

  static String _clientName(
    List<LockToken> tokens,
    int number,
    Map<String, ApiSnapshot> clients,
  ) {
    if (tokens.length != 2 || tokens[1].key != null) {
      throw _error(number, 'expected "client <name>"');
    }
    final name = tokens[1].value;
    if (clients.containsKey(name)) {
      throw _error(number, 'the client "$name" is written twice');
    }
    return name;
  }

  /// Whether [token] is the bare word [word].
  static bool _isWord(LockToken token, String word) =>
      token.key == null && !token.isQuoted && token.value == word;

  static FormatException _error(int number, String problem) =>
      FormatException('line $number: $problem');
}

/// A type as its line and member lines read it, before its value table is
/// known.
final class _TypeDraft {
  _TypeDraft(this.kind, this.name, this.line);

  final TypeKind kind;
  final String name;
  final int line;
  bool exhaustive = true;
  String? valuesHash;
  final Map<String, String> facts = {};
  final Map<String, SnapshotMember> members = {};
  String? lastTopMember;
}

/// One client being read: its types and its value tables.
final class _ClientDraft {
  _ClientDraft(this.name);

  final String name;
  final Map<String, _TypeDraft> _types = {};
  final Map<String, Map<String, SnapshotMember>> _tables = {};
  _TypeDraft? _type;
  Map<String, SnapshotMember>? _table;

  static const _defaults = SnapshotDefaults();

  /// Reads one line of the client, indented by [indent].
  void add(int indent, List<LockToken> tokens, int number) {
    switch (indent) {
      case 0 when LockReader._isWord(tokens.first, 'values'):
        _startTable(tokens, number);
      case 0:
        _startType(tokens, number);
      case 2 when _table != null:
        _addValue(tokens, number);
      case _:
        _addMember(tokens, number, isNested: indent == 4);
    }
  }

  /// The snapshot of the client, the value tables put into their enums.
  ApiSnapshot build() => ApiSnapshot({
    for (final MapEntry(:key, value: type) in _types.entries)
      key: SnapshotType(
        type.name,
        type.kind,
        exhaustive: type.exhaustive,
        facts: _defaults.restoredTypeFacts(type.kind, type.name, type.facts),
        members: switch (type.valuesHash) {
          null => type.members,
          final hash =>
            _tables[hash] ??
                (throw LockReader._error(type.line, 'no table "$hash"')),
        },
      ),
  });

  void _startTable(List<LockToken> tokens, int number) {
    if (tokens.length != 2 || tokens[1].key != null) {
      throw LockReader._error(number, 'expected "values <hash>"');
    }
    final hash = tokens[1].value;
    if (_tables.containsKey(hash)) {
      throw LockReader._error(number, 'the table "$hash" is written twice');
    }
    _table = _tables[hash] = {};
    _type = null;
  }

  void _startType(List<LockToken> tokens, int number) {
    final kind = TypeKind.values.asNameMap()[tokens.first.value];
    if (kind == null || tokens.first.key != null || tokens.first.isQuoted) {
      throw LockReader._error(
        number,
        'an unknown kind "${tokens.first.value}"',
      );
    }
    if (tokens.length < 3 || tokens[1].key != null || tokens[2].key != null) {
      throw LockReader._error(number, 'expected "<kind> <id> <name>"');
    }
    final type = _TypeDraft(kind, tokens[2].value, number);
    for (final token in tokens.skip(3)) {
      switch (token.key) {
        case null when LockReader._isWord(token, 'open'):
          type.exhaustive = false;
        case 'values':
          type.valuesHash = token.value;
        case final key?:
          type.facts[key] = token.value;
        case null:
          throw LockReader._error(number, 'an unexpected "${token.value}"');
      }
    }
    if (_types.containsKey(tokens[1].value)) {
      throw LockReader._error(number, 'the type is written twice');
    }
    _types[tokens[1].value] = type;
    _type = type;
    _table = null;
  }

  void _addValue(List<LockToken> tokens, int number) {
    if (tokens.length < 2 || tokens[0].key != null || tokens[1].key != null) {
      throw LockReader._error(number, 'expected "<value> <name>"');
    }
    final id = tokens[0].isQuoted
        ? jsonEncode(tokens[0].value)
        : tokens[0].value;
    _table![id] = SnapshotMember(
      tokens[1].value,
      .value,
      facts: _facts(tokens.skip(2), number),
    );
  }

  void _addMember(
    List<LockToken> tokens,
    int number, {
    required bool isNested,
  }) {
    final type = _type;
    final owner = isNested ? type?.lastTopMember : null;
    if (type == null || (isNested && owner == null)) {
      throw LockReader._error(number, 'a member before any type');
    }
    if (type.valuesHash != null) {
      throw LockReader._error(number, 'an enum keeps its values in a table');
    }
    final member = _MemberLine.read(tokens, number);
    final localId = member.localId;
    final kind =
        member.kind ?? _defaults.impliedKind(type.kind, isNested: isNested);
    final id = owner == null ? localId : '$owner/$localId';
    if (type.members.containsKey(id)) {
      throw LockReader._error(number, 'the member is written twice');
    }
    type.members[id] = SnapshotMember(
      member.name ?? localId,
      kind,
      owner: owner ?? member.owner,
      facts: _defaults.restoredFacts(kind, member.facts, localId),
    );
    if (!isNested) type.lastTopMember = id;
  }

  static Map<String, String> _facts(Iterable<LockToken> tokens, int number) => {
    for (final token in tokens)
      token.key ??
              (throw LockReader._error(
                number,
                'an unexpected "${token.value}"',
              )):
          token.value,
  };
}

/// The parts of a member line: its local id, the keys a member line writes
/// itself, and its facts.
final class _MemberLine {
  _MemberLine(this.localId);

  final String localId;
  String? name;
  MemberKind? kind;
  String? owner;
  final Map<String, String> facts = {};

  static _MemberLine read(List<LockToken> tokens, int number) {
    if (tokens.first.key != null) {
      throw LockReader._error(number, 'a member line starts with its id');
    }
    final line = _MemberLine(tokens.first.value);
    for (final token in tokens.skip(1)) {
      switch (token.key) {
        case 'name':
          line.name = token.value;
        case 'is':
          line.kind =
              MemberKind.values.asNameMap()[token.value] ??
              (throw LockReader._error(number, 'an unknown kind'));
        case 'owner':
          line.owner = token.value;
        case final key?:
          line.facts[key] = token.value;
        case null when LockReader._isWord(token, 'required'):
          line.facts['required'] = 'true';
        case null when !line.facts.containsKey('type'):
          line.facts['type'] = token.value;
        case null:
          throw LockReader._error(number, 'two types for one member');
      }
    }
    return line;
  }
}
