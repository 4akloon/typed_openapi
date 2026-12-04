import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:typed_openapi_client/src/pipeline/exchange_scope.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

CallRequest _first(CallRequest request) => request;

CallRequest _second(CallRequest request) => request;

CallRequest _third(CallRequest request) => request;

final class _Silent implements BodyObserver {
  @override
  void requestChunk(Uint8List chunk) {}

  @override
  void responseHead(ResponseHead head) {}

  @override
  void responseChunk(Uint8List chunk) {}

  @override
  void event(SseMessage message) {}

  @override
  void truncated() {}

  @override
  void done(CallOutcome outcome) {}
}

BodyObserver _open(int attempt) => _Silent();

void main() {
  test('changes are listed outermost first, in registration order', () {
    final outer = ExchangeScope()
      ..changes.add(_first)
      ..changes.add(_second);
    final inner = outer.child()..changes.add(_third);
    expect(inner.allChanges(), [_first, _second, _third]);
  });

  test('a registration in a child does not reach its parent', () {
    final outer = ExchangeScope()..changes.add(_first);
    outer.child().changes.add(_second);
    expect(outer.allChanges(), [_first]);
  });

  test('taps keep their limit and are listed outermost first', () {
    final outer = ExchangeScope()..taps.add((open: _open, limit: 10));
    final inner = outer.child()..taps.add((open: _open, limit: 20));
    expect(inner.allTaps().map((tap) => tap.limit), [10, 20]);
  });
}
