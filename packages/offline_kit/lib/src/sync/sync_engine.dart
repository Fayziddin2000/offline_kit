import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:meta/meta.dart';

import '../document.dart';
import '../store.dart';
import 'conflict.dart';
import 'sync_adapter.dart';

/// Result of one sync run.
@immutable
class SyncReport {
  /// Number of records received from the server and applied.
  final int pulled;

  /// Number of local changes the server accepted.
  final int pushed;

  /// Number of conflicts that were resolved.
  final int conflicts;

  /// Number of local changes the server rejected permanently.
  final int rejected;

  /// Set when the run stopped because of an error; changes are kept and
  /// retried later.
  final Object? error;

  /// Creates a report.
  const SyncReport({
    this.pulled = 0,
    this.pushed = 0,
    this.conflicts = 0,
    this.rejected = 0,
    this.error,
  });

  /// Whether the sync finished without an error.
  bool get isSuccess => error == null;

  @override
  String toString() =>
      'SyncReport(pulled: $pulled, pushed: $pushed, '
      'conflicts: $conflicts, rejected: $rejected, error: $error)';
}

/// Pulls server changes (resolving conflicts), then pushes the outbox.
class SyncEngine {
  /// Local storage.
  final Store store;

  /// The backend.
  final SyncAdapter adapter;

  /// Collections to pull.
  final List<String> collections;

  /// Conflict resolver for collections without their own.
  final ConflictResolver defaultResolver;

  /// Conflict resolvers per collection.
  final Map<String, ConflictResolver> resolvers;

  /// Records per pull request.
  final int pullLimit;

  /// Changes per push request.
  final int pushBatchSize;

  /// Tombstones that are synced and older than this are removed locally.
  final Duration tombstoneRetention;

  Future<SyncReport>? _running;
  bool _runAgain = false;

  /// Creates the engine. Used internally by [OfflineKit].
  SyncEngine({
    required this.store,
    required this.adapter,
    required this.collections,
    required this.defaultResolver,
    this.resolvers = const {},
    this.pullLimit = 500,
    this.pushBatchSize = 100,
    this.tombstoneRetention = const Duration(days: 30),
  });

  /// Whether a sync is in progress.
  bool get isRunning => _running != null;

  /// Runs a sync. If one is already running, another run is queued right
  /// after it (so changes made during a sync are not missed) and both
  /// callers get the result of the last run.
  Future<SyncReport> sync() {
    if (_running != null) {
      _runAgain = true;
      return _running!;
    }
    return _running = _loop();
  }

  Future<SyncReport> _loop() async {
    try {
      SyncReport report;
      do {
        _runAgain = false;
        report = await _runOnce();
      } while (_runAgain && report.isSuccess);
      return report;
    } finally {
      _running = null;
    }
  }

  Future<SyncReport> _runOnce() async {
    var pulled = 0, pushed = 0, conflicts = 0, rejected = 0;
    try {
      for (final c in collections) {
        final r = await _pull(c);
        pulled += r.$1;
        conflicts += r.$2;
      }
      final p = await _push();
      pushed = p.$1;
      rejected = p.$2;
      await _purgeTombstones();
      return SyncReport(
        pulled: pulled,
        pushed: pushed,
        conflicts: conflicts,
        rejected: rejected,
      );
    } catch (e) {
      return SyncReport(
        pulled: pulled,
        pushed: pushed,
        conflicts: conflicts,
        rejected: rejected,
        error: e,
      );
    }
  }

  // ------------------------------------------------------------------ pull

