# offline_kit

Offline-first storage for Flutter: an encrypted local database, reactive queries, and sync with any backend through an outbox with conflict resolution.

| Package | pub.dev | Description |
|---|---|---|
| [offline_kit](packages/offline_kit) | [![pub](https://img.shields.io/pub/v/offline_kit.svg)](https://pub.dev/packages/offline_kit) | Core: encrypted SQLite, collections, queries, key-value, sync engine, REST adapter, background sync |
| [offline_kit_supabase](packages/offline_kit_supabase) | [![pub](https://img.shields.io/pub/v/offline_kit_supabase.svg)](https://pub.dev/packages/offline_kit_supabase) | Supabase / Postgres adapter |
| [offline_kit_firestore](packages/offline_kit_firestore) | [![pub](https://img.shields.io/pub/v/offline_kit_firestore.svg)](https://pub.dev/packages/offline_kit_firestore) | Cloud Firestore adapter |

Documentation: see the [offline_kit README](packages/offline_kit/README.md).

## Development

This repository is a [pub workspace](https://dart.dev/tools/pub/workspaces).

```bash
flutter pub get                       # once, at the root
cd packages/offline_kit
dart run build_runner build           # after changing lib/src/database.dart
flutter test
```

Run the demo:

```bash
cd packages/offline_kit/example
dart run server/sync_server.dart      # demo server on localhost:8080
adb reverse tcp:8080 tcp:8080         # Android device -> this computer
flutter run
```
