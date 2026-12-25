import 'package:meta/meta.dart';

/// A stored document.
@immutable
class OfflineDocument {
  /// Name of the collection the document belongs to.
  final String collection;

  /// Unique id of the document within its collection.
  final String id;

  /// The document's fields, as stored (JSON types; DateTime as ISO-8601 strings).
  final Map<String, dynamic> data;

  /// Time of the last change (local or from the server).
  final DateTime updatedAt;

  /// The document has local changes that are not on the server yet.
  final bool isPending;

  /// The server refused the last change of this document (see [syncError]).
  final bool hasSyncError;

  /// The reason the server gave when it rejected the last change.
  final String? syncError;

  /// Only true inside a [SyncConflict] for a locally deleted document.
  final bool isDeleted;

  /// Creates a document. Documents are normally created by offline_kit.
  const OfflineDocument({
    required this.collection,
    required this.id,
    required this.data,
    required this.updatedAt,
    this.isPending = false,
    this.hasSyncError = false,
    this.syncError,
    this.isDeleted = false,
  });

  /// Shortcut for `data[field]`.
  dynamic operator [](String field) => data[field];

  @override
  String toString() => 'OfflineDocument($collection/$id, $data)';
}
