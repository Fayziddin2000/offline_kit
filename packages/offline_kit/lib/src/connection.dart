import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

/// Thrown when encryption was requested but the bundled SQLite has no
/// encryption support. offline_kit refuses to write plaintext in that case.
class EncryptionUnavailableException implements Exception {
  @override
  String toString() => '''
EncryptionUnavailableException: the SQLite library in this app cannot encrypt.
Add this to your app's pubspec.yaml, then run `flutter clean`:

hooks:
  user_defines:
    sqlite3:
      source: sqlite3mc

Or open OfflineKit with encryption: OfflineEncryption.none() if the data is not sensitive.''';
}

/// Opens [file] on a background isolate so queries never block the UI.
QueryExecutor openFileExecutor(File file, {String? key}) {
  return NativeDatabase.createInBackground(
    file,
    setup: (db) => configureConnection(db, key: key),
  );
}

/// Opens a temporary in-memory database (used by [OfflineKit.inMemory]).
QueryExecutor openMemoryExecutor({String? key}) {
  return NativeDatabase.memory(
    setup: (db) => configureConnection(db, key: key),
  );
}

/// Applies the encryption [key] and connection pragmas to a new connection.
void configureConnection(sql.Database db, {String? key}) {
  if (key != null) {
    if (!_supportsEncryption(db)) throw EncryptionUnavailableException();
    // PRAGMA cannot take bound parameters; quote the key safely.
    db.execute("PRAGMA key = '${key.replaceAll("'", "''")}'");
    // Fails with "file is not a database" right here if the key is wrong.
    db.select('SELECT count(*) FROM sqlite_master');
  }
  db.execute('PRAGMA journal_mode = WAL');
  db.execute('PRAGMA synchronous = NORMAL');
  db.execute('PRAGMA busy_timeout = 5000');
  db.execute('PRAGMA foreign_keys = ON');
}

bool _supportsEncryption(sql.Database db) {
  bool hasRows(String query) {
    try {
      return db.select(query).isNotEmpty;
    } on sql.SqliteException {
      return false;
    }
  }

  // SQLite3MultipleCiphers or SQLCipher.
  return hasRows('PRAGMA cipher') || hasRows('PRAGMA cipher_version');
}
