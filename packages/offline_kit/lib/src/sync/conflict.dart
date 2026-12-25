import 'dart:async';

import 'package:meta/meta.dart';

import '../document.dart';
import 'sync_adapter.dart';

/// A document was changed locally (not yet pushed) and on the server.
@immutable
class SyncConflict {
  /// Collection of the conflicting document.
  final String collection;

  /// The local, unsynced version. [OfflineDocument.isDeleted] is true when
  /// the document was deleted locally.
  final OfflineDocument local;

  /// The version that came from the server.
  final RemoteRecord remote;

  /// Creates a conflict. Conflicts are created by offline_kit during sync.
  const SyncConflict({
    required this.collection,
    required this.local,
    required this.remote,
  });
}

/// What to do with a [SyncConflict].
sealed class ConflictResolution {
  const ConflictResolution();

  /// Keep the local version and push it (overwrites the server).
  const factory ConflictResolution.keepLocal() = KeepLocal;

  /// Take the server version and drop the local change.
  const factory ConflictResolution.keepRemote() = KeepRemote;

  /// Save [data] as the new version and push it.
  const factory ConflictResolution.merge(Map<String, dynamic> data) = Merge;
}

/// See [ConflictResolution.keepLocal].
final class KeepLocal extends ConflictResolution {
  /// Keeps the local version.
  const KeepLocal();
}

/// See [ConflictResolution.keepRemote].
final class KeepRemote extends ConflictResolution {
  /// Keeps the server version.
  const KeepRemote();
}

/// See [ConflictResolution.merge].
final class Merge extends ConflictResolution {
  /// The merged document fields.
  final Map<String, dynamic> data;

  /// Saves [data] as the new version.
  const Merge(this.data);
}

/// Decides how a [SyncConflict] is resolved. May be async.
/// Use one of [ConflictStrategy] or write your own.
typedef ConflictResolver =
    FutureOr<ConflictResolution> Function(SyncConflict conflict);

/// Built-in conflict strategies.
abstract final class ConflictStrategy {
  /// Default. The version with the newest change wins.
  static ConflictResolution lastWriteWins(SyncConflict c) =>
      c.local.updatedAt.millisecondsSinceEpoch > c.remote.updatedAt
      ? const ConflictResolution.keepLocal()
      : const ConflictResolution.keepRemote();

  /// The server version always wins.
  static ConflictResolution serverWins(SyncConflict c) =>
      const ConflictResolution.keepRemote();

  /// The local version always wins.
  static ConflictResolution clientWins(SyncConflict c) =>
      const ConflictResolution.keepLocal();

  /// Field-level merge: fields changed on both sides take the newer side,
  /// all other fields from both versions are kept.
  static ConflictResolution mergeFields(SyncConflict c) {
    if (c.local.isDeleted || c.remote.deleted) return lastWriteWins(c);
    final localNewer =
        c.local.updatedAt.millisecondsSinceEpoch > c.remote.updatedAt;
    return ConflictResolution.merge(
      localNewer
          ? {...c.remote.data, ...c.local.data}
          : {...c.local.data, ...c.remote.data},
    );
  }
}
