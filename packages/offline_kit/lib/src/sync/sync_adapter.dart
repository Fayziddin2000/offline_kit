import 'package:meta/meta.dart';

/// Connects offline_kit to a backend. Implement it to sync with any server;
/// ready-made adapters: [RestSyncAdapter], `SupabaseSyncAdapter`
/// (offline_kit_supabase), `FirestoreSyncAdapter` (offline_kit_firestore).
///
/// Throw from either method on a temporary failure (no network, 5xx, timeout):
/// offline_kit keeps the changes and retries with backoff.
abstract interface class SyncAdapter {
  /// Returns records of [PullRequest.collection] changed on the server after
  /// [PullRequest.cursor] (null = from the beginning).
  Future<PullResult> pull(PullRequest request);

  /// Sends local changes. Report changes the server will never accept (for
  /// example validation errors) in [PushResult.rejected]; everything else is
  /// treated as stored.
  Future<PushResult> push(List<SyncChange> changes);
}

/// One local change to send to the server.
@immutable
class SyncChange {
  /// Collection of the changed document.
  final String collection;

  /// Id of the changed document.
  final String id;

  /// The document's fields; empty when [deleted].
  final Map<String, dynamic> data;

  /// Logical clock of the change in milliseconds since epoch.
  final int updatedAt;

  /// The document was deleted.
  final bool deleted;

  /// Creates a change. Changes are created by offline_kit from the outbox.
  const SyncChange({
    required this.collection,
    required this.id,
    required this.data,
    required this.updatedAt,
    required this.deleted,
  });

  /// JSON form, as sent by [RestSyncAdapter].
  Map<String, dynamic> toJson() => {
    'collection': collection,
    'id': id,
    'data': data,
    'updatedAt': updatedAt,
    'deleted': deleted,
  };

  @override
  bool operator ==(Object other) =>
      other is SyncChange && other.collection == collection && other.id == id;

  @override
  int get hashCode => Object.hash(collection, id);

  @override
  String toString() => 'SyncChange($collection/$id, deleted: $deleted)';
}

/// A record as stored on the server.
@immutable
class RemoteRecord {
  /// Id of the document.
  final String id;

  /// The document's fields; ignored when [deleted].
  final Map<String, dynamic> data;

  /// Logical clock of the server version, the `updatedAt` of the change that
  /// produced it.
  final int updatedAt;

  /// The document was deleted on the server (a tombstone).
  final bool deleted;

  /// Creates a record. Adapters build these from server responses.
  const RemoteRecord({
    required this.id,
    required this.data,
    required this.updatedAt,
    this.deleted = false,
  });

  /// Parses `{"id", "data", "updatedAt", "deleted"}`.
  factory RemoteRecord.fromJson(Map<String, dynamic> json) => RemoteRecord(
    id: json['id'] as String,
    data: Map<String, dynamic>.from((json['data'] as Map?) ?? const {}),
    updatedAt: (json['updatedAt'] as num).toInt(),
    deleted: json['deleted'] as bool? ?? false,
  );
}

/// Parameters of one [SyncAdapter.pull] call.
@immutable
class PullRequest {
  /// Collection to pull.
  final String collection;

  /// Position returned by the previous pull ([PullResult.cursor]); null for
  /// the first pull.
  final String? cursor;

  /// Maximum number of records to return.
  final int limit;

  /// Creates a pull request.
  const PullRequest({required this.collection, this.cursor, this.limit = 500});
}

/// Response of one [SyncAdapter.pull] call.
@immutable
class PullResult {
  /// Changed records, oldest change first.
  final List<RemoteRecord> records;

  /// Where the next pull continues. Stored by offline_kit and passed back.
  final String? cursor;

  /// More records are available right now; offline_kit pulls again at once.
  final bool hasMore;

  /// Creates a pull result.
  const PullResult({required this.records, this.cursor, this.hasMore = false});
}

/// Response of one [SyncAdapter.push] call.
@immutable
class PushResult {
  /// Changes the server refused permanently, with the reason.
  final Map<SyncChange, String> rejected;

  /// Creates a result; changes not in [rejected] count as stored.
  const PushResult({this.rejected = const {}});

  /// All changes were stored.
  const PushResult.ok() : rejected = const {};
}
