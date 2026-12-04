// dart2wasm has dart:isolate but no ReceivePort, so the condition is
// dart:io, which only native platforms have.
export 'off_isolate_decoder_web.dart'
    if (dart.library.io) 'off_isolate_decoder_io.dart';
