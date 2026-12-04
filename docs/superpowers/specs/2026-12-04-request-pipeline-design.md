# Request pipeline: interceptors, isolate decoding, minimum memory — design

**Date:** 2026-12-04.

**Why now:** the first real user, the Zeely app, is moving every call of its `core-api` to a generated client (pilot `packages/zeely_api` on 0.3.1). Its wishlist ("typed_openapi: побажання на покращення") shows that the client cannot replace Retrofit + Dio without changing behaviour: two identical parallel requests through the app's `DedupeInterceptor` share one read-once response stream and the second fails with `StateError`; multipart cannot be re-sent after 401/429; interceptors see opaque byte streams; `ResponseReader` and the generated decoders run in the caller's isolate, so parsing is worse than on Retrofit with its isolate transformer. The owner's direction: the client core becomes **its own HTTP client oriented at generated code**: minimum memory, maximum throughput, JSON decoding and `fromJson` off the UI isolate, the best of Dio (interceptors, cancel, progress, timeouts, retries, form and multipart), our own fast transport as the default later, and Dio as an adapter with honestly reduced capabilities where Dio cannot do something (SSE on the web with its default adapter).

**Release:** 0.4.0. Everything in this document, the isolate decoding of section 5 included, is one release; there is no other 0.4.0 design. The plan builds on the 0.3.2 patch once it is merged. That patch is separate and lands first: the badResponse guard in `DioTransport`, a re-listenable multipart body (`Stream.multi` around `MultipartEncoder._write`) and `JsonReader.asInt` accepting whole doubles within ±2^53. Its multipart fix becomes redundant here (decision 2 re-encodes per attempt) and may be replaced; it exists for 0.3.x users. The schema-tolerance items of the wishlist (defaults, open request enums, error modes) are a later release (0.5.0) with their own design, so 0.4.0 has one `### Output changes` entry and one corpus-lock and golden update (my call).

**Earlier stages:** [M11b](2026-10-19-m11b-transport-split-design.md) (client core, `ClientTransport`, Dio adapter), [M10](2026-10-13-m10-sse-design.md) and [SSE defaults](2026-10-20-sse-defaults-and-open-retry-design.md) (reconnection).

The owner took these decisions in a conversation; "my call" marks what the author chose. Breaking the public API and changing generated code is allowed (pre-1.0, a minor release).

## Goals

- **Memory first.** No whole body, extra copy or intermediate string is held where a streaming or single-copy path exists. In production no large JSON (request or response) and no whole large response body lives in the UI isolate; a response below the threshold of section 5 is parsed inline on purpose, because an isolate hop costs more than parsing it.
- **Throughput.** JSON parsing and `fromJson` of large responses run in another isolate; small responses do not pay an isolate hop.
- **One interceptor system** that fully replaces Dio interceptors for an app that drops Dio: auth headers, token refresh with retry, 429 backoff, dedupe, logging (curl, ISpect), fault injection in QA builds, per-call timeouts, per-operation metadata. It works with every transport.
- **Same on the wire through any transport**, as today: the core builds every request and reads every response.

## Non-goals

- The new default transport (`dart:io`, Rust over FFI, fetch on the web). It is the next design; this one only makes it possible (a transport is the last link, see 1).
- A response cache. Not now; the pipeline must allow one (see 11) and a roadmap entry records it.
- Typed reading of the JSON body by production interceptors: the owner confirmed none is needed.

## Anti-goals

- A global flag such as `captureBodies` that changes what the pipeline keeps. Whether bodies are observed follows from the interceptors registered, nothing else.
- An interceptor order that silently breaks retries (a retried request carrying a stale token).
- Buffering a one-shot body (`FileUpload.stream`) so it can be retried.

## Approaches considered

Interceptor shape (explored by a separate review, then chosen by the owner):

| | Shape | Verdict |
|---|---|---|
| D1 | One class with optional phase methods (Dio style) | Rejected: needs a declared phase set (the flag again); dedupe does not fit |
| D2 | One interface per phase, found by type | Safe ordering, but three concepts |
| **D3** | **One chain, `intercept(exchange, next)`, like `gql_link` / Apollo Link, OkHttp, shelf** | **Chosen**, with D2's two protections moved onto the exchange (decisions 3 and 4) |
| D4 | Interceptors as stream transformers over call events | Rejected: an event object and a stream hop per chunk per layer, also in production |

Where network I/O runs:

