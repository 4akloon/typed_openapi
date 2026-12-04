import 'package:meta/meta.dart';

/// A JSON request body that keeps its value: an interceptor reads the model
/// as [value], and the body is encoded with [encode] on each attempt.
@immutable
final class JsonBody<T> {
  /// Creates a body of [value], written as JSON by [encode].
  const JsonBody(this.value, this.encode);

  /// The value sent, usually a generated model.
  final T value;

  /// Turns [value] into the JSON value written.
  final Object? Function(T value) encode;

  /// The JSON value of [value].
  Object? toJson() => encode(value);
}
