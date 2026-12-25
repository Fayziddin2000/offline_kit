# offline_kit_firestore emulator tests

Integration tests that run `FirestoreSyncAdapter` on a real Android device
against the local Firestore emulator. No Firebase project or account is
needed (the `demo-offline-kit` project only exists in the emulator).

They cover two-device sync, updates and deletes, last-write-wins in both
orders, `serverWins`, offline edits, writes refused by security rules
(`test.rules`), Firestore-only values (Timestamp, GeoPoint, references)
and paging through 1200 documents.

## Run

```bash
# 1. Start the emulator (needs Java 11+ and firebase-tools)
cd integration/firestore_emulator_test
firebase emulators:start --only firestore --project demo-offline-kit

# 2. In another terminal: let the phone reach the emulator, then run the tests
adb reverse tcp:8085 tcp:8085
flutter test integration_test/firestore_adapter_test.dart -d <device-id>
```

Don't touch the phone screen while the tests run.
