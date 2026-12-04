import 'package:test/test.dart';
import 'package:typed_openapi_core/src/snapshot/api_snapshot.dart';
import 'package:typed_openapi_core/src/snapshot/snapshot_docs.dart';
import 'package:typed_openapi_core/src/snapshot/snapshot_identities.dart';

void main() {
  const docs = SnapshotDocs();

  SnapshotType model({
    String? doc,
    String? fieldDoc,
    bool deprecated = false,
  }) => SnapshotType(
    'Pet',
    TypeKind.model,
    facts: {'doc': ?doc},
    members: {
      'x': SnapshotMember(
        'x',
        MemberKind.field,
        facts: {
          'type': 'int',
          'doc': ?fieldDoc,
          if (deprecated) 'deprecated': 'true',
        },
      ),
    },
  );

  test('a member doc moves into the type doc', () {
    final folded = docs.fold(model(doc: 'aaa', fieldDoc: 'bbb'));
    expect(folded.members['x']!.facts, {'type': 'int'});
    expect(
      folded.facts['doc'],
      SnapshotIdentities.doc(['type=aaa', 'x=bbb']),
    );
  });

  test('a type with no documentation has no doc fact', () {
    expect(docs.fold(model()).facts, isEmpty);
  });

  test('a changed member doc changes the type doc', () {
    expect(
      docs.fold(model(fieldDoc: 'bbb')).facts['doc'],
      isNot(docs.fold(model(fieldDoc: 'ccc')).facts['doc']),
    );
  });

  test('deprecated stays on the member', () {
    final folded = docs.fold(model(fieldDoc: 'bbb', deprecated: true));
    expect(folded.members['x']!.facts['deprecated'], 'true');
  });

  test('folding twice changes nothing', () {
    final once = docs.fold(model(doc: 'aaa', fieldDoc: 'bbb'));
    final twice = docs.fold(once);
    expect(twice.facts, once.facts);
    expect(twice.members['x']!.facts, once.members['x']!.facts);
  });
}
