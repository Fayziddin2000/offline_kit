/// Cloud Firestore sync adapter for offline_kit.
library;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:offline_kit/offline_kit.dart';

/// Syncs offline_kit with Cloud Firestore.
///
/// Each offline_kit document is a Firestore document with the fields
/// `data` (map), `updatedAt` (int), `deleted` (bool) and `serverUpdatedAt`
/// (server timestamp, used as the pull cursor).
///
/// ```dart
/// final uid = FirebaseAuth.instance.currentUser!.uid;
/// final kit = await OfflineKit.open(
///   adapter: FirestoreSyncAdapter(
///     FirebaseFirestore.instance,
///     // Keep every user's data under their own path:
///     collectionRef: (db, name) => db.collection('users').doc(uid).collection(name),
///   ),
///   syncCollections: {'todos'},
/// );
/// ```
///
/// offline_kit already keeps data offline, so you can turn off Firestore's
/// own cache: `FirebaseFirestore.instance.settings =
/// const Settings(persistenceEnabled: false);`
class FirestoreSyncAdapter implements SyncAdapter {
  /// The Firestore instance.
  final FirebaseFirestore firestore;

  /// Where each offline_kit collection is stored. Defaults to a top-level
  /// Firestore collection with the same name.
  final CollectionReference<Map<String, dynamic>> Function(
    FirebaseFirestore firestore,
    String collection,
  )
  collectionRef;

  /// Each new sync re-reads changes from this long before the last position,
  /// because server timestamps of concurrent writes can arrive out of order.
  final Duration overlap;

  /// How many changes one Firestore transaction writes. Smaller batches
  /// finish faster on slow networks; each batch must complete within
  /// [transactionTimeout].
  final int pushBatchSize;

  /// How long one push transaction may take before it fails.
  final Duration transactionTimeout;

  /// Creates an adapter. Use [collectionRef] to keep each user's data under
  /// their own path (recommended).
  FirestoreSyncAdapter(
    this.firestore, {
    CollectionReference<Map<String, dynamic>> Function(
      FirebaseFirestore,
      String,
    )?
    collectionRef,
    this.overlap = const Duration(seconds: 30),
    this.pushBatchSize = 100,
    this.transactionTimeout = const Duration(seconds: 30),
  }) : assert(pushBatchSize > 0 && pushBatchSize <= 500),
       collectionRef = collectionRef ?? ((db, name) => db.collection(name));

  // Cursor format: "<micros>" = high-water mark (next pull starts with
  // overlap), "p<micros>|<docId>" = next page of the same pull.
  @override
  Future<PullResult> pull(PullRequest request) async {
    final ref = collectionRef(firestore, request.collection);
    final raw = request.cursor ?? '0';
    Query<Map<String, dynamic>> query = ref
        .orderBy('serverUpdatedAt')
        .orderBy(FieldPath.documentId);
    int mark;

    if (raw.startsWith('p')) {
      final sep = raw.indexOf('|');
      mark = int.parse(raw.substring(1, sep));
      query = query.startAfter([_ts(mark), raw.substring(sep + 1)]);
    } else {
      mark = int.parse(raw);
      final from = mark - overlap.inMicroseconds;
      if (from > 0) {
        query = query.where('serverUpdatedAt', isGreaterThan: _ts(from));
      }
    }

    final snapshot = await query
        .limit(request.limit)
        .get(const GetOptions(source: Source.server));
    var high = mark;
    final records = <RemoteRecord>[];
    for (final doc in snapshot.docs) {
      final d = doc.data();
      final ts = d['serverUpdatedAt'];
      if (ts is Timestamp && ts.microsecondsSinceEpoch > high) {
        high = ts.microsecondsSinceEpoch;
      }
      records.add(
        RemoteRecord(
          id: doc.id,
          data: Map<String, dynamic>.from(
            _toJson(d['data'] ?? const {}) as Map,
          ),
          updatedAt: (d['updatedAt'] as num?)?.toInt() ?? 0,
          deleted: d['deleted'] as bool? ?? false,
        ),
      );
    }

    final hasMore = snapshot.docs.length >= request.limit;
    String cursor = '$high';
    if (hasMore) {
      final last = snapshot.docs.last;
      final ts = last.data()['serverUpdatedAt'] as Timestamp;
      cursor = 'p${ts.microsecondsSinceEpoch}|${last.id}';
    }
    return PullResult(records: records, cursor: cursor, hasMore: hasMore);
  }

  @override
  Future<PushResult> push(List<SyncChange> changes) async {
    final rejected = <SyncChange, String>{};
    // Transactions read before writing, so the server keeps the newest
    // version (last-write-wins) even if devices push out of order.
    for (var i = 0; i < changes.length; i += pushBatchSize) {
      final end = i + pushBatchSize;
      final chunk = changes.sublist(
        i,
        end > changes.length ? changes.length : end,
      );
      try {
        await _write(chunk);
      } on FirebaseException catch (e) {
        if (!_isPermanent(e)) rethrow;
        // Find the invalid change(s); store the rest.
        for (final change in chunk) {
          try {
            await _write([change]);
          } on FirebaseException catch (e) {
            if (!_isPermanent(e)) rethrow;
            rejected[change] = e.message ?? e.code;
          }
        }
      }
    }
    return PushResult(rejected: rejected);
  }

  Future<void> _write(List<SyncChange> changes) {
    return firestore.runTransaction((tx) async {
      final refs = [
        for (final c in changes)
          collectionRef(firestore, c.collection).doc(c.id),
      ];
      // Read in parallel: one network round trip instead of one per document.
      final snapshots = await Future.wait([for (final r in refs) tx.get(r)]);
      for (var i = 0; i < changes.length; i++) {
        final c = changes[i];
        final stored = (snapshots[i].data()?['updatedAt'] as num?)?.toInt();
        if (stored != null && stored > c.updatedAt) continue; // server is newer
        tx.set(refs[i], {
          'data': c.deleted ? <String, dynamic>{} : c.data,
          'updatedAt': c.updatedAt,
          'deleted': c.deleted,
          'serverUpdatedAt': FieldValue.serverTimestamp(),
        });
      }
    }, timeout: transactionTimeout);
  }

  static Timestamp _ts(int micros) =>
      Timestamp.fromMicrosecondsSinceEpoch(micros);

  static bool _isPermanent(FirebaseException e) =>
      e.code == 'permission-denied' || e.code == 'invalid-argument';

  /// Converts Firestore-only types (written by other clients or the console)
  /// to JSON values.
  static Object? _toJson(Object? v) => switch (v) {
    Timestamp t => t.toDate().toUtc().toIso8601String(),
    GeoPoint g => {'latitude': g.latitude, 'longitude': g.longitude},
    DocumentReference r => r.path,
    Blob b => b.bytes,
    Map m => {for (final e in m.entries) '${e.key}': _toJson(e.value)},
    List l => [for (final e in l) _toJson(e)],
    _ => v,
  };
}