  Future<(int, int)> _pull(String collection) async {
    final db = store.db;
    var pulled = 0, conflicts = 0;
    var cursor = await _cursor(collection);

    while (true) {
      final result = await adapter.pull(
        PullRequest(collection: collection, cursor: cursor, limit: pullLimit),
      );

      // Local versions with unsynced changes in this page => conflicts.
      // Resolvers run outside the transaction (they may be async user code).
      final pending = await _pendingDocs(
        collection,
        result.records.map((r) => r.id),
      );
      final resolutions = <String, (ConflictResolution, int)>{};
      for (final remote in result.records) {
        final local = pending[remote.id];
        if (local == null) continue;
        final (_, _, base) = local;
        if (base != null && remote.updatedAt <= base) continue; // seen already
        conflicts++;
        final resolver = resolvers[collection] ?? defaultResolver;
        final resolution = await resolver(
          SyncConflict(collection: collection, local: local.$1, remote: remote),
        );
        resolutions[remote.id] = (resolution, local.$2);
      }

      // A record edited locally after the conflict check above: do not move
      // the cursor past it, pull this page again in the next run instead.
      var raced = false;
      await db.transaction(() async {
        final ids = result.records.map((r) => r.id).toList();
        final locals = await _localRows(collection, ids);
        final versions = await _outboxVersions(collection, ids);
        final ops = <(String, List<Object?>)>[];

        for (final remote in result.records) {
          final resolved = resolutions[remote.id];
          final version = versions[remote.id];
          if (resolved == null) {
            if (pending.containsKey(remote.id)) {
              // Pending local edit on top of a server version we have seen.
              if (version == null) raced = true; // pushed meanwhile
              continue;
            }
            if (version != null) {
              raced = true;
              continue;
            }
            final op = _remoteOp(collection, remote, locals[remote.id]);
            if (op != null) ops.add(op);
          } else {
            final (resolution, expected) = resolved;
            if (version != expected) {
              raced = true;
              continue;
            }
            ops.addAll(
              _resolutionOps(
                collection,
                remote,
                resolution,
                locals[remote.id]?.updatedAt ?? 0,
              ),
            );
          }
          pulled++;
        }
        if (!raced) {
          ops.add((
            'INSERT INTO sync_cursors (collection, cursor, last_synced_at) VALUES (?, ?, ?) '
                'ON CONFLICT (collection) DO UPDATE SET cursor = excluded.cursor, '
                'last_synced_at = excluded.last_synced_at',
            [collection, result.cursor, store.clock().millisecondsSinceEpoch],
          ));
        }
        // One message to the database isolate for the whole page.
        await db.batch((b) {
          for (final (sql, args) in ops) {
            b.customStatement(sql, args);
          }
        });
      });
      db.notifyUpdates({
        TableUpdate.onTable(db.records),
        TableUpdate.onTable(db.outbox),
        TableUpdate.onTable(db.syncCursors),
      });

      if (raced) {
        _runAgain = true;
        break;
      }
      cursor = result.cursor;
      if (!result.hasMore || result.records.isEmpty) break;
    }
    return (pulled, conflicts);
  }

  static (String, List<Object?>) _upsertOp(
    String collection,
    String id,
    Map<String, dynamic> data,
    int updatedAt,
    bool deleted, {
    required int serverVersion,
  }) => (
    Store.upsertSql,
    [
      collection,
      id,
      Store.encodeData(data),
      updatedAt,
      deleted ? 1 : 0,
      serverVersion,
    ],
  );

  /// Statement that applies a server record without a local change, or null
  /// when there is nothing to do.
  (String, List<Object?>)? _remoteOp(
    String collection,
    RemoteRecord remote,
    _LocalRow? local,
  ) {
    if (local != null) {
      // Older than what we have seen, or exactly this version already
      // (e.g. the echo of our own push).
      if (local.base != null && remote.updatedAt < local.base!) return null;
      if (local.updatedAt == remote.updatedAt &&
          local.deleted == remote.deleted) {
        return null;
      }
    } else if (remote.deleted) {
      return null; // never had it
    }
    return _upsertOp(
      collection,
      remote.id,
      remote.deleted ? const {} : remote.data,
      remote.updatedAt,
      remote.deleted,
      serverVersion: remote.updatedAt,
    );
  }

