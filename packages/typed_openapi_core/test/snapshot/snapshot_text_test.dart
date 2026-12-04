@TestOn('vm')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:typed_openapi_core/src/config/generation_config.dart';
import 'package:typed_openapi_core/src/snapshot/api_snapshot.dart';
import 'package:typed_openapi_core/src/snapshot/snapshot_text.dart';
import 'package:typed_openapi_test_support/typed_openapi_test_support.dart';

import '../helpers/snapshot_dump.dart';
import '../helpers/snapshot_fixture.dart';

void main() {
  const text = SnapshotText();

  ApiSnapshot roundTrip(ApiSnapshot snapshot) =>
      text.decode(text.encode({'c': snapshot}))['c']!;

  List<String> fixtureNames() => [
    for (final file in Directory(
      p.dirname(Fixtures.path('petstore.yaml')),
    ).listSync().whereType<File>())
      if (file.path.endsWith('.yaml') && !file.path.endsWith('.overrides.yaml'))
        p.basename(file.path),
  ]..sort();

  test('every fixture round-trips', () {
    for (final name in fixtureNames()) {
      final snapshot = snapshotOfFixture(name);
      expect(
        dumpSnapshot(roundTrip(snapshot)),
        dumpSnapshot(snapshot),
        reason: name,
      );
    }
    final structural = snapshotOfFixture(
      'everything.yaml',
      generation: const GenerationConfig(union: .structural),
    );
    expect(dumpSnapshot(roundTrip(structural)), dumpSnapshot(structural));
  });

  test('the same snapshot gives the same bytes', () {
    expect(
      text.encode({'a': snapshotOfFixture('petstore.yaml')}),
      text.encode({'a': snapshotOfFixture('petstore.yaml')}),
    );
  });

  test('the file starts with the format line and ends with one newline', () {
    final written = text.encode({'a': snapshotOfFixture('pets.yaml')});
    expect(written, startsWith('typed_openapi lock 2\nclient a\n'));
    expect(written, endsWith('\n'));
    expect(written, isNot(endsWith('\n\n')));
  });

  test('clients are written in name order', () {
    final pets = snapshotOfFixture('pets.yaml');
    final written = text.encode({'b': pets, 'a': pets});
    expect(written.indexOf('client a'), lessThan(written.indexOf('client b')));
    expect(text.decode(written).keys, unorderedEquals(['a', 'b']));
  });

  test('a model member with only a type is one short line', () {
    final written = text.encode({
      'c': const ApiSnapshot({
        '#/components/schemas/E': SnapshotType(
          'E',
          .model,
          members: {
            'details': SnapshotMember(
              'details',
              .field,
              facts: {
                'json': 'details',
                'required': 'false',
                'type': 'Map<String, JsonValue>?',
              },
            ),
          },
        ),
      }),
    });
    expect(written, contains('\n  details "Map<String, JsonValue>?"\n'));
  });

  test('a parameter is nested under its method', () {
    final lines = text
        .encode({'c': snapshotOfFixture('petstore.yaml')})
        .split('\n');
    final listPets = lines.indexWhere((l) => l.startsWith('  listPets '));
    final nested = lines
        .skip(listPets + 1)
        .takeWhile((l) => l.startsWith('    '));
    expect(nested.map((l) => l.trim().split(' ').first), contains('limit'));
    expect(lines.any((l) => l.contains('owner=')), isFalse);
  });

  test('an enum points at a shared table', () {
    const values = {
      '"a"': SnapshotMember('a', .value),
      '"b"': SnapshotMember('b', .value),
    };
    final written = text.encode({
      'c': const ApiSnapshot({
        '#/x': SnapshotType('X', .enumeration, members: values),
        '#/y': SnapshotType('Y', .enumeration, members: values),
      }),
    });
    expect(RegExp('\nvalues ').allMatches(written), hasLength(1));
  });

  test('a member whose type reads required keeps it as its type', () {
    const snapshot = ApiSnapshot({
      '#/m': SnapshotType(
        'M',
        .model,
        members: {
          'a': SnapshotMember(
            'a',
            .field,
            facts: {'json': 'a', 'required': 'false', 'type': 'required'},
          ),
        },
      ),
    });
    expect(dumpSnapshot(roundTrip(snapshot)), dumpSnapshot(snapshot));
  });

  test('a reserved fact key is a StateError', () {
    const snapshot = ApiSnapshot({
      '#/m': SnapshotType(
        'M',
        .model,
        members: {
          'a': SnapshotMember('a', .field, facts: {'owner': 'x'}),
        },
      ),
    });
    expect(() => text.encode({'c': snapshot}), throwsStateError);
  });

  test('a lock with CRLF line endings and a BOM reads the same', () {
    final snapshot = snapshotOfFixture('petstore.yaml');
    final written = text.encode({'c': snapshot});
    final windows = '\uFEFF${written.replaceAll('\n', '\r\n')}';
    expect(dumpSnapshot(text.decode(windows)['c']!), dumpSnapshot(snapshot));
  });

  test('hostile names round-trip and leave no raw control in the text', () {
    for (final name in ['hostile.yaml', 'events_hostile.yaml']) {
      final snapshot = snapshotOfFixture(name);
      final written = text.encode({'c': snapshot});
      expect(dumpSnapshot(roundTrip(snapshot)), dumpSnapshot(snapshot));
      expect(
        written,
        isNot(contains(RegExp('[\u2028\u2029\u202a-\u202e]'))),
        reason: name,
      );
    }
  });

  group('a broken line names its number', () {
    final valid = text.encode({'c': snapshotOfFixture('petstore.yaml')});

    void expectLine(String broken, int line) => expect(
      () => text.decode(broken),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('line $line'),
        ),
      ),
    );

    String replaceLine(int number, String with_) {
      final lines = valid.split('\n');
      lines[number - 1] = with_;
      return lines.join('\n');
    }

    test('an unclosed quote', () => expectLine(replaceLine(3, 'model "x'), 3));
    test('an unknown kind', () => expectLine(replaceLine(3, 'thing #/x X'), 3));
    test('a member before any type', () {
      expectLine('typed_openapi lock 2\nclient c\n  a int\n', 3);
    });
    test('a values hash with no table', () {
      expectLine(
        'typed_openapi lock 2\nclient c\nenumeration #/x X values=abc\n',
        3,
      );
    });
    test('a text that is neither format', () {
      expect(() => text.decode('hello\n'), throwsFormatException);
    });
  });
}
