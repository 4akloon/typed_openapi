import 'dart:convert';

import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

void main() {
  test('a whole double is an int', () {
    expect(JsonReader.asInt(1.0), 1);
    expect(JsonReader.asInt(1e3), 1000);
    expect(JsonReader.asInt(-0.0), 0);
    expect(JsonReader.asInt(9007199254740992.0), 9007199254740992);
  });

  test('a fraction is not an int', () {
    expect(
      () => JsonReader.asInt(1.5),
      throwsA(
        isA<JsonDecodeException>().having(
          (e) => e.expected,
          'expected',
          'an integer',
        ),
      ),
    );
  });

  test('a double above 2^53 is not an int', () {
    expect(
      () => JsonReader.asInt(9007199254740994.0),
      throwsA(isA<JsonDecodeException>()),
    );
    expect(() => JsonReader.asInt(-1e20), throwsA(isA<JsonDecodeException>()));
  }, testOn: 'vm');

  test('a decoded JSON number with an exponent reads as an int', () {
    expect(JsonReader.asInt(jsonDecode('1e3')), 1000);
  });

  test('asDouble and asNumber are unchanged', () {
    expect(JsonReader.asDouble(1), 1.0);
    expect(JsonReader.asNumber(1.5), 1.5);
    expect(
      () => JsonReader.asNumber(double.infinity),
      throwsA(isA<JsonDecodeException>()),
    );
  });
}
