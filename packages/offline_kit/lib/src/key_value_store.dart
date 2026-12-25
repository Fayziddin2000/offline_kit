import 'dart:convert';

import 'package:drift/drift.dart';

import 'database.dart';

/// Simple encrypted key-value storage for settings and small caches.
/// Values must be JSON-encodable. Never synced.
///
/// ```dart
/// await kit.kv.set('theme', 'dark');
/// final theme = await kit.kv.get<String>('theme');
/// ```
class KeyValueStore {
  final OfflineDatabase _db;

  /// Use [OfflineKit.kv] instead of creating a store directly.
  KeyValueStore(this._db);

  /// Saves [value] under [key], replacing any previous value.
  /// [value] must be JSON-encodable.
  Future<void> set(String key, Object? value) => _db.customUpdate(
    'INSERT INTO key_values (key, value) VALUES (?, ?) '
    'ON CONFLICT (key) DO UPDATE SET value = excluded.value',
    variables: [
      Variable.withString(key),
      Variable.withString(jsonEncode(value)),
    ],
    updates: {_db.keyValues},
    updateKind: UpdateKind.update,
  );

  /// The value stored under [key], or null if there is none.
  Future<T?> get<T>(String key) async =>
      _decode<T>(await _select(key).getSingleOrNull());

  /// The value under [key], emitted now and after every change.
  Stream<T?> watch<T>(String key) =>
      _select(key).watchSingleOrNull().map(_decode<T>);

  /// Removes [key] and its value.
  Future<void> remove(String key) => _db.customUpdate(
    'DELETE FROM key_values WHERE key = ?',
    variables: [Variable.withString(key)],
    updates: {_db.keyValues},
    updateKind: UpdateKind.delete,
  );

  /// All stored keys, sorted.
  Future<List<String>> keys() async =>
      (await _db.customSelect('SELECT key FROM key_values ORDER BY key').get())
          .map((r) => r.read<String>('key'))
          .toList();

  /// Removes all keys and values.
  Future<void> clear() => _db.customUpdate(
    'DELETE FROM key_values',
    updates: {_db.keyValues},
    updateKind: UpdateKind.delete,
  );

  Selectable<String> _select(String key) => _db
      .customSelect(
        'SELECT value FROM key_values WHERE key = ?',
        variables: [Variable.withString(key)],
        readsFrom: {_db.keyValues},
      )
      .map((r) => r.read<String>('value'));

  T? _decode<T>(String? raw) => raw == null ? null : jsonDecode(raw) as T;
}
