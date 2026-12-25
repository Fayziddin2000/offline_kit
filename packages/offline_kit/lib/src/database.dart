// Internal: not exported from package:offline_kit.
// ignore_for_file: public_member_api_docs

import 'package:drift/drift.dart';

part 'database.g.dart';

/// Every document of every collection, stored as JSON.
@DataClassName('RecordRow')
class Records extends Table {
  TextColumn get collection => text()();
  TextColumn get id => text()();

  /// The document's fields as a JSON object.
  TextColumn get data => text()();

  /// Logical clock (milliseconds since epoch) of the last change; used for
  /// last-write-wins conflict resolution.
  IntColumn get updatedAt => integer()();

  /// Tombstone: the document was deleted, but the deletion still has to be
  /// synced (or was received from the server).
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();

  /// [updatedAt] of the newest server version this device has seen. A pulled
  /// record only conflicts with a local change if it is newer than this, so
  /// the echo of our own push is never treated as a conflict.
  IntColumn get baseUpdatedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {collection, id};
}

/// Local changes that still have to be pushed to the server.
///
/// Only the key is stored: the record's current state is read at push time,
/// so several edits of one document collapse into a single push.
@DataClassName('OutboxRow')
class Outbox extends Table {
  TextColumn get collection => text()();
  TextColumn get id => text()();

  /// Incremented on every local write. A push only clears the entry when the
  /// version is unchanged, so edits made while a push is in flight are kept.
  IntColumn get version => integer().withDefault(const Constant(1))();
  IntColumn get queuedAt => integer()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();

  /// The server permanently rejected this change; it is not retried until the
  /// document is written again.
  BoolColumn get failed => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {collection, id};
}

/// Pull position per collection (opaque to offline_kit, owned by the adapter).
@DataClassName('CursorRow')
class SyncCursors extends Table {
  TextColumn get collection => text()();
  TextColumn get cursor => text().nullable()();
  IntColumn get lastSyncedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {collection};
}

/// Simple key-value storage (settings, small caches). Values are JSON.
@DataClassName('KeyValueRow')
class KeyValues extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(tables: [Records, Outbox, SyncCursors, KeyValues])
class OfflineDatabase extends _$OfflineDatabase {
  OfflineDatabase(super.executor);

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement(
        'CREATE INDEX IF NOT EXISTS records_updated '
        'ON records (collection, updated_at)',
      );
    },
  );
}
