# Interceptors

A generated client sends every call through a `ClientPipeline`
(`typed_openapi_client`): a chain of interceptors, outermost first, and then
the `ClientTransport`. Interceptors add credentials, retry, log, cache or
answer calls themselves, and they see the call as the generated method
made it: the operation, the request and the typed result.

- [Building a client](#building-a-client)
- [Writing an interceptor](#writing-an-interceptor)
- [Changing each attempt: `onAttempt`](#changing-each-attempt-onattempt)
- [Watching the bytes: taps](#watching-the-bytes-taps)
- [Scopes and retries](#scopes-and-retries)
- [Answering without the network: `respond`](#answering-without-the-network-respond)
- [Two transports: `split`](#two-transports-split)
- [Event streams](#event-streams)
- [Decoding off the main isolate](#decoding-off-the-main-isolate)
- [What a failure carries](#what-a-failure-carries)
- [On the web](#on-the-web)
- [Recipes](#recipes)
- [Moving from Dio interceptors](#moving-from-dio-interceptors)

## Building a client

The root class of a generated client takes a pipeline, or builds one over a
bare transport:

```dart
final dio = Dio(BaseOptions(baseUrl: 'https://api.example.com'));

// No interceptors: the transport alone.
final plain = PetshopClient.withTransport(DioTransport(dio));

// With interceptors and defaults for every call.
final api = PetshopClient(
  ClientPipeline(
    transport: DioTransport(dio),
    interceptors: [RefreshOn401(auth.refresh), BearerAuth(auth.token)],
    defaults: const CallOptions(headers: {'x-app': 'shop'}),
  ),
);
```

## Writing an interceptor

An `Interceptor` has one method, `intercept(Exchange x, Next next)`. `x.request`
is the call as this link sees it (a `CallRequest`: the operation, method,
target, headers, body, cancel signal and `extra`); `next(request)` passes a
request on and completes with its `CallOutcome` (the status, the headers,
the byte counts, the time and the `Result`). A link may change the request
(`withHeader`, `copyWith`), call `next` again, or return an outcome of its
own.

`next` never throws an `Exception`: a failure below it, a transport error
or an interceptor's exception, comes back as a failure outcome, a
`TransportException` keeping its kind. An `Error` is a bug and is not
caught.

## Changing each attempt: `onAttempt`

`x.onAttempt(change)` registers a change that runs on the request of each
attempt just before it is encoded and sent. A token read there is the
token of the moment the attempt goes out, so a retry after a refresh sends
the new one ([`BearerAuth`](#recipes)).

## Watching the bytes: taps

`x.tap(open, limit: ...)` registers an observer: `open(attempt)` makes a
`BodyObserver` for each attempt, which sees the request chunks, the
response head, the response chunks (or, on an event stream, the events) and
the outcome. Each body is shown up to `limit` bytes (64 KiB by default);
past it the observer gets `truncated()`. Every method is synchronous and
gets an unmodifiable view of the bytes, not a copy, so a tap cannot hold the
socket back. What an observer throws goes to the zone, never into the call;
an `Exception` also detaches it for the rest of the attempt. A call with no
tap pays for none.

## Scopes and retries

Each link has its own scope. A change or a tap registered by a link
reaches every attempt below it, the retries of the links under it
included; when a link above sends the call again, the links below run
again and register again, so nothing is applied twice.

To retry, call `next` again. A body that can be sent once (a
`FileUpload.stream`) cannot be: a second attempt with it is a `StateError`,
so check `x.request.isReplayable` first. `x.wait(delay)` waits and ends
early when the call is cancelled.

## Answering without the network: `respond`

`next.respond(status, headers: ..., body: ...)` answers the call without
the transport: the operation's generated decoder reads the answer as it
reads a real response, and the taps see it as one attempt. Mocks, fault
injection and a response cache are built on it.

## Two transports: `split`

`ClientTransport.split(test, onTrue, onFalse)` sends each request through
one of two transports, for example the event streams through a streaming
adapter and the rest through the usual one:

```dart
final transport = ClientTransport.split(
  (request) => request.isEventStream,
  DioTransport(streamingDio),
  DioTransport(dio),
);
```

## Event streams

Every connection of an event stream, the first and each reconnection,
passes the whole chain from the top, so `onAttempt` changes and a
refresh-and-retry reach every reconnection; taps see the events instead of
the bytes. A retry interceptor should step aside for event streams
(`request.isEventStream`): they reconnect by `SseOptions`.

Three stream controls live in `SseOptions`:

- `SseReconnected(attempt)` is the stream item emitted when a reconnection
  opens, before its first event: refetch state there.
- `SseWake` (`SseOptions.wake`, one object may serve every stream of a
  client): `wakeUp(dropIfSilentFor: ...)` after the app returns from the
  background cuts a backoff wait short and drops a connection that heard
  nothing for that long; `reconnectNow()` reconnects at once after a
  network change. Neither counts as a failure.
- `maxEventLength` caps one event at 1 MiB by default; a longer one is an
  `SseDecodeError` and the stream goes on.

## Decoding off the main isolate

A JSON success is parsed as its bytes arrive and is never held whole. When
its `Content-Length` is under `ClientPipeline.inlineDecodeLimit` (232 KiB,
237568 bytes) it is parsed on the calling isolate; a larger body, one
without a `Content-Length`, or a compressed one (`Content-Encoding`: its
length is the compressed size, not the text to parse) is parsed and decoded in an isolate spawned for
the call, which gets the chunks as `TransferableTypedData` and returns only
the `Result`. The limit is where the two cost the main isolate the same in
our measurements (macOS arm64, AOT). The isolate cuts the longest stall of a
2 MB body from about 11 to 4 ms, but the total main-isolate time only by
about 30%, since the isolates of a group share the garbage collector, whose
pauses stop the main isolate too. An `Error` a decoder throws in the isolate
reaches the caller as a `DecodeWorkerError`.

## What a failure carries

`HttpError`, `UndocumentedStatus` and `DecodeError` carry `request`, a
`RequestMeta` with the `OperationInfo`, the method and the target, and
`HttpError` its `rawBody`. The target is the real path and query, ids
included: decide what of it reaches a crash reporter. A `DecodeError` of a
streamed success has no raw body; a tap shows the bytes to a developer.

## On the web

There are no isolates on the web (dart2js and dart2wasm): every body is
parsed inline, as it arrives. Browsers drop a `Cookie` header, and Dio's
default browser adapter delivers a body only when the connection closes, so
event streams need a streaming adapter there (see
[Web and platforms](../../typed_openapi_client/doc/web_and_platforms.md)).

## Recipes

Each recipe is an interceptor in the client package's tests, with a test of
the behaviour its name promises
([`recipes_test.dart`](../../typed_openapi_client/test/pipeline/recipes_test.dart)).
Copy and adapt them.

### Bearer token

[`bearer_auth.dart`](../../typed_openapi_client/test/pipeline/recipes/bearer_auth.dart)

```dart
final class BearerAuth implements Interceptor {
  const BearerAuth(this.token);

  final FutureOr<String?> Function() token;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) {
    x.onAttempt(
      (request) async => switch (await token()) {
        final token? => request.withHeader('authorization', 'Bearer $token'),
        null => request,
      },
    );
    return next(x.request);
  }
}
```

### Refresh on 401

[`refresh_on_401.dart`](../../typed_openapi_client/test/pipeline/recipes/refresh_on_401.dart):
put it outside `BearerAuth`. Calls that get 401 while a refresh runs share
it, and a call that left before a refresh and gets its 401 after it is sent
again without another refresh (a backend that rotates refresh tokens would
reject the second one and log the user out).

```dart
final class RefreshOn401 implements Interceptor {
  RefreshOn401(this.refresh);

  final Future<void> Function() refresh;

  Future<void>? _refreshing;
  int _generation = 0;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) async {
    final sentWith = _generation;
    final outcome = await next(x.request);
    if (outcome.statusCode != 401 || !x.request.isReplayable) return outcome;
    if (sentWith == _generation) {
      await (_refreshing ??= refresh().whenComplete(() {
        _generation++;
        _refreshing = null;
      }));
    }
    return next(x.request);
  }
}
```

### Back off on 429

[`backoff_429.dart`](../../typed_openapi_client/test/pipeline/recipes/backoff_429.dart):
waits `Retry-After` (delta-seconds), else a doubling delay, and steps aside
for event streams.

```dart
@override
Future<CallOutcome> intercept(Exchange x, Next next) async {
  final request = x.request;
  if (request.isEventStream || !request.isReplayable) return next(request);
  var outcome = await next(request);
  var backoff = delay;
  for (var retry = 0; retry < maxRetries; retry++) {
    if (outcome.statusCode != 429) break;
    await x.wait(_retryAfter(outcome) ?? backoff);
    backoff *= 2;
    outcome = await next(request);
  }
  return outcome;
}
```

### Share identical GETs in flight

[`dedupe.dart`](../../typed_openapi_client/test/pipeline/recipes/dedupe.dart):
calls that arrive while an identical GET is in flight get its outcome. The
shared request runs without a cancel signal: one caller's cancel (a
disposed widget) returns `Cancelled` to that caller only, and the others
still get the response. The `whenComplete` callback has a block body:
`remove` returns the very future `whenComplete` would then wait for.

```dart
@override
Future<CallOutcome> intercept(Exchange x, Next next) {
  final request = x.request;
  if (request.method != 'GET' || request.isEventStream) return next(request);
  final key = '${request.target} ${request.headers}';
  final shared = _inFlight[key] ??=
      next(request.copyWith(clearCancel: true)).whenComplete(() {
        _inFlight.remove(key);
      });
  final cancel = request.cancel;
  if (cancel == null) return shared;
  return Future.any([
    shared,
    cancel.whenCancelled.then((_) => _cancelled(x)),
  ]);
}
```

### Log as curl

[`curl_logger.dart`](../../typed_openapi_client/test/pipeline/recipes/curl_logger.dart):
a curl line per call and, through a tap, the status and the first 2 KB of
each body per attempt.

```dart
@override
Future<CallOutcome> intercept(Exchange x, Next next) {
  log(curl(x.request));
  x.tap((attempt) => _BodyLog(log, attempt), limit: limit);
  return next(x.request);
}
```

### A timeout for the whole call

[`call_timeout.dart`](../../typed_openapi_client/test/pipeline/recipes/call_timeout.dart):
a linked `CancelSignal` and a `Timer`; a call that runs out is a
`TransportError` of kind timeout, retries below it included.

```dart
@override
Future<CallOutcome> intercept(Exchange x, Next next) async {
  final signal = CancelSignal();
  final outer = x.request.cancel;
  unawaited(outer?.whenCancelled.then((_) => signal.cancel(outer.reason)));
  var timedOut = false;
  final timer = Timer(timeout, () {
    timedOut = true;
    signal.cancel('timeout');
  });
  try {
    final outcome = await next(x.request.copyWith(cancel: signal));
    if (!timedOut || outcome.result is! Cancelled) return outcome;
    return CallOutcome(
      request: outcome.request,
      result: TransportError<Object?, Object?>(
        TransportException(.timeout, 'The call took longer than $timeout.'),
        StackTrace.current,
      ),
      elapsed: outcome.elapsed,
    );
  } finally {
    timer.cancel();
  }
}
```

### Fault injection

[`fault_injection.dart`](../../typed_openapi_client/test/pipeline/recipes/fault_injection.dart):
answers the listed operations with a 503 through `next.respond`.

```dart
@override
Future<CallOutcome> intercept(Exchange x, Next next) =>
    operationIds.contains(x.request.operation.operationId)
    ? next.respond(status)
    : next(x.request);
```

## Moving from Dio interceptors

`DioTransport` sends through your `Dio` as it is, so its interceptors still
run for generated calls, below the pipeline. When you move a concern into
the pipeline:

- Remove a `DedupeInterceptor` (or any interceptor that answers or shares
  requests) from the `Dio` that generated calls use: the pipeline's
  `Dedupe` already shares them, and a second layer would hide the first's
  outcome.
- Authorization may stay in Dio while Retrofit or hand-written calls still
  use the same `Dio`; the pipeline's `BearerAuth` covers the generated calls
  only. Do not add the header in both places.
- Retries belong to one layer. A retry in Dio runs inside one pipeline
  attempt, invisible to the taps and to `CallOutcome`.
