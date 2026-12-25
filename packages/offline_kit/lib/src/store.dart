// Internal: not exported from package:offline_kit.
// ignore_for_file: public_member_api_docs

import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import 'database.dart';
import 'document.dart';

/// Low-level storage operations shared by collections and the sync engine.
class Store {
  final OfflineDatabase db;
  final DateTime Function() clock;
  final bool Function(String collection) isSynced;

  /// Called after every local write to a synced collection.
  void Function()? onLocalChange;

  Store(this.db, {required this.clock, required this.isSynced});

  static const selectDocs = '''
SELECT r.collection, r.id, r.data, r.updated_at, r.deleted,
       o.id IS NOT NULL AS pending,
       COALESCE(o.failed, 0) AS failed,
       o.last_error
FROM records r
LEFT JOIN outbox o ON o.collection = r.collection AND o.id = r.id''';

  static const upsertSql =
      'INSERT INTO records (collection, id, data, updated_at, deleted, base_updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?) '
      'ON CONFLICT (collection, id) DO UPDATE SET '
      'data = excluded.data, updated_at = excluded.updated_at, '
      'deleted = excluded.deleted, '
      'base_updated_at = COALESCE(excluded.base_updated_at, records.base_updated_at)';

  static const enqueueSql =
      'INSERT INTO outbox (collection, id, version, queued_at) VALUES (?, ?, 1, ?) '
      'ON CONFLICT (collection, id) DO UPDATE SET '
      'version = outbox.version + 1, queued_at = excluded.queued_at, '
      'attempts = 0, failed = 0, last_error = NULL';

  Set<TableInfo> get docTables => {db.records, db.outbox};

  OfflineDocument mapDoc(QueryRow row) => OfflineDocument(
    collection: row.read<String>('collection'),
    id: row.read<String>('id'),
    data: decodeData(row.read<String>('data')),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(row.read<int>('updated_at')),
    isDeleted: row.read<int>('deleted') != 0,
    isPending: row.read<int>('pending') != 0,
    hasSyncError: row.read<int>('failed') != 0,
    syncError: row.readNullable<String>('last_error'),
  );

  // ------------------------------------------------------------- writes

  /// Saves a document (or a tombstone when [deleted]) and queues it for sync.
  Future<void> write(
    String collection,
    String id,
    Map<String, dynamic> data, {
    bool deleted = false,
  }) => writeMany(collection, {id: data}, deleted: deleted);

  /// Writes all [documents] in one transaction. Statements are sent to the
  /// database isolate as one batch, so bulk inserts are fast.
  Future<void> writeMany(
    String collection,
    Map<String, Map<String, dynamic>> documents, {
    bool deleted = false,
  }) async {
    if (documents.isEmpty) return;
    final synced = isSynced(collection);
    // Encode first so invalid data fails without side effects.
    final encoded = {
      for (final e in documents.entries)
        e.key: deleted ? '{}' : encodeData(e.value),
    };

    await db.transaction(() async {
      final previous = await _timestamps(collection, encoded.keys.toList());
      final now = clock().millisecondsSinceEpoch;
      await db.batch((b) {
        for (final e in encoded.entries) {
          if (deleted && !synced) {
            b.customStatement(
              'DELETE FROM records WHERE collection = ? AND id = ?',
              [collection, e.key],
            );
            continue;
          }
          final ts = max(now, (previous[e.key] ?? 0) + 1);
          b.customStatement(upsertSql, [
            collection,
            e.key,
            e.value,
            ts,
            deleted ? 1 : 0,
            null,
          ]);
          if (synced) b.customStatement(enqueueSql, [collection, e.key, now]);
        }
      });
    });
    db.notifyUpdates({
      TableUpdate.onTable(db.records),
      if (synced) TableUpdate.onTable(db.outbox),
    });
    if (synced) onLocalChange?.call();
  }

  Future<Map<String, int>> _timestamps(
    String collection,
    List<String> ids,
  ) async {
    final out = <String, int>{};
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, min(i + 500, ids.length));
      final rows = await db
          .customSelect(
            'SELECT id, updated_at FROM records WHERE collection = ? '
            'AND id IN (${List.filled(chunk.length, '?').join(', ')})',
            variables: [
              Variable.withString(collection),
              ...chunk.map(Variable.withString),
            ],
          )
          .get();
      for (final r in rows) {
        out[r.read<String>('id')] = r.read<int>('updated_at');
      }
    }
    return out;
  }

  /// Monotonic per-document clock: never goes backwards even if the device
  /// time does, so the latest local edit always has the largest timestamp.
  Future<int> nextTimestamp(
    String collection,
    String id, {
    int atLeast = 0,
  }) async {
    final row = await db
        .customSelect(
          'SELECT updated_at FROM records WHERE collection = ? AND id = ?',
          variables: [Variable.withString(collection), Variable.withString(id)],
        )
        .getSingleOrNull();
    final now = clock().millisecondsSinceEpoch;
    final previous = row?.read<int>('updated_at') ?? 0;
    return max(max(now, previous + 1), atLeast);
  }

  /// [serverVersion] is set when the content comes from (or is known to be
  /// on) the server; null keeps the stored value (local writes).
  Future<void> upsertRecord(
    String collection,
    String id,
    String json,
    int updatedAt,
    bool deleted, {
    int? serverVersion,
  }) {
    return db.customUpdate(
      upsertSql,
      variables: [
        Variable.withString(collection),
        Variable.withString(id),
        Variable.withString(json),
        Variable.withInt(updatedAt),
        Variable.withBool(deleted),
        Variable(serverVersion),
      ],
      updates: {db.records},
      updateKind: UpdateKind.update,
    );
  }

  Future<void> enqueue(String collection, String id) {
    return db.customUpdate(
      enqueueSql,
      variables: [
        Variable.withString(collection),
        Variable.withString(id),
        Variable.withInt(clock().millisecondsSinceEpoch),
      ],
      updates: {db.outbox},
      updateKind: UpdateKind.update,
    );
  }

  // --------------------------------------------------------------- json

  static String encodeData(Map<String, dynamic> data) {
    try {
      return jsonEncode(data, toEncodable: _toEncodable);
    } on JsonUnsupportedObjectError catch (e) {
      throw ArgumentError(
        'Cannot store a ${e.unsupportedObject.runtimeType}: use JSON types '
        '(String, num, bool, null, List, Map), DateTime, or an object with toJson().',
      );
    }
  }

  static Map<String, dynamic> decodeData(String json) =>
      Map<String, dynamic>.from(jsonDecode(json) as Map);

  static Object? _toEncodable(Object? value) {
    if (value is DateTime) return value.toUtc().toIso8601String();
    if (value is Set) return value.toList();
    return (value as dynamic).toJson();
  }

  /// Converts a query value the same way documents are encoded.
  static Object? toQueryValue(Object? value) => switch (value) {
    DateTime d => d.toUtc().toIso8601String(),
    bool b => b ? 1 : 0,
    _ => value,
  };
}