  List<(String, List<Object?>)> _resolutionOps(
    String collection,
    RemoteRecord remote,
    ConflictResolution resolution,
    int localUpdatedAt,
  ) {
    final id = remote.id;
    switch (resolution) {
      case KeepRemote():
        return [
          (
            'DELETE FROM outbox WHERE collection = ? AND id = ?',
            [collection, id],
          ),
          _upsertOp(
            collection,
            id,
            remote.deleted ? const {} : remote.data,
            remote.updatedAt,
            remote.deleted,
            serverVersion: remote.updatedAt,
          ),
        ];
      case KeepLocal():
        // Just newer than the server's version, so the server accepts it
        // under last-write-wins, without inflating the clock.
        return [
          (
            'UPDATE records SET updated_at = ?, base_updated_at = ? '
                'WHERE collection = ? AND id = ?',
            [
              max(localUpdatedAt, remote.updatedAt + 1),
              remote.updatedAt,
              collection,
              id,
            ],
          ),
        ];
      case Merge(:final data):
        return [
          _upsertOp(
            collection,
            id,
            data,
            max(localUpdatedAt, remote.updatedAt) + 1,
            false,
            serverVersion: remote.updatedAt,
          ),
          (
            Store.enqueueSql,
            [collection, id, store.clock().millisecondsSinceEpoch],
          ),
        ];
    }
  }

  Future<Map<String, _LocalRow>> _localRows(
    String collection,
    List<String> ids,
  ) async {
    final out = <String, _LocalRow>{};
    await _chunked(ids, (chunk, placeholders) async {
      final rows = await store.db
          .customSelect(
            'SELECT id, updated_at, deleted, base_updated_at FROM records '
            'WHERE collection = ? AND id IN ($placeholders)',
            variables: [
              Variable.withString(collection),
              ...chunk.map(Variable.withString),
            ],
          )
          .get();
      for (final r in rows) {
        out[r.read<String>('id')] = _LocalRow(
          r.read<int>('updated_at'),
          r.read<int>('deleted') != 0,
          r.readNullable<int>('base_updated_at'),
        );
      }
    });
    return out;
  }

  Future<Map<String, int>> _outboxVersions(
    String collection,
    List<String> ids,
  ) async {
    final out = <String, int>{};
    await _chunked(ids, (chunk, placeholders) async {
      final rows = await store.db
          .customSelect(
            'SELECT id, version FROM outbox WHERE collection = ? AND id IN ($placeholders)',
            variables: [
              Variable.withString(collection),
              ...chunk.map(Variable.withString),
            ],
          )
          .get();
      for (final r in rows) {
        out[r.read<String>('id')] = r.read<int>('version');
      }
    });
    return out;
  }

