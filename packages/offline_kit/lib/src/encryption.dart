import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// How the local database is encrypted.
sealed class OfflineEncryption {
  const OfflineEncryption();

  /// Default. A random 256-bit key is generated on first launch and kept in
  /// the platform keystore (Android Keystore / iOS Keychain) through
  /// flutter_secure_storage. The key never leaves the device.
  const factory OfflineEncryption.secureStorage({String keyName}) =
      SecureStorageEncryption;

  /// Use a key you manage yourself (for example derived from a user PIN).
  const factory OfflineEncryption.key(String key) = FixedKeyEncryption;

  /// No encryption. Only for data that is not sensitive.
  const factory OfflineEncryption.none() = NoEncryption;
}

/// See [OfflineEncryption.secureStorage].
final class SecureStorageEncryption extends OfflineEncryption {
  /// Name of the entry in secure storage that holds the key.
  final String keyName;

  /// Stores the key in secure storage under [keyName].
  const SecureStorageEncryption({this.keyName = 'offline_kit.db_key'});
}

/// See [OfflineEncryption.key].
final class FixedKeyEncryption extends OfflineEncryption {
  /// The encryption key or passphrase.
  final String key;

  /// Encrypts with [key].
  const FixedKeyEncryption(this.key);
}

/// See [OfflineEncryption.none].
final class NoEncryption extends OfflineEncryption {
  /// Stores the database without encryption.
  const NoEncryption();
}

/// The database exists but its key is gone from secure storage (for example
/// the app data was restored from a backup to a new device). The data cannot
/// be decrypted any more.
class OfflineKitKeyLostException implements Exception {
  /// Path of the database file that can no longer be decrypted.
  final String path;

  /// Creates the exception for the database at [path].
  OfflineKitKeyLostException(this.path);

  @override
  String toString() =>
      'OfflineKitKeyLostException: the encryption key for "$path" is missing '
      'from secure storage, so the database cannot be opened. Pass '
      'recreateIfKeyLost: true to OfflineKit.open() to start with an empty '
      'database (unsynced local changes are lost).';
}

/// Resolves the key to use for [dbFile], or null for no encryption.
Future<String?> resolveKey(
  OfflineEncryption encryption,
  File dbFile, {
  required bool recreateIfKeyLost,
  FlutterSecureStorage storage = const FlutterSecureStorage(),
}) async {
  switch (encryption) {
    case NoEncryption():
      return null;
    case FixedKeyEncryption(:final key):
      if (key.isEmpty) throw ArgumentError('Encryption key must not be empty');
      return key;
    case SecureStorageEncryption(:final keyName):
      final existing = await storage.read(key: keyName);
      if (existing != null && existing.isNotEmpty) return existing;

      if (await dbFile.exists()) {
        if (!recreateIfKeyLost) throw OfflineKitKeyLostException(dbFile.path);
        await deleteDatabaseFiles(dbFile);
      }
      final key = generateKey();
      await storage.write(key: keyName, value: key);
      return key;
  }
}

/// 32 random bytes from a cryptographically secure source, hex encoded.
String generateKey() {
  final random = Random.secure();
  return List.generate(
    32,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// Deletes [dbFile] and its WAL, SHM and journal files.
Future<void> deleteDatabaseFiles(File dbFile) async {
  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    final f = File('${dbFile.path}$suffix');
    if (await f.exists()) await f.delete();
  }
}
