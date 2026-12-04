import 'api_snapshot.dart';
import 'lock_format1.dart';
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
  /// A text whose first character that is not white space is `{` is read
  /// as format 1 ([LockFormat1]). A byte order mark and CRLF line endings,
  /// which an editor or Git for Windows (`core.autocrlf`) may give the
  /// committed file, are read as if absent. Throws a [FormatException] when
  /// [text] is not a lock of a known format; for format 2 its message names
  /// the line.
  Map<String, ApiSnapshot> decode(String text) {
    final body = text.startsWith('\uFEFF') ? text.substring(1) : text;
    return body.trimLeft().startsWith('{')
        ? const LockFormat1().decode(body)
        : const LockReader().read(body.replaceAll('\r\n', '\n'));
  }
}