| | Shape | Verdict |
|---|---|---|
| A | A worker isolate owns network, encoding, decoding | Rejected: no Dio adapter, cancel/progress/SSE/file streams through ports |
| **B** | **Network in the main isolate; each response chunk is copied once into the decoding isolate; only models come back** | **Chosen**: one path for every transport; chunks in flight are the only body bytes in the UI isolate |
| C | Everything on main, an optional decode hook | Rejected: does not meet the memory and throughput goals |

## Decisions

### 1. A chain of links; the transport is the last link

```dart
abstract interface class Interceptor {
  Future<CallOutcome> intercept(Exchange x, Next next);
}
typedef Next = Future<CallOutcome> Function(CallRequest request);
```

- `ClientPipeline(transport:, interceptors: [...], defaults:)` (name: my call) holds the transport and the list. Interceptors run in list order, outermost first; the transport (`ClientTransport`, the M11b contract) is the terminal link.
- `ClientTransport.split(bool Function(CallRequest) test, ClientTransport a, ClientTransport b)` routes a call, like `Link.split`: an app sends event streams through a second Dio or a second transport without a dedicated parameter (wishlist item "separate Dio for SSE").
- `CallRequest` is immutable (`withHeader`, `copyWith`): `operation` (`OperationInfo`), `method`, `target`, `headers`, `body` (**the model as the generated method passed it**, not its JSON), `isReplayable` (false when the body or a part is a `FileUpload.stream`), `isEventStream`, `cancel`, `extra`.
- `CallOutcome`: `request`, `statusCode` (null when no response came), `headers`, `bytesIn`, `bytesOut`, `elapsed`, `result` (`Result<Object?, Object?>`; the core casts it back to the operation's types, my call: the interceptor API stays non-generic). No body bytes, no JSON.
- `Next.respond(statusCode, headers, Stream<List<int>> body)` short-circuits the transport and runs the generated decoder on the given body: fault injection, mocks, and later a disk cache.
- An `Exception` thrown by an interceptor becomes a `Failure` (a `TransportException` keeps its kind); an `Error` is not caught, as today.

### 2. Retries call `next` again; an attempt is every arrival at the transport

- A retrying interceptor (429 backoff, refresh on 401) calls `next` again. There is no separate retry mechanism.
- Every time a request reaches the terminal link the core starts an attempt: it numbers it, applies the `onAttempt` changes (decision 4), opens the body observers (decision 3), **encodes the body again from the model**, sends, and feeds the decoder. Nothing encoded is kept between attempts.
- `x.wait(duration)` waits and is cut short by the call's cancel (the `CancellableWait` of SSE today).
- A second `next` on a request whose `isReplayable` is false throws `StateError`: a bug of the interceptor, not a user-input problem.
- Progress callbacks count per attempt (wishlist item "progress without double counting" moves here from 0.3.2).

### 3. Body observers: taps registered on the exchange, one observer per attempt

```dart
x.tap((int attempt) => BodyObserver(...), limit: 64 * 1024);

abstract interface class BodyObserver {
  void requestChunk(Uint8List chunk);
  void responseHead(ResponseHead head);
  void responseChunk(Uint8List chunk);
  void event(SseMessage message);
  void truncated();
  void done(CallOutcome outcome);
}
```

- An interceptor that wants bytes (logger, curl, ISpect) registers a factory on the exchange before calling `next`. Nothing happens until the request reaches the transport; then the core calls the factory for that attempt and shows the observer every request chunk before the socket and every response chunk before the decoder.
- An observer gets the same chunk object as an unmodifiable view (`asUnmodifiableView`): no copy. It keeps what it wants, up to its `limit`, which the core enforces: past it the observer gets `truncated()` and nothing more (on an endless event stream it simply stops receiving bytes).
- Observer methods are synchronous `void`: a slow observer cannot stall the socket or make the core buffer. Asynchronous work is the observer's own queue and memory.
- An `Exception` from an observer detaches it for that call and goes to `Zone.current.handleUncaughtError`; the call goes on. An `Error` propagates outside the byte path, so the call still completes.
- With no taps the tee loop is empty: production pays nothing. Event streams show observers `event(SseMessage)` rather than raw bytes.
- Dedupe: only the leader's exchange reaches the transport, so only its observers see bytes; followers get the shared outcome.

### 4. Per-attempt request changes: `x.onAttempt`

```dart
x.onAttempt((CallRequest r) async =>
    r.withHeader('authorization', 'Bearer ${await tokens.current}'));
```

- The core applies the registered changes, in registration order, right before each attempt at the transport. Auth may sit anywhere in the list and every attempt (a 429 retry, a retry after refresh, an SSE reconnect) reads the token at send time.
- **Scope rule** (applies to taps too): a registration lives in the `next` call it was made in and in everything below it. Each `next` gives the links below a fresh child scope that inherits the registrations from above; when `next` returns, the registrations made below it are gone. A retry from an outer link therefore never duplicates an inner link's hook or tap.
- A change that does not care about attempts still writes `next(x.request.withHeader(...))`.

### 5. Network in the main isolate, decoding where it is cheapest

- The transport reads in the main isolate (decision B). Small responses are decoded inline; large ones in another isolate. Chunks go straight from the transport, through the observers, into the decoder; `ResponseReader.readAll` (the one place that buffers a whole body today) goes away for JSON responses.
- **Threshold.** A response whose `Content-Length` is below a threshold (a client default, about 32 KB, tuned by benchmark; changing it is optional) is parsed inline on main, incrementally from chunks. Above it, or with no `Content-Length`, it goes to another isolate: each chunk is copied once (`TransferableTypedData` or `SendPort.send`), parsed incrementally there (the chunked sink of `utf8.decoder.fuse(json.decoder)`), the generated decoder runs there, and only the `Result` comes back.
- Whether that isolate is spawned per call and returns with `Isolate.exit` (no copy back, a spawn per call) or is a long-lived worker (a copy of the model graph back) is decided by a benchmark during implementation (my call to defer). The benchmark (my call): a harness in `packages/typed_openapi_tool`, compiled with `dart compile exe` (AOT, as an app runs), decoding generated models from JSON bodies of 2 KB, 32 KB, 256 KB and 2 MB (a list of objects shaped like a typical API response), measuring per call the latency (p50, p95), the time the main isolate is busy, and the peak RSS. The strategy with the lower main-isolate time at 256 KB and above wins unless its peak RSS is more than 1.5 times the other's; the threshold is the largest size at which inline parsing keeps the main isolate busy for less than the isolate hop costs. The numbers go into the plan's ledger. A check on a phone in the Zeely pilot is welcome but not required to finish this work.
- The generated decoders are static closures today and move between isolates; a closure that cannot be sent is a bug of the generated code, not a silent fallback (my call, against the wishlist's "silent inline fallback").
- Raw bodies on failures follow decision 9.
- Text and bytes responses (`ResponseKind.text`, `.bytes`) are read whole as today: the caller asked for the whole value.
- Request bodies: the generated method passes the model; the terminal link calls its `toJson` and writes bytes with `JsonUtf8Encoder` (no intermediate `String`), once per attempt. Encoding stays on main (my call: large JSON uploads are rare in a mobile app; moving it to the worker is a later optimisation).
- **Web:** no isolates (conditional import), so everything is inline, still incremental. dart2js's chunked JSON sink buffers the text and calls `JSON.parse` at the end: the bytes are saved, the string is not. An honest limit.

### 6. Event streams through the same chain

- `SseReconnector` and the open retry call the whole chain once per connection, from the top: every reconnect passes the interceptors and the `onAttempt` changes (a fresh token on reconnect).
- A retrying interceptor sees `CallRequest.isEventStream` and steps aside: reconnection policy stays in `SseOptions`.
- Events are decoded on main by default (they are small; two isolate hops per event cost more than the parse).
- A cap on the size of one event (line and data buffers in `SseBlockDecoder` grow without a limit today): past it the event is an `SseDecodeError` and the buffer is dropped. Default and name are the builder's call.

### 7. Generated code

- A group and the root client take the pipeline instead of `(ClientTransport, {CallOptions defaults})`: `ZeelyApi(ClientPipeline pipeline)`, plus a convenience constructor over a bare transport (exact names: builder's call, through `RootNames` reservations as today).
- A method passes the body model and its encoder instead of `body.toJson()`; the decoder closure is unchanged. This changes every generated client: the CHANGELOG has an `### Output changes` entry and the corpus lock and goldens are updated.

### 8. The Dio adapter

- `DioTransport` keeps `responseType: stream` (the earlier wishlist decision to switch to `.bytes` is withdrawn: Dio would buffer the whole body and stop incremental parsing). Dedupe is the app's interceptor in our pipeline, sharing the immutable `Result`; the app removes it from its Dio for generated calls.
- The badResponse guard (0.3.2) stays: an error response with any data is a response.
- Auth and token refresh may stay in the app's Dio while Retrofit calls still exist; the pipeline does not require moving them.

### 9. Failures carry the raw body and the request

The owner chose the wishlist's version over a memory-lean one (an `operation` reference alone):

- `HttpError`, `UndocumentedStatus` and `DecodeError` carry `rawBody` and `request` (`RequestMeta`: the `OperationInfo`, the method and the target). `TransportError` and `Cancelled` are unchanged.
- `rawBody` is the parsed JSON value of a JSON body, the text of a text body, the bytes of any other (as `UndocumentedStatus.rawBody` is today). `HttpError` therefore holds its body twice, typed and raw: accepted.
- A response of status 400 or more is buffered whole by the core (error bodies are small) and parsed from that buffer, so a body that is not valid JSON still gives its text as `rawBody` (my call). A 2xx body that fails to parse is streamed and carries no raw bytes; a tap shows them to a developer.
- The target holds the real path and query, ids included: what reaches a crash reporter is the app's choice (document it next to the field).

### 10. Event stream controls

- **`SseReconnected(attempt)`**, a new `SseItem` variant, is emitted right after a reconnection opens and before its first event; the first connection gives none (its success is the `Success` of `openEvents`). It sits in the stream so a consumer refetches state exactly between the old and the new events. A breaking change for exhaustive switches.
- **`SseWake`**, a control object in `SseOptions` (a client default works: one object wakes every open stream of the client), built on `ConnectionSignals`, `ReconnectionPlan` and `IdleTimeout`:
  - `wakeUp({Duration? dropIfSilentFor})`: cuts a backoff or cooldown wait short, resets the attempt count, and drops the current connection when no chunk arrived for longer than given. Not a failure; the stream goes on.
  - `reconnectNow()`: drops the current connection at once and reconnects without delay (a network change), not counted as a failure; `Last-Event-ID` is kept and `SseReconnected` follows.
- A 401 on a reconnect is the pipeline's business: a refresh-on-401 interceptor refreshes once and calls `next` again (decision 6: every reconnect passes the chain). No `retryDelay` option.

### 11. What the pipeline must allow later (roadmap)

- **Response cache:** in memory (an interceptor keeps the immutable `Result`), or an HTTP disk cache (`ETag`, `If-None-Match`, 304, `Cache-Control`): a tap writes chunks to a file as they pass, and `next.respond` replays the stored body through the decoder. Add the entry to `docs/roadmap.md`.
- **A transport that delivers chunks to the decoding isolate directly** (Rust posting to a native port): the core then copies chunks back to main only for calls with taps, which it knows from the exchange.

## How the wishlist items map onto this design

| Wishlist item | Here |
|---|---|
| Response readable more than once (dedupe) | Dedupe interceptor shares the `Result`; Dio stays a stream (8) |
| Request body that can be re-sent | Re-encoded from the model per attempt (2); one-shot streams refuse a second `next` |
| JSON body as a map for interceptors | `CallRequest.body` is the model; bytes through a tap (3) |
| Progress without double counting | Per attempt (2) |
| Per-call timeout | An interceptor over `x.request.cancel` and `x.wait`, transport-agnostic |
| `extra` per operation | `CallRequest.operation` and `extra` |
| Separate Dio for SSE | `ClientTransport.split` (1) |
| Isolate decoding section | Threshold and isolate (5) |
| Fault injection | `next.respond` (1) |
| Raw body and request metadata on errors | Decision 9 |
| Signal after a successful reconnect | `SseReconnected` (10) |
| Wake after background, forced reconnect | `SseWake` (10) |
| Pause after 401 | The refresh interceptor (10) |

## Constraints

- Dart 3.10, pure Dart, VM, dart2js and dart2wasm; `dart:isolate` only behind a conditional import.
- CLAUDE.md code rules and size limits; the client's own size ratchet.
- Same request bytes on the wire as 0.3.x for the same call (the conformance suite and the multipart byte tests stay green).
- Deterministic generated output.

## Left to the builder

- Exact names (`ClientPipeline`, `Exchange`, `CallOutcome`, the convenience constructor), file layout and the package split inside `typed_openapi_client`.
- The threshold value and the isolate strategy, by benchmark.
- The SSE event size cap value.
- Ready-made interceptors shipped with the package (a 429/backoff one and a curl logger are candidates); none is required by this design.

## Open questions (author's defaults)

1. Request bodies are encoded on main (5); a worker encoder waits for a measured need.
2. `CallOutcome.result` is `Result<Object?, Object?>` (1); a generic interceptor API is not worth its weight.
