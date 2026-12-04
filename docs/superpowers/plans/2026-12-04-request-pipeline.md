# Request pipeline (0.4.0) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The client core becomes its own HTTP client for generated code: one interceptor chain over any `ClientTransport`, body observers per attempt, JSON decoded incrementally and off the UI isolate for large responses, failures that carry the raw body and the request, and event streams that pass the same chain.

**Architecture:** `ClientPipeline` replaces `ClientSender`. A call becomes an immutable `CallRequest` that runs through `Interceptor`s (`intercept(Exchange x, Next next)`), the transport is the last link, and the terminal link re-encodes the body, tees bytes to observers and feeds the decoder on every attempt. Network stays in the main isolate; a JSON 2xx response above `inlineDecodeLimit` (or of unknown length) is copied chunk by chunk into another isolate, parsed and decoded there, and only the `Result` comes back.

**Tech Stack:** Dart 3.10, `dart:isolate` behind a conditional import, `package:test` (VM, Chrome dart2js and dart2wasm), `fake_async` where tests already use it, `dart compile exe` for the benchmark.

**Spec:** `docs/superpowers/specs/2026-12-04-request-pipeline-design.md` (decisions 1-11). The plan builds on 0.3.2 (`docs/superpowers/plans/2026-12-04-client-0.3.2-patch.md`), which must be merged first.

## Planner's calls

The spec leaves names and layout to the builder; these are mine, made while writing the plan.

