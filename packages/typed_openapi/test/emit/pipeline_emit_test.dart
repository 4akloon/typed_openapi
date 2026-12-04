import 'package:test/test.dart';

import '../helpers/emit_fixture.dart';

void main() {
  final files = emitClient('petstore.yaml');
  final root = files.entries
      .singleWhere((e) => e.value.contains('final PetsApi pets;'))
      .value;
  final group = files.entries
      .singleWhere((e) => e.value.contains('class PetsApi {'))
      .value;

  test('a group takes the pipeline', () {
    expect(group, contains('PetsApi(ClientPipeline pipeline)'));
    expect(group, contains('_pipeline.send('));
    expect(group, isNot(contains('ClientSender')));
  });

  test('the root hands its pipeline to every group', () {
    expect(root, contains('PetsApi(pipeline)'));
  });

  test('the root can be built over a bare transport', () {
    expect(root, contains('withTransport('));
    expect(root, contains('ClientTransport transport, {'));
    expect(
      root,
      contains('ClientPipeline(transport: transport, defaults: defaults)'),
    );
  });

  test('a JSON body is passed as a JsonBody', () {
    expect(group, contains('body: JsonBody(body, (body) => body.toJson()),'));
  });

  test('a text body stays as it is', () {
    expect(group, contains('body: body,'));
  });

  test('an optional JSON body is a JsonBody when it is not null', () {
    final code = emitClient('everything.yaml').values.join('\n');
    expect(code, contains('body: body == null ? null : JsonBody(body, '));
  });

  test('a string body with a JSON content type stays as it is', () {
    final code = emitClient('wire.yaml').values.join('\n');
    expect(code, contains('body: body,'));
  });
}
