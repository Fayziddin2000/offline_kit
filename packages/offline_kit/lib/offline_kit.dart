/// Offline-first storage for Flutter: encrypted local database, sync with
/// any backend, conflict resolution, connectivity-aware and background sync.
library;

export 'src/adapters/rest_adapter.dart' show RestSyncAdapter, SyncHttpException;
export 'src/background.dart' show OfflineKitBackground;
export 'src/collection.dart' show OfflineCollection;
export 'src/connection.dart' show EncryptionUnavailableException;
export 'src/connectivity.dart'
    show ConnectivityMonitor, ConnectivityPlusMonitor, AlwaysOnlineMonitor;
export 'src/document.dart' show OfflineDocument;
export 'src/encryption.dart'
    show
        OfflineEncryption,
        SecureStorageEncryption,
        FixedKeyEncryption,
        NoEncryption,
        OfflineKitKeyLostException;
export 'src/key_value_store.dart' show KeyValueStore;
export 'src/offline_kit.dart' show OfflineKit, SyncState, SyncPhase;
export 'src/query.dart' show OfflineQuery;
export 'src/sync/conflict.dart';
export 'src/sync/sync_adapter.dart';
export 'src/sync/sync_engine.dart' show SyncReport;
