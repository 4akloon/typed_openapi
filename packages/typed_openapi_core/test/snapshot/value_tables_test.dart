import 'dart:convert';

import 'package:test/test.dart';
import 'package:typed_openapi_core/src/snapshot/api_snapshot.dart';
import 'package:typed_openapi_core/src/snapshot/value_tables.dart';

void main() {
  const values = {
    '"a"': SnapshotMember('a', MemberKind.value),
    '"b c"': SnapshotMember('bC', MemberKind.value),
  };

  test('two enums with the same values share a table', () {
    final tables = ValueTables();
    expect(tables.add(values), tables.add({...values}));
    expect(tables.tables, hasLength(1));
  });

  test('the same values with different names get two tables', () {
    final tables = ValueTables();
    final first = tables.add({'"a"': const SnapshotMember('a', .value)});
    final second = tables.add({'"a"': const SnapshotMember('first', .value)});
    expect(first, isNot(second));
    expect(tables.tables, hasLength(2));
  });

  test('a hash is 12 hex digits', () {
    expect(ValueTables().add(values), matches(RegExp(r'^[0-9a-f]{12}$')));
  });

  test('a value line is the raw JSON id and the name', () {
    expect(ValueTables.lineOf('"b c"', values['"b c"']!), '"b c" bC');
    expect(
      ValueTables.lineOf('1', const SnapshotMember('v1', .value)),
      '1 v1',
    );
  });

  test('a line separator in a value id is escaped', () {
    final line = ValueTables.lineOf(
      jsonEncode('a\u2028b'),
      const SnapshotMember('a', .value),
    );
    expect(line, startsWith(r'"a\u2028b"'));
  });

  test('the tables are sorted by hash', () {
    final tables = ValueTables()
      ..add(values)
      ..add({'"z"': const SnapshotMember('z', .value)});
    final hashes = tables.tables.keys.toList();
    expect(hashes, [...hashes]..sort());
  });
}
