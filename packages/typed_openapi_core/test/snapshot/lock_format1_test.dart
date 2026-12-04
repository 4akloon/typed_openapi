@TestOn('vm')
library;

import 'package:test/test.dart';
import 'package:typed_openapi_core/src/snapshot/api_snapshot.dart';
import 'package:typed_openapi_core/src/snapshot/snapshot_docs.dart';
import 'package:typed_openapi_core/src/snapshot/snapshot_text.dart';

import '../helpers/format1_text.dart';
import '../helpers/snapshot_dump.dart';
import '../helpers/snapshot_fixture.dart';

void main() {
  const format1 = Format1Text();
  const codec = SnapshotText();

  test('a format 1 lock reads as the snapshot of the same API', () {
    final petstore = snapshotOfFixture('petstore.yaml');
    final read = codec.decode(format1.encode({'a': petstore}))['a']!;
    expect(dumpSnapshot(read), dumpSnapshot(petstore));
  });

  test('the member docs of a format 1 lock fold into the type', () {
    const unfolded = ApiSnapshot({
      '#/m': SnapshotType(
        'M',
        .model,
        facts: {'doc': 'aaaaaaaaaaaa'},
        members: {
          'x': SnapshotMember(
            'x',
            .field,
            facts: {'doc': 'bbbbbbbbbbbb', 'type': 'int'},
          ),
        },
      ),
    });
    final read = codec.decode(format1.encode({'a': unfolded}))['a']!;
    expect(
      dumpSnapshot(read),
      dumpSnapshot(
        ApiSnapshot({'#/m': const SnapshotDocs().fold(unfolded.types['#/m']!)}),
      ),
    );
  });

  test('the text reads back as it was written', () {
    final text = format1.encode({
      'pets': snapshotOfFixture('pets.yaml'),
      'chat': snapshotOfFixture('chat.yaml'),
    });
    expect(format1.encode(codec.decode(text)), text);
  });

  test('bidirectional and line separator characters are escaped', () {
    const hostile = 'a\u202eb\u2028c\u0085d\u200fe\u2066f';
    final text = format1.encode({
      'a': const ApiSnapshot({
        '#/x': SnapshotType(
          'X',
          .enumeration,
          members: {
            '"a\u202e"': SnapshotMember(
              'v',
              .value,
              facts: {'path': hostile},
            ),
          },
        ),
      }),
    });
    expect(text, isNot(matches(RegExp('[\u0085\u200f\u2028\u202e\u2066]'))));
    expect(text, contains(r'\u202e'));
    final back = codec.decode(text)['a']!.types['#/x']!;
    expect(back.members['"a\u202e"']?.facts['path'], hostile);
    expect(format1.encode(codec.decode(text)), text);
  });

  test('DEL and the C1 controls are escaped', () {
    final text = format1.encode({
      'a': const ApiSnapshot({
        '#/x': SnapshotType('X\u007f\u0090\u009f', .model),
      }),
    });
    expect(text, isNot(matches(RegExp('[\u007f-\u009f]'))));
    expect(text, contains(r'X\u007f\u0090\u009f'));
    expect(codec.decode(text)['a']!.types['#/x']!.name, 'X\u007f\u0090\u009f');
  });

  test('an exhaustive that is not a bool is a FormatException', () {
    expect(
      () => codec.decode(
        '{"version": 1, "clients": {"a": {"t": {"name": "T", '
        '"kind": "model", "exhaustive": "x"}}}}',
      ),
      throwsFormatException,
    );
  });

  test('a lock without clients is valid', () {
    final text = format1.encode({});
    expect(codec.decode(text), isEmpty);
  });

  group('a text that is not a lock is a FormatException', () {
    for (final (what, text) in [
      ('not JSON', '{'),
      ('another version', '{"version": 2, "clients": {}}'),
      (
        'a type without a kind',
        '{"version": 1, "clients": {"a": {"t": {"name": "T"}}}}',
      ),
      (
        'an unknown kind',
        '{"version": 1, "clients": {"a": {"t": {"name": "T", "kind": "x"}}}}',
      ),
      (
        'a fact that is not a string',
        '{"version": 1, "clients": {"a": {"t": {"name": "T", "kind": "model", '
            '"facts": {"doc": 1}}}}}',
      ),
    ]) {
      test(what, () {
        expect(() => codec.decode(text), throwsFormatException);
      });
    }
  });
}