  /// Runs [body] for chunks of [ids] that fit SQLite's variable limit.
  static Future<void> _chunked(
    List<String> ids,
    Future<void> Function(List<String> chunk, String placeholders) body,
  ) async {
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, min(i + 500, ids.length));
      await body(chunk, List.filled(chunk.length, '?').join(', '));
    }
  }

  // ------------------------------------------------------------------ push

  Future<(int, int)> _push() async {
    final db = store.db;
    var pushed = 0, rejected = 0;
    final attempted = <String>{};

    while (true) {
      final rows = await db
          .customSelect(
            'SELECT o.collection, o.id, o.version, r.data, r.updated_at, r.deleted '
            'FROM outbox o JOIN records r ON r.collection = o.collection AND r.id = o.id '
            'WHERE o.failed = 0 ORDER BY o.queued_at LIMIT ?',
            variables: [Variable.withInt(pushBatchSize)],
          )
          .get();

      final batch = <SyncChange, int>{};
      for (final row in rows) {
        final key =
            '${row.read<String>('collection')}\u0000${row.read<String>('id')}';
        if (!attempted.add(key)) {
          _runAgain = true; // edited during this push; push again right after
          continue;
        }
        final deleted = row.read<int>('deleted') != 0;
        batch[SyncChange(
          collection: row.read<String>('collection'),
          id: row.read<String>('id'),
          data: deleted ? const {} : Store.decodeData(row.read<String>('data')),
          updatedAt: row.read<int>('updated_at'),
          deleted: deleted,
        )] = row.read<int>(
          'version',
        );
      }
      if (batch.isEmpty) break;

      final PushResult result;
      try {
        result = await adapter.push(batch.keys.toList());
      } catch (e) {
        await _recordAttempt(batch.keys, e.toString());
        rethrow;
      }

      final ops = <(String, List<Object?>)>[];
      for (final MapEntry(key: change, value: version) in batch.entries) {
        final reason = result.rejected[change];
        if (reason != null) {
          rejected++;
          ops.add((
            'UPDATE outbox SET failed = 1, last_error = ?, attempts = attempts + 1 '
                'WHERE collection = ? AND id = ? AND version = ?',
            [reason, change.collection, change.id, version],
          ));
        } else {
          pushed++;
          ops
            ..add((
              'UPDATE records SET base_updated_at = ? WHERE collection = ? AND id = ? '
                  'AND (base_updated_at IS NULL OR base_updated_at < ?)',
              [
                change.updatedAt,
                change.collection,
                change.id,
                change.updatedAt,
              ],
            ))
            // Only clear if not edited again while the push was in flight.
            ..add((
              'DELETE FROM outbox WHERE collection = ? AND id = ? AND version = ?',
              [change.collection, change.id, version],
            ));
        }
      }
      await db.batch((b) {
        for (final (sql, args) in ops) {
          b.customStatement(sql, args);
        }
      });
      db.notifyUpdates({
        TableUpdate.onTable(db.records),
        TableUpdate.onTable(db.outbox),
      });
    }
    return (pushed, rejected);
  }

  Future<void> _recordAttempt(
    Iterable<SyncChange> changes,
    String error,
  ) async {
    final db = store.db;
    final message = error.substring(0, min(error.length, 500));
    await db.transaction(() async {
      for (final c in changes) {
        await db.customUpdate(
          'UPDATE outbox SET attempts = attempts + 1, last_error = ? '
          'WHERE collection = ? AND id = ?',
          variables: [
            Variable.withString(message),
            Variable.withString(c.collection),
            Variable.withString(c.id),
          ],
          updates: {db.outbox},
          updateKind: UpdateKind.update,
        );
      }
    });
  }

  // --------------------------------------------------------------- helpers

  Future<String?> _cursor(String collection) async {
    final row = await store.db
        .customSelect(
          'SELECT cursor FROM sync_cursors WHERE collection = ?',
          variables: [Variable.withString(collection)],
        )
        .getSingleOrNull();
    return row?.readNullable<String>('cursor');
  }

  /// Locally changed documents among [ids], with their outbox version and
  /// the newest server version seen.
  Future<Map<String, (OfflineDocument, int, int?)>> _pendingDocs(
    String collection,
    Iterable<String> ids,
  ) async {
    final out = <String, (OfflineDocument, int, int?)>{};
    await _chunked(ids.toList(), (chunk, placeholders) async {
      final rows = await store.db
          .customSelect(
            'SELECT r.collection, r.id, r.data, r.updated_at, r.deleted, '
            '1 AS pending, o.failed, o.last_error, o.version, r.base_updated_at '
            'FROM records r JOIN outbox o ON o.collection = r.collection AND o.id = r.id '
            'WHERE r.collection = ? AND r.id IN ($placeholders)',
            variables: [
              Variable.withString(collection),
              ...chunk.map(Variable.withString),
            ],
          )
          .get();
      for (final row in rows) {
        out[row.read<String>('id')] = (
          store.mapDoc(row),
          row.read<int>('version'),
          row.readNullable<int>('base_updated_at'),
        );
      }
    });
    return out;
  }

  Future<void> _purgeTombstones() {
    final cutoff = store
        .clock()
        .subtract(tombstoneRetention)
        .millisecondsSinceEpoch;
    return store.db.customUpdate(
      'DELETE FROM records WHERE deleted = 1 AND updated_at < ? AND NOT EXISTS '
      '(SELECT 1 FROM outbox o WHERE o.collection = records.collection AND o.id = records.id)',
      variables: [Variable.withInt(cutoff)],
      updates: {store.db.records},
      updateKind: UpdateKind.delete,
    );
  }
}

class _LocalRow {
  final int updatedAt;
  final bool deleted;
  final int? base;
  const _LocalRow(this.updatedAt, this.deleted, this.base);
}
