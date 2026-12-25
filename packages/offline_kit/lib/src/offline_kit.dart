import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'collection.dart';
import 'connection.dart';
import 'connectivity.dart';
import 'database.dart';
import 'encryption.dart';
import 'key_value_store.dart';
import 'store.dart';
import 'sync/conflict.dart';
import 'sync/sync_adapter.dart';
import 'sync/sync_engine.dart';

/// What the sync is doing right now.
enum SyncPhase {
  /// Nothing to do, or no adapter configured.
  idle,

  /// A sync is running.
  syncing,

  /// No network. Changes are kept and synced when it comes back.
  offline,

  /// The last sync failed; it is retried automatically with backoff.
  error,
}

@immutable
/// Current sync status, for showing in the UI. See [OfflineKit.syncStates].
class SyncState {
  /// What the sync is doing right now.
  final SyncPhase phase;

  /// When the last successful sync finished; null if none yet.
  final DateTime? lastSyncedAt;

  /// The error of the last failed sync, while [phase] is [SyncPhase.error].
  final Object? lastError;

  /// Creates a sync state.
  const SyncState({
    this.phase = SyncPhase.idle,
    this.lastSyncedAt,
    this.lastError,
  });

  /// A copy with the given fields replaced. [lastError] is cleared unless given.
  SyncState copyWith({
    SyncPhase? phase,
    DateTime? lastSyncedAt,
    Object? lastError,
  }) => SyncState(
    phase: phase ?? this.phase,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    lastError: lastError,
  );

  @override
  String toString() =>
      'SyncState($phase, lastSyncedAt: $lastSyncedAt, error: $lastError)';
}

/// Offline-first storage: an encrypted local database that syncs with any
/// backend when the network is available.
///
/// ```dart
/// final kit = await OfflineKit.open(
///   adapter: RestSyncAdapter(baseUri: Uri.parse('https://api.example.com')),
///   syncCollections: {'todos'},
/// );
/// final todos = kit.collection('todos');
/// await todos.add({'title': 'Buy milk', 'done': false});
/// todos.watchAll().listen(print);
/// ```
class OfflineKit {
  final OfflineDatabase _db;
  final Store _store;
  final SyncEngine? _engine;
  final ConnectivityMonitor _connectivity;
  final bool _autoSync;
  final Duration _writeDebounce;
  final Duration? _syncInterval;
  final Duration _maxBackoff;

  final _stateController = StreamController<SyncState>.broadcast();
  SyncState _state = const SyncState();
  final _collections = <String, OfflineCollection>{};

  /// Encrypted key-value storage for settings and small caches.
  late final KeyValueStore kv = KeyValueStore(_db);

  StreamSubscription<bool>? _connectivitySub;
  Timer? _debounceTimer;
  Timer? _intervalTimer;
  Timer? _retryTimer;
  int _failures = 0;
  bool _online = true;
  bool _closed = false;

  OfflineKit._create(
    this._db,
    this._store,
    this._engine, {
    required ConnectivityMonitor connectivity,
    required bool autoSync,
    required Duration writeDebounce,
    required Duration? syncInterval,
    required Duration maxBackoff,
  }) : _connectivity = connectivity,
       _autoSync = autoSync,
       _writeDebounce = writeDebounce,
       _syncInterval = syncInterval,
       _maxBackoff = maxBackoff;

