# offline_kit example

A todo app that syncs with a local demo server.

```bash
dart run server/sync_server.dart     # demo REST server on localhost:8080
adb reverse tcp:8080 tcp:8080        # Android device -> this computer
flutter run
```

Open http://localhost:8080 in a browser. The page acts as a second device: add, toggle or delete todos there and they appear on the phone on its next sync, and the other way round.

What to try:

- **Sync status.** Watch the bar at the top: synced, syncing, offline or retrying, with the pending count.
- **Offline edits.** Stop the server, edit todos on the phone (they show an orange cloud), then start the server again. The queued changes are pushed automatically.
- **Conflicts.** Edit the same todo on both sides while the server is stopped. The newer edit wins on both sides (last-write-wins).
- **Encryption check.** Tap the 🔒 button: it reads the raw database file and confirms that no todo title is readable.
