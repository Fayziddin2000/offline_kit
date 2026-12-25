# offline_kit

Offline-first storage for Flutter in one package:

- **Encrypted local database.** SQLite through Drift, encrypted with SQLite3MultipleCiphers. The key is random and kept in the Android Keystore or iOS Keychain.
- **Collections of JSON documents** with queries, sorting, paging and reactive `watch()` streams.
- **Key-value store** for settings and small caches (replaces Hive / shared_preferences).
- **Sync with any backend** through adapters:
  - REST (built in)
  - Supabase / Postgres (`offline_kit_supabase`)
  - Cloud Firestore (`offline_kit_firestore`)
  - your own (implement two methods)
- **Outbox.** Every local change is queued and pushed when the network is back. Several edits of one document collapse into one push.
- **Conflict resolution.** Last-write-wins by default. You can switch to server-wins, client-wins, field merge or your own resolver, globally or per collection.
- **Automatic sync**:
  - after writes (debounced)
  - when connectivity returns
  - periodically
  - in the background through workmanager
  - failures retry with exponential backoff

| Package | Use it for |
|---|---|
| [offline_kit](https://pub.dev/packages/offline_kit) | Core, REST adapter, background sync |
| [offline_kit_supabase](https://pub.dev/packages/offline_kit_supabase) | Sync with Supabase / Postgres |
| [offline_kit_firestore](https://pub.dev/packages/offline_kit_firestore) | Sync with Cloud Firestore |

## Platform support

| Android | iOS | macOS | Windows | Linux | Web |
|:-:|:-:|:-:|:-:|:-:|:-:|
| ✅ tested | ⚠️ untested | ⚠️ untested | ⚠️ untested | ⚠️ untested | ❌ |

All dependencies support iOS and desktop, but only Android has been tested on a device so far. Background sync (workmanager) works on Android and iOS only. Web is not supported yet.

## Install

```bash
flutter pub add offline_kit
# plus an adapter if you sync with Supabase or Firestore:
flutter pub add offline_kit_supabase   # or offline_kit_firestore
```

Then add this to your app's `pubspec.yaml`. It is required for encryption, which is the default. Run `flutter clean` after adding it:

```yaml
hooks:
  user_defines:
    sqlite3:
      source: sqlite3mc
```

If the `hooks` block is missing, `OfflineKit.open()` throws `EncryptionUnavailableException` and refuses to write unencrypted data. Use `encryption: OfflineEncryption.none()` only for data that is not sensitive.

## Quick start

```dart
final kit = await OfflineKit.open(
  adapter: RestSyncAdapter(
    baseUri: Uri.parse('https://api.example.com'),
    headers: () async => {'Authorization': 'Bearer ${await auth.token()}'},
  ),
  syncCollections: {'todos'},          // other collections stay on the device
);

final todos = kit.collection('todos');
final doc = await todos.add({'title': 'Buy milk', 'done': false, 'createdAt': DateTime.now()});
await todos.update(doc.id, {'done': true});
await todos.delete(doc.id);

// Reactive UI
StreamBuilder(
  stream: todos.query().where('done', isEqualTo: false).orderBy('createdAt', descending: true).watch(),
  builder: (context, snapshot) => ...,
);
```

### Queries

```dart
todos.query()
    .where('done', isEqualTo: false)
    .where('author.name', isEqualTo: 'Ali')        // nested fields
    .where('priority', isGreaterThanOrEqualTo: 2)
    .where('tag', whereIn: ['work', 'home'])
    .where('title', contains: 'milk')               // case-insensitive
    .orderBy('createdAt', descending: true)
    .limit(20).offset(40)
    .get();       // or .watch(), .count(), .watchCount(), .first()
```

Each document exposes `isPending` (not synced yet) and `hasSyncError` / `syncError` (the server rejected it), so the UI can show sync badges.

### Key-value

```dart
await kit.kv.set('theme', 'dark');
final theme = await kit.kv.get<String>('theme');
kit.kv.watch<String>('theme').listen(...);
```

## Sync

### Status for the UI

```dart
kit.syncStates.listen((s) => print(s.phase));  // idle, syncing, offline, error
kit.watchPendingCount().listen((n) => print('$n changes waiting'));
await kit.sync();                              // manual "pull to refresh"
```

### Conflicts

```dart
OfflineKit.open(
  conflictResolver: ConflictStrategy.lastWriteWins,      // default
  conflictResolvers: {
    'settings': ConflictStrategy.serverWins,
    'drafts': ConflictStrategy.clientWins,
    'profiles': ConflictStrategy.mergeFields,
    'orders': (conflict) {                               // your own rule
      final local = conflict.local.data, remote = conflict.remote.data;
      return ConflictResolution.merge({...remote, 'qty': local['qty']});
    },
  },
  ...
);
```

A conflict is reported only when the server has a version newer than the one the local edit was based on. The echo of the device's own push is never a conflict.

### REST protocol

```
GET  /sync/pull?collection=todos&cursor=<opaque>&limit=500
  → {"records": [{"id", "data", "updatedAt", "deleted"}], "cursor": "...", "hasMore": false}

POST /sync/push  {"changes": [{"collection", "id", "data", "updatedAt", "deleted"}]}
  → {"rejected": [{"collection", "id", "reason"}]}     // optional
```

The server should:

- Store a change only if `updatedAt >=` the stored value.
- Give every write a monotonic sequence number and use it as the cursor.

`RestSyncAdapter` refuses plain `http://` except for localhost, unless you pass `allowInsecure: true`.

### Supabase

1. Run [`sql/setup.sql`](https://github.com/Fayziddin2000/offline_kit/blob/main/packages/offline_kit_supabase/sql/setup.sql) from offline_kit_supabase in the SQL editor. It creates the table, row level security (each user sees only their rows), a sequence for cursors and a last-write-wins push function.
2. Open the kit after sign-in:

```dart
OfflineKit.open(adapter: SupabaseSyncAdapter(Supabase.instance.client), syncCollections: {'todos'});
```

### Firestore

```dart
OfflineKit.open(
  adapter: FirestoreSyncAdapter(
    FirebaseFirestore.instance,
    collectionRef: (db, name) => db.collection('users').doc(uid).collection(name),
  ),
  syncCollections: {'todos'},
);
```

See [`firestore.rules.example`](https://github.com/Fayziddin2000/offline_kit/blob/main/packages/offline_kit_firestore/firestore.rules.example) for matching security rules. Pushes use transactions so the newest version wins even when devices push out of order.

### Your own backend

```dart
class MyAdapter implements SyncAdapter {
  @override
  Future<PullResult> pull(PullRequest r) async => ...;   // records changed after r.cursor

  @override
  Future<PushResult> push(List<SyncChange> changes) async => ...; // throw = retry later
}
```

### Background sync

```dart
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, _) => OfflineKitBackground.handleTask(task,
      open: () => OfflineKit.open(adapter: ..., syncCollections: {'todos'}, autoSync: false)));
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await OfflineKitBackground.initialize(callbackDispatcher);
  await OfflineKitBackground.schedulePeriodicSync();   // every 15 min, network required
  runApp(const MyApp());
}
```

iOS needs the extra Xcode setup described in the workmanager README.

## Security

- The database file is fully encrypted, including the SQLite header. Tests check that values cannot be found in the raw file and that a wrong key cannot open it.
- The default key is 256 random bits from `Random.secure()`, stored with flutter_secure_storage. If the key is lost (for example the app data was restored to a new phone), `open()` throws `OfflineKitKeyLostException`. Pass `recreateIfKeyLost: true` to start empty instead.
- All values are bound as SQL parameters. Field names in queries are validated. Keys with quotes are escaped.
- Synced data travels over HTTPS. Authorization stays with your backend (headers callback, Supabase RLS, Firestore rules).
- `kit.clearAll()` wipes local data, for example on logout.

## Performance

These numbers come from the tests on an Apple Silicon Mac, encrypted file database:

- 10,000 document writes with `putAll`: about 110 ms.
- Filtered and sorted queries over 10,000 documents: about 13 ms.

Queries run on a background isolate, so the UI never blocks. Pulls are applied in pages of 500, each page as one transaction.

## Example

[`example/`](https://github.com/Fayziddin2000/offline_kit/tree/main/packages/offline_kit/example) contains:

- a todo app with a sync status bar and an encryption self-check;
- a demo REST server (`example/server/sync_server.dart`) whose browser page acts as a second device.

## Contributing

Issues and pull requests are welcome at the [repository](https://github.com/Fayziddin2000/offline_kit).

## License

MIT
