// Runs FirestoreSyncAdapter against the Firestore emulator from a real
// device. See README.md in this folder for how to start the emulator.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:offline_kit/offline_kit.dart';
import 'package:offline_kit_firestore/offline_kit_firestore.dart';

late FirebaseFirestore db;

// Every run (and every test) uses its own collections, so the emulator
// never needs clearing.
final run = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
var _n = 0;
String newCollection() => 'todos_${run}_${_n++}';

Future<OfflineKit> device(
  String collection, {
  ConflictResolver resolver = ConflictStrategy.lastWriteWins,
}) async {
  final kit = await OfflineKit.inMemory(
    adapter: FirestoreSyncAdapter(db),
    syncCollections: {collection},
    conflictResolver: resolver,
  );
  addTearDown(kit.close);
  return kit;
}

Future<SyncReport> synced(OfflineKit kit) async {
  final report = await kit.sync();
  expect(report.error, isNull, reason: 'sync failed: ${report.error}');
  return report;
}

bool gone(OfflineDocument? doc) => doc == null || doc.isDeleted;

Future<Map<String, dynamic>?> serverDoc(String collection, String id) async =>
    (await db
            .collection(collection)
            .doc(id)
            .get(const GetOptions(source: Source.server)))
        .data();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'demo-api-key',
        appId: '1:123456789012:android:0123456789abcdef',
        messagingSenderId: '123456789012',
        projectId: 'demo-offline-kit',
      ),
    );
    db = FirebaseFirestore.instance;
    db.settings = const Settings(persistenceEnabled: false);
    // A real phone reaches the emulator through `adb reverse tcp:8085
    // tcp:8085`, so keep "localhost" (FlutterFire would otherwise map it to
    // 10.0.2.2, which only works in the Android emulator).
    db.useFirestoreEmulator('localhost', 8085, automaticHostMapping: false);
  });

  testWidgets('push and pull between two devices', (_) async {
    final c = newCollection();
    final a = await device(c), b = await device(c);

    await a.collection(c).put('t1', {'title': 'Milk', 'done': false});
    expect((await synced(a)).pushed, 1);

    final stored = await serverDoc(c, 't1');
    expect(stored!['data'], {'title': 'Milk', 'done': false});
    expect(stored['updatedAt'], isA<int>());
    expect(stored['deleted'], false);
    expect(stored['serverUpdatedAt'], isA<Timestamp>());

    await synced(b);
    expect((await b.collection(c).get('t1'))!.data['title'], 'Milk');

    // The echo of our own push is not a conflict and nothing stays pending.
    final again = await synced(a);
    expect(again.conflicts, 0);
    expect(await a.pendingCount(), 0);
  });

  testWidgets('updates and deletes propagate', (_) async {
    final c = newCollection();
    final a = await device(c), b = await device(c);

    await a.collection(c).put('t1', {'title': 'Bread', 'done': false});
    await synced(a);
    await synced(b);

    await b.collection(c).update('t1', {'done': true});
    await synced(b);
    await synced(a);
    expect((await a.collection(c).get('t1'))!.data, {
      'title': 'Bread',
      'done': true,
    });

    await a.collection(c).delete('t1');
    await synced(a);
    expect((await serverDoc(c, 't1'))!['deleted'], true);
    await synced(b);
    expect(gone(await b.collection(c).get('t1')), isTrue);
    expect(await b.collection(c).count(), 0);
  });

  for (final laterDevice in ['A', 'B']) {
    testWidgets('last write wins: device $laterDevice edits later', (_) async {
      final c = newCollection();
      final a = await device(c), b = await device(c);
      await a.collection(c).put('t1', {'title': 'original'});
      await synced(a);
      await synced(b);

      // Both edit the same document while "offline" (no sync).
      final first = laterDevice == 'A' ? b : a;
      final second = laterDevice == 'A' ? a : b;
      await first.collection(c).update('t1', {'title': 'edit 1'});
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await second.collection(c).update('t1', {'title': 'edit 2'});

      // The device with the older edit syncs first: the newer edit still wins.
      await synced(first);
      final report = await synced(second);
      expect(report.conflicts, greaterThan(0));
      await synced(first);

      for (final kit in [a, b]) {
        expect((await kit.collection(c).get('t1'))!.data['title'], 'edit 2');
        expect(await kit.pendingCount(), 0);
      }
      expect((await serverDoc(c, 't1'))!['data']['title'], 'edit 2');
    });
  }

  testWidgets('server wins: the server version replaces a local edit', (
    _,
  ) async {
    final c = newCollection();
    final a = await device(c);
    final s = await device(c, resolver: ConflictStrategy.serverWins);
    await a.collection(c).put('t1', {'title': 'original'});
    await synced(a);
    await synced(s);

    await a.collection(c).update('t1', {'title': 'from A'});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    // s edits later, but its strategy is serverWins.
    await s.collection(c).update('t1', {'title': 'from S'});

    await synced(a);
    await synced(s);
    expect((await s.collection(c).get('t1'))!.data['title'], 'from A');
    expect(await s.pendingCount(), 0);
    expect((await serverDoc(c, 't1'))!['data']['title'], 'from A');
  });

  testWidgets('offline: edits stay pending and are pushed later', (_) async {
    final c = newCollection();
    final a = await device(c), b = await device(c);

    await db.disableNetwork();
    try {
      await a.collection(c).put('t1', {'title': 'written offline'});
      final report = await a.sync().timeout(const Duration(seconds: 60));
      expect(report.isSuccess, isFalse);
      expect(await a.pendingCount(), 1);
      expect((await a.collection(c).get('t1'))!.isPending, isTrue);
    } finally {
      await db.enableNetwork();
    }

    expect((await synced(a)).pushed, 1);
    expect(await a.pendingCount(), 0);
    await synced(b);
    expect((await b.collection(c).get('t1'))!.data['title'], 'written offline');
  });

  testWidgets('a change the rules refuse is rejected, the rest is stored', (
    _,
  ) async {
    final c = newCollection();
    final a = await device(c);

    await a.collection(c).put('bad', {'title': 'FORBIDDEN'});
    await a.collection(c).put('good', {'title': 'fine'});
    final report = await synced(a);
    expect(report.rejected, 1);
    expect(report.pushed, 1);

    final bad = await a.collection(c).get('bad');
    expect(bad!.hasSyncError, isTrue);
    expect(bad.syncError, isNotEmpty);
    expect(await serverDoc(c, 'bad'), isNull);
    expect((await serverDoc(c, 'good'))!['data']['title'], 'fine');
  });

  testWidgets('Firestore-only values from other clients arrive as JSON', (
    _,
  ) async {
    final c = newCollection();
    final b = await device(c);

    // Written by another client (for example the Firebase console).
    await db.collection(c).doc('ext').set({
      'data': {
        'title': 'from console',
        'at': Timestamp.fromDate(DateTime.utc(2026, 12, 25, 10)),
        'place': const GeoPoint(41.31, 69.28),
        'ref': db.doc('lists/home'),
        'tags': ['a', 'b'],
      },
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
      'deleted': false,
      'serverUpdatedAt': FieldValue.serverTimestamp(),
    });

    await synced(b);
    final doc = (await b.collection(c).get('ext'))!;
    expect(doc.data['title'], 'from console');
    expect(doc.data['at'], '2026-12-25T10:00:00.000Z');
    expect(doc.data['place'], {'latitude': 41.31, 'longitude': 69.28});
    expect(doc.data['ref'], 'lists/home');
    expect(doc.data['tags'], ['a', 'b']);
  });

  testWidgets('pages through 1200 documents', (_) async {
    final c = newCollection();
    final a = await device(c), b = await device(c);
    const total = 1200;

    await a.collection(c).putAll({
      for (var i = 0; i < total; i++) 'd$i': {'title': 'item $i', 'n': i},
    });
    final watch = Stopwatch()..start();
    expect((await synced(a)).pushed, total);
    final pushMs = watch.elapsedMilliseconds;

    watch.reset();
    final pulled = await synced(b);
    final pullMs = watch.elapsedMilliseconds;
    expect(pulled.pulled, greaterThanOrEqualTo(total));
    expect(await b.collection(c).count(), total);
    expect((await b.collection(c).get('d777'))!.data['n'], 777);

    // A later change still arrives after the big first sync.
    await a.collection(c).update('d5', {'title': 'changed'});
    await synced(a);
    await synced(b);
    expect((await b.collection(c).get('d5'))!.data['title'], 'changed');

    // ignore: avoid_print
    print('PERF push $total: ${pushMs}ms, pull $total: ${pullMs}ms');
  });
}
