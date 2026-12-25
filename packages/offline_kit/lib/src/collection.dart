import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'document.dart';
import 'query.dart';
import 'store.dart';

const _uuid = Uuid();

/// A named set of JSON documents, like a table or a Firestore collection.
///
/// Get one with `kit.collection('todos')`. Collections listed in
/// `syncCollections` are synced with the backend; others stay on the device.
class OfflineCollection {
  /// Name of the collection, unique within the database.
  final String name;
  final Store _store;

  /// Use [OfflineKit.collection] instead of creating collections directly.
  OfflineCollection(this.name, this._store) {
    if (name.isEmpty) throw ArgumentError('Collection name must not be empty');
  }

  /// Whether this collection is in the kit's `syncCollections`.
  bool get isSynced => _store.isSynced(name);

  /// Creates a document with a new random id.
  Future<OfflineDocument> add(Map<String, dynamic> data) =>
      put(_uuid.v4(), data);

  /// Creates or fully replaces the document [id].
  Future<OfflineDocument> put(String id, Map<String, dynamic> data) async {
    _checkId(id);
    await _store.write(name, id, data);
    return (await get(id))!;
  }

  /// Changes only the given fields. Returns null if the document is missing.
  Future<OfflineDocument?> update(
    String id,
    Map<String, dynamic> fields,
  ) async {
    final current = await get(id);
    if (current == null) return null;
    return put(id, {...current.data, ...fields});
  }

  /// Writes several documents in one transaction.
  Future<void> putAll(Map<String, Map<String, dynamic>> documents) async {
    documents.keys.forEach(_checkId);
    await _store.writeMany(name, documents);
  }

  /// Deletes the document. For synced collections the deletion is synced too.
  Future<void> delete(String id) =>
      _store.write(name, id, const {}, deleted: true);

  /// The document [id], or null if it does not exist or was deleted.
  Future<OfflineDocument?> get(String id) => _one(id).getSingleOrNull();

  /// Emits the document now and after each change (null when missing).
  Stream<OfflineDocument?> watch(String id) => _one(id).watchSingleOrNull();

  /// All documents of the collection, in insertion order.
  Future<List<OfflineDocument>> getAll() => query().get();

  /// All documents, emitted now and after every change.
  Stream<List<OfflineDocument>> watchAll() => query().watch();

  /// Number of documents in the collection.
  Future<int> count() => query().count();

  /// Starts a query to filter, sort and page the documents.
  OfflineQuery query() => OfflineQuery(_store, name);

  /// Removes every document of this collection from the device only.
  /// Nothing is deleted on the server.
  Future<void> clearLocal() => _store.db.transaction(() async {
    for (final table in ['records', 'outbox', 'sync_cursors']) {
      await _store.db.customUpdate(
        'DELETE FROM $table WHERE collection = ?',
        variables: [Variable.withString(name)],
        updates: {_store.db.records, _store.db.outbox, _store.db.syncCursors},
        updateKind: UpdateKind.delete,
      );
    }
  });

  Selectable<OfflineDocument> _one(String id) => _store.db
      .customSelect(
        '${Store.selectDocs} WHERE r.collection = ? AND r.id = ? AND r.deleted = 0',
        variables: [Variable.withString(name), Variable.withString(id)],
        readsFrom: _store.docTables,
      )
      .map(_store.mapDoc);

  static void _checkId(String id) {
    if (id.isEmpty) throw ArgumentError('Document id must not be empty');
  }
}
