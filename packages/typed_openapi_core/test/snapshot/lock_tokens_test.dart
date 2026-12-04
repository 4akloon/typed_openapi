import 'package:test/test.dart';
import 'package:typed_openapi_core/src/snapshot/lock_tokens.dart';

void main() {
  const tokens = LockTokens();

  test('a plain word is written bare', () {
    expect(tokens.write('Pet'), 'Pet');
    expect(
      tokens.write('#/components/schemas/Pet'),
      '#/components/schemas/Pet',
    );
  });

  test('a value with a space, a quote or an equals sign is quoted', () {
    expect(
      tokens.write('Map<String, JsonValue>?'),
      '"Map<String, JsonValue>?"',
    );
    expect(tokens.write('a=b'), startsWith('"'));
    expect(tokens.write('a"b'), startsWith('"'));
  });

  test('an empty value is quoted', () {
    expect(tokens.write(''), '""');
  });

  test('a line separator and a bidirectional control are escaped', () {
    expect(tokens.write('a\u2028b'), contains(r'\u2028'));
    expect(tokens.write('\u202e'), contains(r'\u202e'));
    expect(tokens.write('\u202e'), isNot(contains('\u202e')));
  });

  test('split reads back what write wrote', () {
    for (final value in [
      'Pet',
      'a b',
      'a=b',
      '"',
      '',
      'a\u2028b',
      '\u202e',
      'required',
      'é',
      'tab\there',
    ]) {
      final line = '${tokens.write(value)} ${tokens.fact('k', value)}';
      final split = tokens.split(line, 1);
      expect(split, hasLength(2), reason: line);
      expect((split[0].key, split[0].value), (null, value), reason: line);
      expect((split[1].key, split[1].value), ('k', value), reason: line);
    }
  });

  test('a quoted token keeps isQuoted', () {
    expect(tokens.split('"required"', 1).single.isQuoted, isTrue);
    expect(tokens.split('required', 1).single.isQuoted, isFalse);
  });

  test('an unclosed quote names the line', () {
    expect(
      () => tokens.split('"abc', 7),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('line 7'),
        ),
      ),
    );
  });

  test('two spaces in a row are a FormatException', () {
    expect(() => tokens.split('a  b', 2), throwsFormatException);
  });
}
