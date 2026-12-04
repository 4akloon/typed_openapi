import 'package:typed_openapi_client/typed_openapi_client.dart';

/// One element of a benchmark body, decoded the way a generated model is:
/// through [JsonReader], with a nested object, a list, a date-time and an
/// enum-like string.
final class BenchItem {
  /// Creates an item.
  const BenchItem({
    required this.id,
    required this.name,
    required this.email,
    required this.createdAt,
    required this.status,
    required this.address,
    required this.tags,
    this.score,
  });

  /// Decodes an item from [json]; throws `JsonDecodeException` when it does
  /// not match.
  factory BenchItem.fromJson(Map<String, Object?> json) {
    final r = JsonReader(json, schema: 'BenchItem');
    return BenchItem(
      id: r.required('id', JsonReader.asInt),
      name: r.required('name', JsonReader.asString),
      email: r.required('email', JsonReader.asString),
      createdAt: r.required('createdAt', JsonReader.asDateTime),
      status: r.required('status', JsonReader.asString),
      address: r.required(
        'address',
        JsonReader.objectOf(BenchAddress.fromJson),
      ),
      tags: r.required('tags', JsonReader.listOf(JsonReader.asString)),
      score: r.optional('score', JsonReader.asDouble),
    );
  }

  /// The id.
  final int id;

  /// The name.
  final String name;

  /// The e-mail address.
  final String email;

  /// When the item was made.
  final DateTime createdAt;

  /// One of a few status values.
  final String status;

  /// The nested address.
  final BenchAddress address;

  /// Free tags.
  final List<String> tags;

  /// An optional score.
  final double? score;

  @override
  bool operator ==(Object other) =>
      other is BenchItem &&
      other.id == id &&
      other.name == name &&
      other.email == email &&
      other.createdAt == createdAt &&
      other.status == status &&
      other.address == address &&
      const DeepEquality().equals(other.tags, tags) &&
      other.score == score;

  @override
  int get hashCode => const DeepEquality().hash([
    id,
    name,
    email,
    createdAt,
    status,
    address,
    tags,
    score,
  ]);
}

/// The nested object of a [BenchItem].
final class BenchAddress {
  /// Creates an address.
  const BenchAddress({required this.city, required this.street, this.zip});

  /// Decodes an address from [json].
  factory BenchAddress.fromJson(Map<String, Object?> json) {
    final r = JsonReader(json, schema: 'BenchAddress');
    return BenchAddress(
      city: r.required('city', JsonReader.asString),
      street: r.required('street', JsonReader.asString),
      zip: r.optional('zip', JsonReader.asString),
    );
  }

  /// The city.
  final String city;

  /// The street.
  final String street;

  /// The postal code.
  final String? zip;

  @override
  bool operator ==(Object other) =>
      other is BenchAddress &&
      other.city == city &&
      other.street == street &&
      other.zip == zip;

  @override
  int get hashCode => Object.hash(city, street, zip);
}