  /// Opens (or creates) the database.
  ///
  /// * [adapter] — the backend to sync with; null keeps everything local.
  /// * [syncCollections] — collections that are synced. Other collections
  ///   are local only.
  /// * [conflictResolver] — what happens when a document changed both
  ///   locally and on the server. Default: [ConflictStrategy.lastWriteWins].
  ///   Override per collection with [conflictResolvers].
  /// * [encryption] — default stores a random key in the platform keystore.
  /// * [autoSync] — sync after writes, when the network comes back and every
  ///   [syncInterval]. With false, call [sync] yourself.
  static Future<OfflineKit> open({
    String name = 'offline_kit',
    SyncAdapter? adapter,
    Set<String> syncCollections = const {},
    ConflictResolver conflictResolver = ConflictStrategy.lastWriteWins,
    Map<String, ConflictResolver> conflictResolvers = const {},
    OfflineEncryption encryption = const OfflineEncryption.secureStorage(),
    bool autoSync = true,
    Duration writeDebounce = const Duration(seconds: 2),
    Duration? syncInterval = const Duration(minutes: 5),
    Duration maxBackoff = const Duration(minutes: 5),
    ConnectivityMonitor? connectivity,
    Directory? directory,
    bool recreateIfKeyLost = false,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_\-]+$').hasMatch(name)) {
      throw ArgumentError.value(
        name,
        'name',
        'Use letters, digits, _ and - only',
      );
    }
    final dir = directory ?? await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, '$name.sqlite'));
    final key = await resolveKey(
      encryption,
      file,
      recreateIfKeyLost: recreateIfKeyLost,
    );

    final db = OfflineDatabase(openFileExecutor(file, key: key));
    try {
      // Opens the connection now so a wrong key or missing encryption
      // support fails here, not on the first query.
      await db.customSelect('SELECT 1').get();
    } catch (e) {
      await db.close();
      rethrow;
    }
    return _build(
      db,
      adapter: adapter,
      syncCollections: syncCollections,
      conflictResolver: conflictResolver,
      conflictResolvers: conflictResolvers,
      autoSync: autoSync,
      writeDebounce: writeDebounce,
      syncInterval: syncInterval,
      maxBackoff: maxBackoff,
      connectivity: connectivity ?? ConnectivityPlusMonitor(),
      clock: DateTime.now,
    );
  }

  /// An in-memory database, gone when closed. For tests and previews.
  static Future<OfflineKit> inMemory({
    SyncAdapter? adapter,
    Set<String> syncCollections = const {},
    ConflictResolver conflictResolver = ConflictStrategy.lastWriteWins,
    Map<String, ConflictResolver> conflictResolvers = const {},
    bool autoSync = false,
    Duration writeDebounce = const Duration(milliseconds: 50),
    Duration? syncInterval,
    ConnectivityMonitor connectivity = const AlwaysOnlineMonitor(),
    @visibleForTesting DateTime Function()? clock,
  }) async {
    return _build(
      OfflineDatabase(openMemoryExecutor()),
      adapter: adapter,
      syncCollections: syncCollections,
      conflictResolver: conflictResolver,
      conflictResolvers: conflictResolvers,
      autoSync: autoSync,
      writeDebounce: writeDebounce,
      syncInterval: syncInterval,
      maxBackoff: const Duration(seconds: 30),
      connectivity: connectivity,
      clock: clock ?? DateTime.now,
    );
  }

  static Future<OfflineKit> _build(
    OfflineDatabase db, {
    required SyncAdapter? adapter,
    required Set<String> syncCollections,
    required ConflictResolver conflictResolver,
    required Map<String, ConflictResolver> conflictResolvers,
    required bool autoSync,
    required Duration writeDebounce,
    required Duration? syncInterval,
    required Duration maxBackoff,
    required ConnectivityMonitor connectivity,
    required DateTime Function() clock,
  }) async {
    if (adapter == null && syncCollections.isNotEmpty) {
      throw ArgumentError('syncCollections needs an adapter');
    }
    final store = Store(db, clock: clock, isSynced: syncCollections.contains);
    final engine = adapter == null
        ? null
        : SyncEngine(
            store: store,
            adapter: adapter,
            collections: syncCollections.toList(),
            defaultResolver: conflictResolver,
            resolvers: conflictResolvers,
          );
    final kit = OfflineKit._create(
      db,
      store,
      engine,
      connectivity: connectivity,
      autoSync: autoSync,
      writeDebounce: writeDebounce,
      syncInterval: syncInterval,
      maxBackoff: maxBackoff,
    );
    await kit._start();
    return kit;
  }

  Future<void> _start() async {
    if (_engine == null) return;
    await _enqueueNeverSynced();
    _online = await _connectivity.isOnline();
    if (!_online) _setState(_state.copyWith(phase: SyncPhase.offline));
    if (!_autoSync) return;

    _store.onLocalChange = _scheduleDebounced;
    _connectivitySub = _connectivity.onlineChanges.listen((online) {
      final cameOnline = online && !_online;
      _online = online;
      if (cameOnline) {
        _failures = 0;
        _triggerSync();
      } else if (!online) {
        _setState(_state.copyWith(phase: SyncPhase.offline));
      }
    });
    if (_syncInterval != null) {
      _intervalTimer = Timer.periodic(_syncInterval, (_) => _triggerSync());
    }
    if (_online) _triggerSync();
  }

  /// Documents written while their collection was local-only (or before
  /// any sync) have never reached the server and are not in the outbox.
  /// Queue them so turning on sync for a collection uploads existing data.
  Future<void> _enqueueNeverSynced() async {
    final collections = _engine!.collections;
    if (collections.isEmpty) return;
    await _db.customUpdate(
      'INSERT INTO outbox (collection, id, version, queued_at) '
      'SELECT r.collection, r.id, 1, ? FROM records r '
      'WHERE r.collection IN (${List.filled(collections.length, '?').join(', ')}) '
      'AND r.base_updated_at IS NULL AND r.deleted = 0 '
      'AND NOT EXISTS (SELECT 1 FROM outbox o WHERE o.collection = r.collection AND o.id = r.id)',
      variables: [
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        ...collections.map(Variable.withString),
      ],
      updates: {_db.outbox},
      updateKind: UpdateKind.insert,
    );
  }

  // ----------------------------------------------------------------- data

  /// A collection of documents. Cheap to call repeatedly.
  OfflineCollection collection(String name) =>
      _collections.putIfAbsent(name, () => OfflineCollection(name, _store));

  /// Number of local changes waiting to be pushed.
  Stream<int> watchPendingCount() => _db
      .customSelect('SELECT count(*) AS c FROM outbox', readsFrom: {_db.outbox})
      .map((r) => r.read<int>('c'))
      .watchSingle();

  /// Number of local changes waiting to be pushed.
  Future<int> pendingCount() => watchPendingCount().first;

  /// Deletes all local data (documents, outbox, cursors, key-values).
  /// Nothing is deleted on the server. Useful on logout.
  Future<void> clearAll() => _db.transaction(() async {
    for (final t in ['records', 'outbox', 'sync_cursors', 'key_values']) {
      await _db.customUpdate(
        'DELETE FROM $t',
        updates: {_db.records, _db.outbox, _db.syncCursors, _db.keyValues},
        updateKind: UpdateKind.delete,
      );
    }
  });

  // ----------------------------------------------------------------- sync

  /// Emits the sync state whenever it changes.
  Stream<SyncState> get syncStates => _stateController.stream;

  /// The current sync state.
  SyncState get syncState => _state;

  /// Syncs now. Safe to call any time; concurrent calls share one run.
  Future<SyncReport> sync() async {
    final engine = _engine;
    if (engine == null || _closed) return const SyncReport();
    _retryTimer?.cancel();
    _setState(_state.copyWith(phase: SyncPhase.syncing));

    final report = await engine.sync();
    if (_closed) return report;

    if (report.isSuccess) {
      _failures = 0;
      _setState(SyncState(phase: SyncPhase.idle, lastSyncedAt: DateTime.now()));
    } else {
      _failures++;
      _setState(
        _state.copyWith(
          phase: _online ? SyncPhase.error : SyncPhase.offline,
          lastError: report.error,
        ),
      );
      if (_autoSync && _online) _scheduleRetry();
    }
    return report;
  }

  void _triggerSync() {
    if (_closed || !_online) return;
    unawaited(sync());
  }

  void _scheduleDebounced() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_writeDebounce, _triggerSync);
  }

  /// Exponential backoff with jitter: 2s, 4s, 8s ... up to [_maxBackoff].
  void _scheduleRetry() {
    final base = 1000 * pow(2, min(_failures, 16)).toInt();
    final jitter = Random().nextInt(1000);
    final delay = Duration(
      milliseconds: min(base + jitter, _maxBackoff.inMilliseconds),
    );
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, _triggerSync);
  }

  void _setState(SyncState s) {
    _state = s;
    if (!_stateController.isClosed) _stateController.add(s);
  }

  /// Stops automatic sync and closes the database. The kit cannot be used afterwards.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _debounceTimer?.cancel();
    _intervalTimer?.cancel();
    _retryTimer?.cancel();
    await _connectivitySub?.cancel();
    await _stateController.close();
    await _db.close();
  }
}
