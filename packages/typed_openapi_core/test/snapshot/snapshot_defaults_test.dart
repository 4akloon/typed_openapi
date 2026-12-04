@TestOn('vm')
library;

import 'package:test/test.dart';
import 'package:typed_openapi_core/src/snapshot/api_snapshot.dart';
import 'package:typed_openapi_core/src/snapshot/snapshot_defaults.dart';

import '../helpers/snapshot_fixture.dart';

void main() {
  const defaults = SnapshotDefaults();

  test('stripping then restoring a fixture member gives its facts back', () {
    for (final name in ['petstore.yaml', 'wire.yaml', 'everything.yaml']) {
      for (final MapEntry(key: typeId, value: type) in snapshotOfFixture(
        name,
      ).types.entries) {
        for (final MapEntry(:key, value: member) in type.members.entries) {
          final owner = member.owner;
          final localId = owner != null && key.startsWith('$owner/')
              ? key.substring(owner.length + 1)
              : key;
          final restored = defaults.restoredFacts(
            member.kind,
            defaults.strippedFacts(member, localId),
            localId,
          );
          expect(restored, member.facts, reason: '$name $typeId $key');
        }
        final restoredType = defaults.restoredTypeFacts(
          type.kind,
          type.name,
          defaults.strippedTypeFacts(type),
        );
        expect(restoredType, type.facts, reason: '$name $typeId');
      }
    }
  });

  test('a field with its JSON key as id and required false keeps its type', () {
    const member = SnapshotMember(
      'code',
      MemberKind.field,
      facts: {'json': 'code', 'required': 'false', 'type': 'String?'},
    );
    expect(defaults.strippedFacts(member, 'code'), {'type': 'String?'});
  });

  test('an enum keeps known and unknown only when they differ', () {
    const plain = SnapshotType(
      'Status',
      TypeKind.enumeration,
      facts: {
        'kind': 'string',
        'known': 'StatusKnown',
        'unknown': 'StatusUnknown',
      },
    );
    expect(defaults.strippedTypeFacts(plain), {'kind': 'string'});
    const renamed = SnapshotType(
      'Status',
      TypeKind.enumeration,
      facts: {'kind': 'string', 'known': 'Known2', 'unknown': 'StatusUnknown'},
    );
    expect(defaults.strippedTypeFacts(renamed), {
      'kind': 'string',
      'known': 'Known2',
    });
  });

  test('a union keeps its unknown name', () {
    const union = SnapshotType(
      'Pet',
      TypeKind.union,
      facts: {'unknown': 'PetUnknown'},
    );
    expect(defaults.strippedTypeFacts(union), {'unknown': 'PetUnknown'});
  });

  test('a nested member is a parameter by default', () {
    expect(
      defaults.impliedKind(TypeKind.group, isNested: true),
      MemberKind.parameter,
    );
    expect(
      defaults.impliedKind(TypeKind.group, isNested: false),
      MemberKind.method,
    );
    expect(
      defaults.impliedKind(TypeKind.statusType, isNested: false),
      MemberKind.statusCase,
    );
  });
}
