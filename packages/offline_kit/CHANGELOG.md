## 0.1.0

Initial release.

- Encrypted local database (SQLite3MultipleCiphers via `package:sqlite3`, key in the platform keystore).
- Collections of JSON documents with filters, nested fields, sorting, paging and reactive `watch()`.
- Encrypted key-value store.
- Outbox sync with any backend through `SyncAdapter`; built-in `RestSyncAdapter`.
- Conflict resolution: last-write-wins (default), server-wins, client-wins, field merge or custom, per collection.
- Automatic sync after writes, on reconnect and periodically, with exponential backoff; background sync through workmanager.
- Documents written before sync was enabled for their collection are uploaded automatically.