- **P1.** New folder `packages/typed_openapi_client/lib/src/pipeline/`. `ClientSender` is removed, not kept as an alias (pre-1.0, API breaks are allowed); its tests move to the pipeline.
- **P2.** `Next` is a `final` callable class (`call` and `respond`), not the spec's `typedef`, because a typedef cannot carry `respond`. Interceptor code still reads `next(request)`.
- **P3.** `Next.call` never throws an `Exception`: one thrown below (an interceptor or the transport) becomes a `CallOutcome` with a `Failure` (`TransportException` keeps its kind, any other `Exception` is `TransportError` of kind `other`), so an outer link always sees an outcome. An `Error` propagates.
- **P4.** Per-call internals (the decoder closure, `responseKind`, `streamStatuses`, the progress callbacks, the attempt counter) live in a private call context, never in `CallRequest`, which holds only what an interceptor may read or change. `CallRequest` gains `contentType` (the body's media type), which the spec's list omits but the terminal needs.
- **P5.** The final cast of `CallOutcome.result` to `Result<T, E>`: a `TransportError` or `Cancelled` with other type arguments is rebuilt with the operation's; any other mismatch is a `StateError` (an interceptor returned a result of another operation).
- **P6.** `Next.respond` is an attempt without a request: it is numbered, observers see the response head, chunks and `done`, no `requestChunk`, no `onAttempt` change, no encoding.
- **P7.** JSON request bodies are wrapped in a new public `JsonBody<T>(T value, Object? Function(T value) encode)`; `CallRequest.body` is that object, so an interceptor reads the model as `body.value`.
- **P8.** The isolate strategy and `inlineDecodeLimit` come from Task 1's benchmark; Task 9 implements only the winner.
- **P9.** Event size cap: `SseOptions.maxEventLength`, default 1 MiB (1048576 UTF-16 code units of one event's data plus its current line).
- **P10.** Generated groups take `ClientPipeline pipeline`; the root takes `ClientPipeline pipeline` and has `Root.withTransport(ClientTransport transport, {CallOptions defaults = const CallOptions()})`. `RootNames` reserves `pipeline` next to `defaults`.
- **P11.** Interceptor recipes (auth, refresh on 401, 429 backoff, dedupe, curl logger, timeout, fault injection) are test code under `packages/typed_openapi_client/test/pipeline/recipes/`, exercised by tests and quoted in `doc/interceptors.md`; no ready-made interceptor ships in `lib/`.

## Global Constraints

- Dart `>=3.10.0 <4.0.0`, pure Dart; the client depends on `meta` only; works on the VM, dart2js and dart2wasm. `dart:isolate` only behind a conditional import (`if (dart.library.isolate)`); on the web everything is inline.
- Same bytes on the wire as 0.3.x for the same call: the conformance suite (`typed_openapi_transport_tests`) and the multipart byte tests stay green unchanged.
- Generated output is deterministic; the 0.4.0 CHANGELOG of the generator has one `### Output changes` entry, and the corpus lock and goldens are updated once (Task 5).
- CLAUDE.md code rules: `lib/` files <= 300 lines, tests <= 500, methods <= 40, parameters <= 5, nesting <= 3; no top-level functions; one public class (or sealed family) per file; doc comments on public members; no `!` where a pattern works, no `dynamic`, no `late` without a comment; never catch `Error`; dot shorthands; the client's size ratchet (`test/quality/size_limits_test.dart`) stays green.
- Do not write a shift past 31 bits or an int literal beyond 2^53 in `lib/`.
- Client tests never touch the network: `FakeTransport`, `GatedTransport`, `ScriptedTransport` under `test/helpers/`; a VM-only test carries `@TestOn('vm')` or `testOn: 'vm'`.
- Version 0.4.0 in the four lockstep packages; each CHANGELOG heads `## 0.4.0 - Unreleased` until the release.
- Conventional Commits; commit messages end with the session's attribution lines.

## Review Focus

1. **A multi-byte UTF-8 character split across chunks.** A JSON body with `"ім'я"` and an emoji, delivered as one-byte chunks and split at every possible boundary, decodes to the same value inline and in the isolate. Test in Task 8 (inline) and Task 9 (isolate).
2. **A `Content-Length` that lies or is absent.** A header of 100 with a 300 KB body, and no header at all, still decode correctly (the inline path just parses more; no truncation, no hang). Test in Task 8.
3. **A cancel in the middle of the body on the isolate path.** The call returns `Cancelled`, the worker stops reading, and a following call on the same pipeline succeeds. Test in Task 9.
4. **Invalid JSON and a decoder `Error` inside the isolate.** Invalid JSON is a `DecodeError` (no raw bytes for a 2xx); a `TypeError` thrown by the decoder is thrown to the caller in the main isolate, not swallowed and not a hang. Test in Task 9.
5. **An observer that throws on every chunk.** It is detached after the first throw, the error reaches the zone once, other observers and the call's `Result` are unaffected. Test in Task 7.

---

### Task 1: Benchmark of the isolate strategy and the inline threshold

**Files:**
- Create: `packages/typed_openapi_tool/bin/decode_bench.dart` (only `main`: parses `--sizes`, `--runs`, runs `DecodeBench`, prints a table).
- Create: `packages/typed_openapi_tool/lib/src/bench/decode_bench.dart` (`DecodeBench`: runs one strategy over one body size and returns `BenchRow`).
- Create: `packages/typed_openapi_tool/lib/src/bench/bench_body.dart` (`BenchBody.of(int bytes)`: a JSON list of objects shaped like an API response, ids, strings, a nested object, a date-time, an enum string; deterministic).
- Create: `packages/typed_openapi_tool/lib/src/bench/bench_model.dart` (a model with `fromJson` written in the style of a generated model, through `JsonReader` of the client; the tool may depend on `typed_openapi_client` by path).
- Create: `packages/typed_openapi_tool/lib/src/bench/strategies.dart` (three throwaway strategies, each `Future<Object?> decode(Stream<Uint8List> chunks)`: `inline` (chunked `Utf8Decoder().fuse(JsonDecoder())` + `fromJson` on main), `spawnPerCall` (`Isolate.spawn`, chunks over a `SendPort`, `Isolate.exit` with the models), `worker` (one long-lived isolate, chunks over a `SendPort`, models sent back)).
- Test: `packages/typed_openapi_tool/test/bench/decode_bench_test.dart` (each strategy returns models equal to the inline one for a 2 KB body; `BenchBody.of(n)` is within 5% of `n` bytes).
- Modify: this plan's **Ledger** section (below) with the numbers and the decision.

**Interfaces:**
- Produces for Task 8 and Task 9: the chosen strategy (`spawnPerCall` or `worker`) and the value of `inlineDecodeLimit` in bytes, both written in the Ledger.

- [ ] **Step 1: Write the test** above; run `cd packages/typed_openapi_tool && dart test test/bench/decode_bench_test.dart`; expected FAIL (no such files).
- [ ] **Step 2: Implement** the files. Chunks are 16 KB slices of the encoded body, fed from a `Stream`. Per call measure: latency (from the first chunk to the models), the time the main isolate is busy (`Stopwatch` around the synchronous work on main: parsing for `inline`; sending chunks and receiving for the others), and peak RSS (`ProcessInfo.maxRss` sampled after each size, in a fresh process per strategy and size: `decode_bench` re-runs itself with `--strategy --size` through `Process.run` so one run cannot inflate the next).
- [ ] **Step 3: Run the test**; expected PASS.
- [ ] **Step 4: Run the benchmark AOT.** `dart compile exe bin/decode_bench.dart -o /tmp/<scratch>/decode_bench && <that path> --sizes 2048,32768,262144,2097152 --runs 50`. Record p50 and p95 latency, main-isolate busy time and peak RSS per strategy and size in the Ledger.
- [ ] **Step 5: Decide by the spec's rule** and write it in the Ledger: the isolate strategy with the lower main-isolate time at 256 KB and above wins unless its peak RSS is more than 1.5 times the other's; `inlineDecodeLimit` is the largest measured size (interpolate between the measured sizes, rounded down to a multiple of 4 KB) at which `inline` keeps main busy for less than the winning strategy's main-isolate time.
- [ ] **Step 6: Commit.** `test(typed_openapi_tool): decode benchmark for the isolate strategy`. The strategies stay in the tool package as the record of the measurement; nothing in `lib/` of the client imports them.

### Task 2: Value types, `JsonBody` and JSON bodies without an intermediate string

**Files:**
- Create: `packages/typed_openapi_client/lib/src/pipeline/call_request.dart` (`CallRequest`).
- Create: `packages/typed_openapi_client/lib/src/pipeline/call_outcome.dart` (`CallOutcome`).
- Create: `packages/typed_openapi_client/lib/src/request/json_body.dart` (`JsonBody<T>`).
- Create: `packages/typed_openapi_client/lib/src/request/request_meta.dart` (`RequestMeta`; used from Task 10).
- Modify: `packages/typed_openapi_client/lib/src/request/body_encoder.dart` (JSON with `JsonUtf8Encoder`, `JsonBody` encoded through `encode`).
- Modify: `packages/typed_openapi_client/lib/typed_openapi_client.dart` (export the four).
- Test: `test/pipeline/call_request_test.dart`, `test/request/json_body_encoder_test.dart`.

**Interfaces:**
- Produces:
  - `final class CallRequest` with `const` constructor and fields `OperationInfo operation`, `String method`, `String target`, `Map<String, List<String>> headers` (ordered; never `Content-Type` or `Content-Length`), `Object? body`, `String? contentType`, `bool isEventStream`, `CancelSignal? cancel`, `Map<String, Object?> extra`; getter `bool get isReplayable => ReplayableBody.isReplayable(body)`; `CallRequest withHeader(String name, String? value)` (case-insensitive replace keeping the first spelling's place; `null` removes; one value); `CallRequest copyWith({String? target, Map<String, List<String>>? headers, Object? body, String? contentType, CancelSignal? cancel, Map<String, Object?>? extra})` (a body or cancel set to `null` needs the explicit `clearBody`/`clearCancel` bools: `copyWith({..., bool clearBody = false, bool clearCancel = false})`).
  - `final class CallOutcome` with `const` constructor and fields `CallRequest request`, `int? statusCode`, `Map<String, List<String>> headers`, `int bytesIn`, `int bytesOut`, `Duration elapsed`, `Result<Object?, Object?> result`.
  - `final class JsonBody<T>`: `const JsonBody(this.value, this.encode)`, `final T value`, `final Object? Function(T value) encode`, `Object? toJson() => encode(value)`.
  - `final class RequestMeta`: `const RequestMeta({required OperationInfo operation, required String method, required String target})`; doc comment says the target holds the real path and query, ids included, and that what reaches a crash reporter is the app's choice.
  - `BodyEncoder.encode` unchanged in signature; a `JsonBody` and every JSON value are written with `JsonUtf8Encoder().convert(...)`.
- [ ] **Step 1: Write the failing tests.**
  - `'withHeader replaces a header in any case and keeps its place'`: headers `{'Accept': ['a'], 'X-Id': ['1']}`; `withHeader('x-id', '2').headers` is `{'Accept': ['a'], 'X-Id': ['2']}` in that order; `withHeader('X-Id', null)` removes it.
  - `'a request with a FileUpload.stream body is not replayable'`, and one with a `JsonBody` is.
  - `'copyWith keeps the fields it is not given'`.
  - `'a JsonBody is written as the bytes jsonEncode gives'`: for values `{'a': 1, 'ü': 'ї😀'}`, `[1.5, null, true]`, `'text'`, `null` and a `JsonBody(model, (m) => m.toJson())`, `BodyEncoder(...).encode(request).read()` collected equals `utf8.encode(jsonEncode(value))`.
- [ ] **Step 2: Run** `cd packages/typed_openapi_client && dart test test/pipeline/call_request_test.dart test/request/json_body_encoder_test.dart`; expected FAIL.
- [ ] **Step 3: Implement.** `BodyEncoder`'s JSON arm: `final JsonBody body => _json(body.toJson(), contentType)` before the `isJson` arm, and the `isJson` arm uses the same `_json` (`EncodedBody.bytes(Uint8List.fromList(const JsonUtf8Encoder().convert(value)), ...)`; `JsonUtf8Encoder.convert` returns `List<int>` that is already a `Uint8List` on the VM, keep the copy only when it is not). A `JsonBody` without a JSON content type is still JSON text.
- [ ] **Step 4: Run** the client tests on the VM and in Chrome (`dart test`, `dart test -p chrome`); expected PASS, the existing body tests unchanged.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): CallRequest, CallOutcome, JsonBody; JSON bodies without a string`.

### Task 3: The chain: `Interceptor`, `Exchange`, `Next` and registration scopes

**Files:**
- Create: `lib/src/pipeline/interceptor.dart` (`Interceptor`).
- Create: `lib/src/pipeline/exchange.dart` (`Exchange`).
- Create: `lib/src/pipeline/exchange_scope.dart` (`ExchangeScope`: the registrations of one scope and its parent; internal).
- Create: `lib/src/pipeline/next.dart` (`Next`).
- Create: `lib/src/pipeline/body_observer.dart` (`BodyObserver`, `ResponseHead`; registered here, fed in Task 7).
- Create: `lib/src/pipeline/terminal.dart` (`Terminal`, internal interface of the last link: `Future<CallOutcome> attempt(CallRequest request, ExchangeScope scope)` and `Future<CallOutcome> respond(CallRequest request, ExchangeScope scope, int statusCode, Map<String, List<String>> headers, Stream<List<int>> body)`).
- Test: `test/pipeline/chain_test.dart`, `test/pipeline/exchange_scope_test.dart`, with `test/helpers/recording_terminal.dart` (a `Terminal` that records the request and the scope's registrations it was given and answers a scripted `CallOutcome`).

**Interfaces:**
- Consumes: `CallRequest`, `CallOutcome` (Task 2).
- Produces:
  - `abstract interface class Interceptor { Future<CallOutcome> intercept(Exchange x, Next next); }`
  - `final class Exchange`: `CallRequest get request`; `void tap(BodyObserver Function(int attempt) open, {int limit = 65536})`; `void onAttempt(FutureOr<CallRequest> Function(CallRequest request) change)`; `Future<void> wait(Duration delay)` (completes after `delay`, or at once when `request.cancel` fires; uses `CancellableWait`).
  - `final class Next`: `Future<CallOutcome> call(CallRequest request)`; `Future<CallOutcome> respond(int statusCode, {Map<String, List<String>> headers = const {}, Stream<List<int>> body = const Stream.empty()})`.
  - `abstract interface class BodyObserver` with exactly the spec's six `void` methods; `final class ResponseHead { const ResponseHead(this.statusCode, this.headers); final int statusCode; final Map<String, List<String>> headers; }`.
  - Internal: `ExchangeScope({ExchangeScope? parent})` with `taps` and `changes` (own registrations, in order), `ExchangeScope child()`, `List<({BodyObserver Function(int attempt) open, int limit})> allTaps()` and `List<FutureOr<CallRequest> Function(CallRequest request)> allChanges()` (outermost first, registration order within a scope); a `Chain` (in `next.dart` or its own file) that runs `interceptors[i]` with an `Exchange` over a fresh `child()` scope and a `Next` for `i + 1`, and the `Terminal` after the last.
- [ ] **Step 1: Write the failing tests.**
  - `'interceptors run in list order, outermost first'`: two interceptors append `'a'`, `'b'` to a list before `next` and `'b2'`, `'a2'` after; the list is `['a', 'b', 'b2', 'a2']`.
  - `'a registration lives in its next call and below it'`: interceptor A registers change `cA`, calls `next`; B registers `cB` and calls `next` twice; the terminal sees `[cA, cB]` both times, never `[cA, cB, cB]`.
  - `'a retry from an outer link does not repeat an inner link\'s registrations'`: A calls `next` twice; B registers `cB` on each run; each terminal call sees exactly one `cB`.
  - `'an Exception thrown by an interceptor is a failure outcome'`: an interceptor throws `FormatException`; the outer one gets a `CallOutcome` whose `result` is `TransportError` of kind `other` with the exception as `cause`; a thrown `TransportException(.timeout, ...)` keeps `kind == timeout`.
  - `'an Error thrown by an interceptor reaches the caller'`: a thrown `StateError` propagates out of the outer `next`.
  - `'wait ends early when the request is cancelled'`: `x.wait(Duration(hours: 1))` completes within a test timeout after `cancel.cancel()`.
- [ ] **Step 2: Run** `dart test test/pipeline/chain_test.dart test/pipeline/exchange_scope_test.dart`; expected FAIL.
- [ ] **Step 3: Implement** the files. The `Exchange` of link `i` registers into its own scope; `Next.call` makes the child scope for link `i + 1` from it, so registrations made by link `i` reach everything below and registrations made below are dropped with the child when `next` returns. Exceptions are caught in `Next.call` around the invocation of the link below (P3).
- [ ] **Step 4: Run**; expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): interceptor chain with scoped registrations`.

### Task 4: `ClientPipeline` and the terminal link (replaces `ClientSender`)

**Files:**
- Create: `lib/src/pipeline/client_pipeline.dart` (`ClientPipeline`).
- Create: `lib/src/pipeline/call_context.dart` (internal `CallContext<T, E>`: decoder, `responseKind`, `streamStatuses`, progress callbacks, attempt counter, `RequestBuilder`).
- Create: `lib/src/pipeline/transport_terminal.dart` (`TransportTerminal implements Terminal`: one attempt over the transport).
- Create: `lib/src/pipeline/outcome_cast.dart` (`OutcomeCast.resultOf<T, E>(CallOutcome)`, P5).
- Modify: `lib/src/client/request_builder.dart` (split: `callRequest(OperationRequest, CallOptions?, {bool events, String lastEventId})` builds the `CallRequest` headers as today minus the body headers; `transportRequest(CallRequest, EncodedBody?, {void Function(int, int)? onSendProgress})` adds `Content-Type`, `Content-Length` and the counted body).
- Delete: `lib/src/client/client_sender.dart`; move its `_randomBoundary` into `ClientPipeline`.
- Modify: `lib/src/client/event_opener.dart` only as far as needed to compile against `ClientPipeline` (it keeps calling the transport directly until Task 11).
- Modify: every user of `ClientSender` (list from `grep -rln ClientSender packages --include='*.dart'` outside the goldens): the client tests under `test/client/` and `test/sse/`, `test/helpers/pets_api.dart`, `test/helpers/watch_stream.dart`, `test/helpers/watch_opening.dart`, `example/example.dart`; `typed_openapi_dio/test/*.dart` and `example/example.dart`; `typed_openapi_transport_tests/lib/src/conformance_context.dart`; doc comments in `call_options.dart`, `client_results.dart`, `operation_request.dart`. Rename `test/client/client_sender_test.dart` to `test/client/client_pipeline_test.dart`. The generator's emitted code changes in Task 5, not here.
- Modify: `lib/typed_openapi_client.dart` (export `ClientPipeline`, `Interceptor`, `Exchange`, `Next`, `BodyObserver`, `ResponseHead`; drop `ClientSender`).
- Test: `test/pipeline/pipeline_send_test.dart`, `test/pipeline/attempts_test.dart`.

**Interfaces:**
- Consumes: Tasks 2 and 3.
- Produces:
  - `final class ClientPipeline`: `ClientPipeline({required ClientTransport transport, List<Interceptor> interceptors = const [], CallOptions defaults = const CallOptions(), int inlineDecodeLimit = <Ledger value>, String Function()? boundary})`; fields `transport`, `interceptors`, `defaults`, `inlineDecodeLimit`; `Future<Result<T, E>> send<T, E>(OperationRequest request, Result<T, E> Function(RawResponse response) decode, {CallOptions? call})`; `openEvents<T, E>(...)` with today's `ClientSender.openEvents` signature (delegating to `EventOpener` until Task 11).
  - `TransportTerminal.attempt`: increments the attempt number; throws `StateError` when this is not the first arrival and `request.isReplayable` is false; applies `scope.allChanges()` in order; encodes the body with `BodyEncoder` (fresh every attempt); builds the `TransportRequest` with a `ProgressCounter` per attempt for both directions; checks `cancel` before sending (`Cancelled` without calling the transport); sends; reads and decodes the response exactly as `ClientSender._read` does today (Task 8 replaces this); returns a `CallOutcome` with `bytesIn`, `bytesOut`, `elapsed` (a `Stopwatch` from the start of the attempt).
- [ ] **Step 1: Write the failing tests.**
  - `'send without interceptors sends what ClientSender sent'`: port the cases of `client_sender_test.dart` (headers order, defaults under the operation's headers, `Accept`, bodies) to `ClientPipeline`; they pass byte for byte.
  - `'a retrying interceptor re-encodes the body on every attempt'`: an interceptor calls `next` twice on a multipart body with a `FileUpload.bytes` part; `FakeTransport` records two identical bodies.
  - `'a second attempt with a one-shot body throws StateError'`: the same with `FileUpload.stream`; the second `next` throws `StateError`.
  - `'progress counts per attempt'`: two attempts of a 3000-byte body; `onSendProgress` sees `count` reach 3000 twice, never 6000.
  - `'an onAttempt change reads its value at send time'`: an auth change returns `Bearer $token`; an outer retry interceptor changes `token` between attempts; the transport sees `Bearer 1` then `Bearer 2`.
  - `'a result an interceptor fabricates for another operation is a StateError'` and `'a TransportError of other type arguments is rebuilt'` (P5).
- [ ] **Step 2: Run** `dart test test/pipeline`; expected FAIL.
- [ ] **Step 3: Implement**; then update every `ClientSender` user listed above (mechanical: `ClientSender(t, defaults: d)` -> `ClientPipeline(transport: t, defaults: d)`).
- [ ] **Step 4: Verify.** In `packages/typed_openapi_client`: `dart test`, `dart test -p chrome`, `dart test -p chrome --compiler dart2wasm`; in `packages/typed_openapi_dio` the same three (the conformance suite: `+47` on the VM, `+51 ~7` in Chrome); `dart analyze packages` from the root prints "No issues found!". The generator's `generated_client_test` (and the goldens that name `ClientSender`) fail until Task 5, which comes right after this task on the same branch: that is the only allowed failure, named in the commit message, and nothing is merged between the two tasks.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client)!: ClientPipeline replaces ClientSender`.

### Task 5: Generated code takes the pipeline and passes body models

**Files:**
- Modify: `packages/typed_openapi/lib/src/emit/operation_emitter.dart:46-61, 104, 135-136` (imports `ClientPipeline` instead of `ClientSender`/`ClientTransport`; constructor `{Group}(ClientPipeline pipeline) : _pipeline = pipeline;`, field `final ClientPipeline _pipeline;`, reserve `_pipeline` instead of `_sender`, `_pipeline.send(` / `_pipeline.openEvents(`; the constructor's doc comment).
- Modify: `packages/typed_openapi/lib/src/emit/api_library.dart:85-150` (root: `Root(ClientPipeline pipeline) : a = A(pipeline), ...;` and `Root.withTransport(ClientTransport transport, {CallOptions defaults = const CallOptions()}) : this(ClientPipeline(transport: transport, defaults: defaults));`, doc comments; imports `CallOptions`, `ClientPipeline`, `ClientTransport`).
- Modify: `packages/typed_openapi/lib/src/emit/request_writer.dart:~117-150` (`_value`: a JSON body whose encoder expression is not just `body` becomes `JsonBody(body, (body) => <expression>)`; an optional one `body == null ? null : JsonBody(...)`; import `JsonBody`).
- Modify: `packages/typed_openapi_core/lib/src/ir/root_names.dart:17` (`..reserve('defaults')..reserve('pipeline')`), `packages/typed_openapi_core/lib/src/ir/names.dart:73` (the client names: `ClientSender` -> `ClientPipeline`, add `JsonBody`).
- Modify: goldens (`UPDATE_GOLDENS=1 dart test test/emit/api_library_test.dart test/emit/generated_code_test.dart test/emit/event_stream_emit_test.dart` in `packages/typed_openapi`), `test/emit/programs/calls.dart.txt` (builds the client with `ApiClient.withTransport`), `test/emit/client_defaults_test.dart`.
- Modify: `packages/typed_openapi_tool/corpus.lock` (`cd packages/typed_openapi_tool && dart run bin/corpus.dart update`, network for specs the cache lacks), the round-trip and fuzz programs if they construct clients.
- Modify: the four `CHANGELOG.md` (`## 0.4.0 - Unreleased`; the generator's `### Output changes` entry: constructors take `ClientPipeline`, `withTransport`, JSON bodies passed as `JsonBody`, `pipeline` reserved in the root, `ClientPipeline`/`JsonBody` reserved as type names), versions 0.4.0 in the four pubspecs.
- Test: `packages/typed_openapi/test/emit/pipeline_emit_test.dart`.

**Interfaces:**
- Consumes: `ClientPipeline`, `JsonBody` (client).
- Produces: generated code that imports only `package:typed_openapi_client`.
- [ ] **Step 1: Write the failing tests.**
  - `'a group takes the pipeline'`: the petstore `PetsApi` source contains `PetsApi(ClientPipeline pipeline)` and `_pipeline.send(`, and not `ClientSender`.
  - `'the root can be built over a bare transport'`: `ApiClient.withTransport(ClientTransport transport, {` in the root source.
  - `'a JSON body is passed as a JsonBody'`: `createPet` writes `body: JsonBody(body, (body) => body.toJson()),`; a string body with a JSON content type stays `body: body,`; an optional body writes `body == null ? null : JsonBody(`.
  - `'a group named pipeline gets a suffix'`: a spec with tag `pipeline` names the root field `pipeline_` (or the scope's suffix) and reports TOA551.
- [ ] **Step 2: Run** `cd packages/typed_openapi && dart test test/emit/pipeline_emit_test.dart`; expected FAIL.
- [ ] **Step 3: Implement**, regenerate the goldens, update `calls.dart.txt`, run `corpus update`.
- [ ] **Step 4: Verify.** `dart test` in `packages/typed_openapi` (with `generated_client_test`: `dart analyze --fatal-infos` on the generated package and the `calls` program over `DioTransport`); `dart test` in `packages/typed_openapi_core` and `packages/typed_openapi_tool`; `dart run bin/corpus.dart check`, `bin/fuzz.dart --seeds 200`, `bin/docs.dart check`, `bin/corpus.dart semver --base main` (minor raise with `### Output changes`) in `packages/typed_openapi_tool`; `dart analyze packages` prints "No issues found!"; `dart format` changes 0 files in every package.
- [ ] **Step 5: Commit.** `feat(typed_openapi)!: generated clients take a ClientPipeline` (goldens and `corpus.lock` in the same commit).

### Task 6: `ClientTransport.split` and `Next.respond`

**Files:**
- Modify: `lib/src/transport/client_transport.dart` (static `split`).
- Create: `lib/src/transport/split_transport.dart` (the private routing transport; `split` returns it).
- Modify: `lib/src/pipeline/transport_terminal.dart` (`respond`, P6).
- **Planner's call, against the spec's signature:** the test of `split` takes `bool Function(TransportRequest request)`, not a `CallRequest`, because a transport only ever sees `TransportRequest`s; `TransportRequest` has `operation`, `method`, `target` and `isEventStream`, which is what a router reads.
- Test: `test/transport/split_transport_test.dart`, `test/pipeline/respond_test.dart`.

**Interfaces:**
- Produces: `static ClientTransport split(bool Function(TransportRequest request) test, ClientTransport onTrue, ClientTransport onFalse)` on `ClientTransport`.
- [ ] **Step 1: Write the failing tests.**
  - `'split sends event streams to the first transport and the rest to the second'`: `ClientTransport.split((r) => r.isEventStream, sse, plain)`; a `send` reaches `plain`, an `openEvents` reaches `sse`.
  - `'respond runs the generated decoder on the given body'`: an interceptor returns `next.respond(404, headers: json, body: Stream.value(utf8.encode('{"code":"x"}')))`; the call's result is the `HttpError` the decoder makes; the transport is never called.
  - `'respond shows the response to the taps but sends no request chunk'` (needs Task 7's tee; write it here as `skip: 'Task 7'` and un-skip in Task 7).
- [ ] **Step 2: Run**; expected FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the client tests (VM and Chrome); expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): ClientTransport.split and Next.respond`.

### Task 7: Body observers (taps)

**Files:**
- Create: `lib/src/pipeline/observer_set.dart` (`ObserverSet`: the observers of one attempt; limit per observer, `truncated()` once, detach on `Exception`).
- Modify: `lib/src/pipeline/transport_terminal.dart` (open `ObserverSet` from `scope.allTaps()` with the attempt number; tee request chunks after the progress counter and before the transport; tee response chunks before the decoder; `responseHead` when the response arrives; `done(outcome)` last).
- Test: `test/pipeline/observers_test.dart`.

**Interfaces:**
- Consumes: `BodyObserver`, `ResponseHead` (Task 3), `TransportTerminal` (Task 4).
- Produces: `ObserverSet.open(List<({BodyObserver Function(int attempt) open, int limit})> taps, int attempt)` (the type `allTaps()` returns); `void request(Uint8List chunk)`, `void head(ResponseHead head)`, `void response(Uint8List chunk)`, `void event(SseMessage message)` (Task 11 calls it), `void done(CallOutcome outcome)`; with no taps every method returns at once (the empty set is a `const` instance and the terminal skips the tee wrapping).
- [ ] **Step 1: Write the failing tests.**
  - `'an observer sees every request and response chunk, unmodifiable'`: a recording observer gets the chunks in order; `chunk[0] = 1` throws `UnsupportedError`; the chunks are the same bytes the transport got and gave.
  - `'an observer opened per attempt'`: a retry interceptor calls `next` twice; the factory is called with `1` and `2`; each observer sees one attempt.
  - `'past its limit an observer gets truncated once and nothing more'`: limit 10, a 25-byte response; the observer gets 10 bytes, then `truncated()`, then `done`.
  - `'an observer that throws on every chunk is detached and the call goes on'` (Review Focus 5): run inside `runZonedGuarded`; the zone sees exactly one error; a second observer sees every chunk; the result is the same `Success` as without the observer.
  - `'with no taps the transport gets the encoded stream itself'`: no wrapping (identity check on a `FakeTransport` that records the body stream object is not possible through the counter; check instead that no `ObserverSet` is created, through a `@visibleForTesting` counter on `ObserverSet`).
  - Un-skip Task 6's respond tap test.
- [ ] **Step 2: Run**; expected FAIL.
- [ ] **Step 3: Implement.** Views with `Uint8List.asUnmodifiableView()` (Dart 3.3+); a chunk that is a `List<int>` but not a `Uint8List` is wrapped once with `Uint8List.fromList` before the tee (the transport contract allows `List<int>`). An `Error` from an observer is rethrown outside the byte path: catch it nowhere; the tee calls observers after forwarding the chunk, so the call still completes (document why).
- [ ] **Step 4: Run** the client tests (VM and Chrome); expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): body observers per attempt`.

### Task 8: Responses decoded as they arrive, inline below the threshold

**Files:**
- Create: `lib/src/pipeline/response_decoding.dart` (`ResponseDecoding`: picks the path for one response and returns the `Result`).
- Create: `lib/src/pipeline/json_chunks.dart` (`JsonChunks.parse(Stream<List<int>> body) -> Future<Object?>`: chunked `Utf8Decoder().fuse(JsonDecoder())`, `null` for an empty body, `FormatException` -> `JsonDecodeException(expected: 'a JSON body', actual: 'text that is not JSON')`).
- Modify: `lib/src/pipeline/transport_terminal.dart` (use `ResponseDecoding`); `lib/src/client/response_reader.dart` (`readAll` stays for text, bytes, error statuses and event-stream errors only; doc comment says so).
- Test: `test/pipeline/streaming_decode_test.dart`.

**Interfaces:**
- Consumes: `inlineDecodeLimit` (Task 4, value from Task 1).
- Produces: `ResponseDecoding({required int inlineDecodeLimit, required OffIsolateDecoder offIsolate})` (`OffIsolateDecoder` is Task 9; until then a stub that decodes inline, replaced in Task 9) and `Future<Result<T, E>> decode<T, E>(TransportResponse response, Stream<List<int>> body, CallContext<T, E> context)`. Paths, in order:
  1. `responseKind` `text` or `bytes`: read whole, as today.
  2. Status >= 400: read whole, parse from the buffer (`RawResponse.parse`), decode inline (decision 9 needs the buffer).
  3. JSON kind, headers not JSON: read whole as text.
  4. JSON, `Content-Length` present and < `inlineDecodeLimit`: `JsonChunks.parse` on main, then the decoder.
  5. Otherwise: `offIsolate.decode(...)`.
- [ ] **Step 1: Write the failing tests.**
  - `'a JSON body split into one-byte chunks decodes to the same value'` (Review Focus 1): body `{"name":"ім'я 😀","n":[1,2.5]}`; for every split point `k` deliver `bytes[0..k]`, `bytes[k..]`, and also all one-byte chunks; each gives the same `Success` data.
  - `'a Content-Length smaller than the body still decodes the whole body'` (Review Focus 2): header `content-length: 100`, a 300 KB JSON list; the data has every element.
  - `'a body without Content-Length decodes'` (goes to the off-isolate path; with the Task 8 stub it is inline).
  - `'an empty JSON body is null'`; `'a 2xx body that is not JSON is a DecodeError without raw bytes'` (`rawBody == null`); `'an error status keeps the text of a body that is not JSON'` (`DecodeError.rawBody == '<html>'`).
  - `'a text operation reads the whole body as before'`.
- [ ] **Step 2: Run** `dart test test/pipeline/streaming_decode_test.dart`; expected FAIL (`ResponseDecoding` and `JsonChunks` do not exist; the cases that pass today through `readAll` pin the behaviour that must not change).
- [ ] **Step 3: Implement.** The decoder closure gets a `RawResponse` whose `body` is the parsed value, as today: generated decoders do not change.
- [ ] **Step 4: Run** the client tests (VM, Chrome dart2js, dart2wasm) and the Dio conformance suite; expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): decode JSON responses as they arrive`.

### Task 9: Large JSON responses decoded in another isolate

**Files:**
- Create: `lib/src/pipeline/off_isolate_decoder.dart` (the conditional export: `export 'off_isolate_decoder_web.dart' if (dart.library.isolate) 'off_isolate_decoder_io.dart';`).
- Create: `lib/src/pipeline/off_isolate_decoder_io.dart` (the Ledger's strategy).
- Create: `lib/src/pipeline/off_isolate_decoder_web.dart` (inline through `JsonChunks`; doc comment states dart2js's chunked JSON sink keeps the text and parses at the end).
- Create: `lib/src/pipeline/decode_worker_error.dart` (`DecodeWorkerError extends Error`: the message and the remote stack trace of an `Error` thrown by a decoder in the isolate; thrown in main).
- Modify: `lib/src/pipeline/response_decoding.dart` (drop the stub).
- Test: `test/pipeline/off_isolate_decode_test.dart` (`@TestOn('vm')`).

**Interfaces:**
- Produces: `final class OffIsolateDecoder` with `const OffIsolateDecoder()` and `Future<Result<T, E>> decode<T, E>(Stream<Uint8List> body, ResponseHead head, Result<T, E> Function(RawResponse response) decode, RequestMeta request)`; the same class name in both files.
- Protocol (either strategy): each chunk is sent once (`SendPort.send` of the `Uint8List`, or `TransferableTypedData`, whichever Task 1 measured as cheaper); a `done` message ends the body; a `cancel` message stops the isolate's parse and makes it exit; the isolate builds the `RawResponse`, runs `decode` inside `ClientResults.decode` (so `JsonDecodeException` and `FormatException` become `DecodeError`), and returns the `Result`, or a `(message, stackTrace)` record for an `Error`, which main throws as `DecodeWorkerError`.
- [ ] **Step 1: Write the failing tests.**
  - `'a large body is decoded in another isolate'`: a decoder `(r) => r.success(Isolate.current.debugName)` on a 300 KB body with no `Content-Length`; the data differs from `Isolate.current.debugName` of the test.
  - `'a body below the limit is decoded on main'`: the same decoder, 1 KB with `Content-Length`; the data equals the test's isolate name.
  - `'a multi-byte character split across chunks decodes in the isolate'` (Review Focus 1, one-byte chunks of a 300 KB body with non-ASCII text).
  - `'a cancel in the middle of the body is Cancelled and the next call works'` (Review Focus 3): `GatedTransport` delivers half the body, the test cancels; the result is `Cancelled`; a second call on the same pipeline returns `Success`.
  - `'invalid JSON in the isolate is a DecodeError'` and `'a decoder Error in the isolate is thrown in main'` (Review Focus 4): a decoder that does `throw TypeError()` makes `send` complete with `isA<DecodeWorkerError>()`.
  - `'the generated decoders of the pets client can be sent'`: `test/helpers/pets_api.dart` operations decode a large list through the isolate.
- [ ] **Step 2: Run**; expected FAIL.
- [ ] **Step 3: Implement** the Ledger's strategy only. Decoder closures are static functions in generated code and send as they are; a closure that cannot be sent makes `SendPort.send` throw `ArgumentError`, which reaches the caller (no inline fallback, spec decision 5).
- [ ] **Step 4: Run** the client tests (VM, Chrome dart2js, dart2wasm: the web file is used there) and the Dio suites; expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): decode large JSON responses in another isolate`.

### Task 10: Failures carry the raw body and the request (decision 9)

**Files:**
- Modify: `lib/src/request/raw_response.dart` (`RequestMeta? request` field; `error` fills `rawBody` and `request`; `undocumented` fills `request`).
- Modify: `lib/src/result/result.dart` (`HttpError`: `Object? rawBody`, `RequestMeta? request`; `UndocumentedStatus` and `DecodeError`: `RequestMeta? request`). `result.dart` is 158 lines; if it would pass 300, split the failures into their own files first in a `refactor` commit.
- Modify: `lib/src/client/client_results.dart` (`decodeError` takes and sets `request`), `lib/src/pipeline/response_decoding.dart` and `off_isolate_decoder_io.dart` (build `RawResponse` with `request`), `lib/src/client/event_opener.dart` (error responses of a stream).
- Test: `test/result/failure_context_test.dart`.

**Interfaces:**
- Consumes: `RequestMeta` (Task 2).
- Produces: the fields above; no generated decoder changes (`r.error(body)` and `r.undocumented()` fill them).
- [ ] **Step 1: Write the failing tests.**
  - `'an HttpError carries the raw body and the request'`: a 404 JSON `{"code":"x"}`; `rawBody == {'code': 'x'}`, `request.method == 'GET'`, `request.target == '/pets/7?x=1'`, `request.operation.operationId == 'getPet'`.
  - `'an UndocumentedStatus carries the request'`; `'a DecodeError of an error status carries the text and the request'`; `'a DecodeError decoded in the isolate carries the request'` (`testOn: 'vm'`).
- [ ] **Step 2: Run**; expected FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the client tests (VM and Chrome); expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): failures carry the raw body and the request`.

### Task 11: Event streams through the chain

**Files:**
- Modify: `lib/src/client/event_opener.dart` (each connection, the first and every reconnection, runs the whole chain from the top through `ClientPipeline`'s chain instead of `transport.send`; the terminal returns a `CallOutcome` whose result is the `Success<Stream<SseItem<T>>, E>` or the decoded error).
- Modify: `lib/src/pipeline/transport_terminal.dart` (an event-stream attempt: no `ResponseDecoding`; a status in `streamStatuses` gives the item stream, any other status is read whole and decoded with the error decoder; observers get `event(SseMessage)` for each message through `SseItemDecoder.onMessage`, and the limit counts the bytes of `message.data`).
- Modify: `lib/src/client/client_pipeline.dart` (`openEvents` passes the chain).
- Test: `test/pipeline/events_chain_test.dart`.

**Interfaces:**
- Consumes: the chain (Task 3), the terminal (Task 4), `ObserverSet.event` (Task 7).
- Produces: `CallRequest.isEventStream == true` for every connection of `openEvents`.
- [ ] **Step 1: Write the failing tests.**
  - `'every reconnection passes the interceptors'`: an interceptor counts calls; a stream that the server closes twice and reopens gives 3 counts.
  - `'an onAttempt change runs on every reconnection'`: the auth change reads a token that changes between connections; the requests carry each token in turn.
  - `'a refresh-on-401 interceptor reopens a stream'`: the second connection gets 401, the interceptor refreshes and calls `next` again, the stream goes on with the new token and no `SseDisconnected` in between.
  - `'observers see events, not bytes'`: a tap on a stream gets `event` per message and no `responseChunk`.
- [ ] **Step 2: Run**; expected FAIL.
- [ ] **Step 3: Implement.** `Handshake`, `IdleTimeout`, `ConnectionSignals`, `StreamOpening` and `SseReconnector` keep their roles; only the function that opens one connection changes. All existing `test/sse/` tests stay green unchanged except their `ClientSender` -> `ClientPipeline` rename from Task 4.
- [ ] **Step 4: Run** the client tests (VM and Chrome) and the Dio conformance event cases; expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): event streams pass the interceptor chain`.

### Task 12: A cap on the size of one event

**Files:**
- Modify: `lib/src/sse/sse_options.dart` (`int? maxEventLength`, merged like the other fields), `lib/src/sse/sse_settings.dart` (default `1048576`), `lib/src/sse/sse_block_decoder.dart` (count the code units of the data buffer and the current line; past the cap emit the block as too large and drop the buffers until the next empty line), `lib/src/sse/sse_item_decoder.dart` (a too-large block is `SseDecodeError` with `JsonDecodeException(expected: 'an event of at most <cap> characters', actual: 'a longer event')`).
- Test: `test/sse/sse_event_cap_test.dart`.

**Interfaces:**
- Produces: `SseOptions.maxEventLength` (nullable, unset by default; `SseSettings.maxEventLength` resolves to 1048576).
- [ ] **Step 1: Write the failing tests.**
  - `'an event longer than the cap is a decode error and the next event decodes'`: cap 16; a 40-character data line, then a short event; items are `SseDecodeError`, then `SseEvent`.
  - `'a line without an end past the cap does not grow the buffer'`: 1000 chunks of 1 KB with no line break and cap 16 KiB; one `SseDecodeError`, and the decoder's buffered length (a `@visibleForTesting` getter) stays below the cap plus one chunk.
  - `'the default cap is 1 MiB'`.
- [ ] **Step 2: Run**; expected FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the client tests (VM and Chrome); expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): cap the size of one event`.

### Task 13: `SseReconnected`

**Files:**
- Modify: `lib/src/sse/sse_item.dart` (`final class SseReconnected<T> extends SseItem<T> { const SseReconnected(this.attempt); final int attempt; }` with `toString`), `lib/src/sse/sse_reconnector.dart` (emit it when a reconnection's `reopen` returns `Success`, before its first item), `lib/src/sse/traced_items.dart` and `lib/src/client/traced_result.dart` if they switch over `SseItem` exhaustively; `lib/typed_openapi_client.dart` (export).
- Modify: every exhaustive `switch` over `SseItem` in the repository (`grep -rn 'SseReconnecting(' packages --include='*.dart'`), including the generator's emitted examples in doc comments and `doc/` guides.
- Test: `test/sse/sse_reconnected_test.dart`.

**Interfaces:**
- Produces: `SseReconnected<T>(int attempt)`; `attempt` is the number of the `SseReconnecting` it follows.
- [ ] **Step 1: Write the failing tests.**
  - `'a reconnection that opens emits SseReconnected before its first event'`: items `SseEvent(a)`, `SseReconnecting(1)`, `SseReconnected(1)`, `SseEvent(b)`.
  - `'the first connection emits no SseReconnected'`; `'a failed attempt emits none, the one that opens does'` (`SseReconnecting(1)`, `SseReconnecting(2)`, `SseReconnected(2)`).
- [ ] **Step 2: Run**; expected FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the client tests (VM and Chrome); expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client)!: SseReconnected after a reconnection opens`.

### Task 14: `SseWake`

**Files:**
- Create: `lib/src/sse/sse_wake.dart` (`SseWake`).
- Modify: `lib/src/sse/sse_options.dart` (`SseWake? wake`, merged: the call's, else the default's), `lib/src/sse/sse_reconnector.dart` (a wait races the wake signal too; a wake resets `ReconnectionPlan` and ends the wait), `lib/src/client/event_call.dart` (registers the call with the wake while the stream is open, unregisters when it ends), `lib/src/sse/idle_timeout.dart` (exposes the time since the last chunk, for `dropIfSilentFor`), `lib/src/client/connection_signals.dart` (cancel the current connection for a wake reason that the reconnector does not count as a failure); `lib/typed_openapi_client.dart` (export).
- Test: `test/sse/sse_wake_test.dart` (with `fake_async`).

**Interfaces:**
- Produces: `final class SseWake` with `SseWake()`, `void wakeUp({Duration? dropIfSilentFor})`, `void reconnectNow()`; one object may serve every stream of a client (a default in `CallOptions.sse`); a stream holds a listener only while open, so a client-lifetime `SseWake` does not accumulate listeners (unlike `CancelSignal`).
- [ ] **Step 1: Write the failing tests.**
  - `'wakeUp cuts a backoff wait short and resets the attempts'`: the stream waits 30 s before attempt 3; `wakeUp()` reconnects at once; the next failure waits the first delay again.
  - `'wakeUp drops a connection silent for longer than given'`: no chunk for 2 minutes; `wakeUp(dropIfSilentFor: Duration(minutes: 1))` closes it and reconnects with `Last-Event-ID`; items show `SseReconnecting` with no failure cause counted and `SseReconnected`; a connection that got a chunk 10 s ago is kept.
  - `'reconnectNow drops the connection and reconnects without delay'`: `Last-Event-ID` is the last id; the attempt is not counted towards `maxAttempts`.
  - `'a wake with no open stream does nothing'`; `'a closed stream no longer listens to the wake'`.
- [ ] **Step 2: Run**; expected FAIL.
- [ ] **Step 3: Implement.** The reason given to `ConnectionSignals.cancel` is a private marker that `SseReconnector` reads as a wake, so the disconnect is neither a failure nor counted in `ReconnectionPlan`.
- [ ] **Step 4: Run** the client tests (VM and Chrome); expected PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_client): SseWake wakes and reconnects open streams`.

### Task 15: Documentation and tested recipes

**Files:**
- Create: `packages/typed_openapi_client/test/pipeline/recipes/` with one interceptor per file and its test next to it: `bearer_auth.dart` (`onAttempt` reads the token at send time), `refresh_on_401.dart` (refreshes once, calls `next` again; concurrent 401s share one refresh), `backoff_429.dart` (`Retry-After`, `x.wait`, steps aside when `request.isEventStream`), `dedupe.dart` (identical concurrent GETs share one `Future<CallOutcome>`; followers get the leader's `Result`), `curl_logger.dart` (a tap that prints a curl line and the first 2 KB of each body), `call_timeout.dart` (a linked `CancelSignal` and a `Timer`; a timeout is `TransportError` of kind `timeout`), `fault_injection.dart` (`next.respond` with a 503 for a configured operation). Tests: `test/pipeline/recipes_test.dart` (and more files if past 500 lines).
- Create: `packages/typed_openapi/doc/interceptors.md` (the chain, `onAttempt`, taps, scopes, retries, `split`, `respond`, the isolate threshold and `inlineDecodeLimit`, the web limits; each recipe quoted from the test files, with a relative link to it; the Dio migration: remove `DedupeInterceptor` from the Dio for generated calls, auth may stay in Dio while Retrofit calls exist).
- Modify: `packages/typed_openapi_client/README.md`, `packages/typed_openapi_dio/README.md`, `packages/typed_openapi/README.md` (constructing a client: `ApiClient.withTransport(DioTransport(dio))` or `ApiClient(ClientPipeline(...))`), their `example/` files, `README.ua.md` translations where the code samples change.
- Modify: `CLAUDE.md` (the "Client core" section: `pipeline/` and its classes, the decoding paths, `RequestMeta`, `SseReconnected`, `SseWake`, `maxEventLength`; the generator paragraph on what groups and the root take; version 0.4.0).
- Modify: `docs/roadmap.md` (entries: response cache in memory and on disk with ETag/304, a transport that posts chunks to the decoding isolate, OpenAPI Overlay 1.0, the inline-enum to component-enum heuristic, `FileUpload.reopenable`), `docs/superpowers/HANDOFF.md` (current state: 0.3.2 and 0.4.0, next: the transport design, then 0.5.0).
- [ ] **Step 1: Write the recipe tests** (each recipe: the behaviour its name promises, through `FakeTransport` or `GatedTransport`), run, expected FAIL.
- [ ] **Step 2: Write the recipes**; run `dart test test/pipeline/recipes_test.dart`, expected PASS.
- [ ] **Step 3: Write the docs.**
- [ ] **Step 4: Verify.** `cd packages/typed_openapi_tool && dart test test/docs` (relative links), `dart analyze packages`, `dart format` 0 changes, `dart pub publish --dry-run` in the four published packages (core, client, generator, Dio, in that order).
- [ ] **Step 5: Commit.** `docs: interceptors guide, recipes and the 0.4.0 state`.

## Ledger

Filled by Task 1 and read by Tasks 4, 8 and 9.

Measured on 2026-12-04, macOS arm64, `dart compile exe`, 50 runs after 5 warm-up calls, one process per strategy and size, 16 KB chunks delivered one per event-loop turn. "Main busy" is the time a 1 ms `Heartbeat` timer on the main isolate was held beyond its period (parsing, receiving a message, and the GC pauses the isolate group shares), the median per call; it cannot see holds under about 1 ms. "Longest stall" is the median of each call's longest single hold. `-send` passes chunks with `SendPort.send` of the `Uint8List`, `-ttd` with `TransferableTypedData`.

| Size | Strategy | p50 ms | p95 ms | Main busy ms | Longest stall ms | Peak RSS MB |
|---|---|---|---|---|---|---|
| 2048 | inline | 0.02 | 0.04 | 0.00 | 0.00 | 16.8 |
| 2048 | spawn-ttd | 0.06 | 0.15 | 0.00 | 0.00 | 17.5 |
| 2048 | worker-ttd | 0.04 | 0.11 | 0.00 | 0.00 | 17.2 |
| 32768 | inline | 0.35 | 0.61 | 0.00 | 0.00 | 24.2 |
| 32768 | spawn-ttd | 0.40 | 0.55 | 0.00 | 0.00 | 25.0 |
| 32768 | worker-ttd | 0.34 | 0.42 | 0.00 | 0.00 | 24.9 |
| 131072 | inline | 1.26 | 1.39 | 0.26 | 0.26 | 47.9 |
| 131072 | spawn-ttd | 1.37 | 1.94 | 0.37 | 0.37 | 50.7 |
| 131072 | worker-ttd | 1.27 | 1.48 | 0.27 | 0.27 | 53.0 |
| 196608 | inline | 1.79 | 2.25 | 0.79 | 0.79 | 51.7 |
| 196608 | spawn-ttd | 1.95 | 2.15 | 0.95 | 0.95 | 54.0 |
| 196608 | worker-ttd | 1.92 | 2.56 | 0.92 | 0.92 | 55.3 |
| 262144 | inline | 2.36 | 3.15 | 1.35 | 1.35 | 52.3 |
| 262144 | spawn-send | 4.56 | 7.70 | 1.55 | 1.31 | 201.5 |
| 262144 | spawn-ttd | 2.49 | 2.94 | 1.27 | 1.27 | 55.7 |
| 262144 | worker-send | 3.51 | 4.64 | 1.35 | 1.27 | 71.3 |
| 262144 | worker-ttd | 2.64 | 3.14 | 1.27 | 1.27 | 55.2 |
| 1048576 | inline | 8.97 | 9.55 | 5.97 | 5.36 | 58.9 |
| 1048576 | spawn-ttd | 13.18 | 14.15 | 4.05 | 2.40 | 84.1 |
| 1048576 | worker-ttd | 11.24 | 13.48 | 2.34 | 1.29 | 66.8 |
| 2097152 | inline | 18.27 | 19.32 | 12.00 | 11.26 | 72.0 |
| 2097152 | spawn-send | 50.23 | 69.15 | 11.05 | 2.46 | 300.7 |
| 2097152 | spawn-ttd | 27.06 | 30.74 | 8.27 | 4.25 | 101.3 |
| 2097152 | worker-send | 57.45 | 79.63 | 14.28 | 4.56 | 386.2 |
| 2097152 | worker-ttd | 27.88 | 32.66 | 8.99 | 4.62 | 99.4 |

A second run of 262144 and 2097152 bytes gave inline 1.55 / 13.02, spawn-ttd 1.35 / 10.25 and worker-ttd 1.30 / 11.07 ms main busy: the ranking at 2 MB held, the differences at 256 KB are noise.

- Isolate strategy: `spawnPerCall`. By the rule the two are a tie: at 256 KB they are equal within noise, at 1 MB `worker` holds main less (2.34 against 4.05 ms), at 2 MB `spawnPerCall` does in both runs (8.27 and 10.25 against 8.99 and 11.07 ms); neither's peak RSS is 1.5 times the other's. The tie goes to `spawnPerCall` because `Isolate.exit` hands the `Result` back without a copy (which grows with the response), a cancel is a kill of that call's isolate (Review focus 3 needs no reset of a shared worker), and nothing lives between calls.
- `inlineDecodeLimit`: 237568 bytes (232 KiB). Inline holds main less than `spawnPerCall` at 196608 bytes (0.79 against 0.95 ms) and more at 262144 (1.35 against 1.27, and 1.55 against 1.35 in the second run); the difference crosses zero at about 240300 bytes, rounded down to a multiple of 4 KB.
- Chunk transfer: `TransferableTypedData`. `SendPort.send` of each `Uint8List` costs as much main time and two to four times the peak RSS (201 against 56 MB at 256 KB, 301 against 101 MB at 2 MB) and is slower.
- Note for the docs (Task 15): the isolate cuts the longest stall at 2 MB from about 11 to 4 ms, but the total main time only by about 30%, since the isolate group's GC also pauses main.
