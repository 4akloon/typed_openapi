import 'api_snapshot.dart';
import 'lock_reader.dart';
import 'lock_writer.dart';

/// Reads and writes the snapshots of clients as the text of
/// `typed_openapi.lock` (M12, decision 6), in format 2: a line per type
/// and per member, so a change of the API is a readable change of the
/// file, with what can be derived left out.
final class SnapshotText {
  /// Creates the codec.
  const SnapshotText();

  /// The version of the format written.
  static const version = 2;

  /// The text of [clients], by client name.
  String encode(Map<String, ApiSnapshot> clients) =>
      const LockWriter().write(clients);

  /// The snapshots of [text] by client name.
  ///
  /// Throws a [FormatException] when [text] is not a lock of a known
  /// format; for format 2 its message names the line.
  Map<String, ApiSnapshot> decode(String text) => const LockReader().read(text);
}
