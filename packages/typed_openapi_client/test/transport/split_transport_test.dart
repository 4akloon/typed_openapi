import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';

const _info = OperationInfo(
  operationId: 'events',
  method: 'GET',
  pathTemplate: '/events',
);

void main() {
  test('split sends event streams to the first transport and the rest to '
      'the second', () async {
    final sse = FakeTransport.text(200, 'data: x\n\n', 'text/event-stream');
    final plain = FakeTransport.json(200, null);
    final pipeline = ClientPipeline(
      transport: ClientTransport.split((r) => r.isEventStream, sse, plain),
    );
    await pipeline.send(const OperationRequest(_info), (r) => r.success(null));
    final opened = await pipeline.openEvents<String, Never>(
      const OperationRequest(_info, streamStatuses: {200}),
      (m) => m.data,
      (r) => r.undocumented(),
      reconnection: .off,
    );
    await (opened as Success<Stream<SseItem<String>>, Never>).data
        .drain<void>();
    expect(plain.requests, hasLength(1));
    expect(sse.requests, hasLength(1));
    expect(sse.requests.single.isEventStream, isTrue);
  });
}
