# offline_kit_firestore

[Cloud Firestore](https://firebase.google.com/docs/firestore) sync adapter for [offline_kit](https://pub.dev/packages/offline_kit).

- Pushes run in transactions with last-write-wins, so an older change never overwrites a newer one.
- Pulls use server timestamps with an overlap window, so concurrent writes are not skipped.
- Firestore-only types written by other clients (`Timestamp`, `GeoPoint`, references, blobs) are converted to JSON values.
- Changes refused by security rules are reported per document; the rest of the batch is still stored.

## Setup

1. Add the packages:

   ```bash
   flutter pub add offline_kit offline_kit_firestore cloud_firestore firebase_auth
   ```

   and the encryption block from the [offline_kit README](https://pub.dev/packages/offline_kit#install) to your `pubspec.yaml`.

2. Keep each user's data under their own path and open the kit after sign-in:

   ```dart
   import 'package:cloud_firestore/cloud_firestore.dart';
   import 'package:firebase_auth/firebase_auth.dart';
   import 'package:offline_kit/offline_kit.dart';
   import 'package:offline_kit_firestore/offline_kit_firestore.dart';

   final uid = FirebaseAuth.instance.currentUser!.uid;
   final kit = await OfflineKit.open(
     adapter: FirestoreSyncAdapter(
       FirebaseFirestore.instance,
       collectionRef: (db, name) => db.collection('users').doc(uid).collection(name),
     ),
     syncCollections: {'todos'},
   );
   ```

3. Deploy security rules like [`firestore.rules.example`](https://github.com/Fayziddin2000/offline_kit/blob/main/packages/offline_kit_firestore/firestore.rules.example).

offline_kit already stores data offline, so Firestore's own cache is not needed:

```dart
FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: false);
```

## Document format

| Field | Type | Meaning |
|---|---|---|
| `data` | map | The document's fields |
| `updatedAt` | int | Client clock of the change (last-write-wins) |
| `deleted` | bool | Tombstone for deleted documents |
| `serverUpdatedAt` | timestamp | Set by the server; used as the pull cursor |

## License

MIT
