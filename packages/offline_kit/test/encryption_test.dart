import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_kit/offline_kit.dart';

import 'fake_server.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(
    () async => dir = await Directory.systemTemp.createTemp('offline_kit_test'),
  );
  tearDown(() => dir.delete(recursive: true));

  Future<OfflineKit> open(OfflineEncryption encryption) => OfflineKit.open(
    directory: dir,
    encryption: encryption,
    connectivity: const AlwaysOnlineMonitor(),
  );

  Future<String> rawFileContents() async {
    final buffer = BytesBuilder();
    for (final f in dir.listSync().whereType<File>()) {
      buffer.add(await f.readAsBytes());
    }
    return latin1.decode(buffer.takeBytes());
  }

  const secret = 'SECRET-PASSPORT-AA1234567';

  test('encrypted database: data is not readable from the file', () async {
    final kit = await open(
      const OfflineEncryption.key('correct horse battery staple'),
    );
    await kit.collection('users').put('u1', {'passport': secret});
    await kit.kv.set('token', secret);
    await kit.close();

    final raw = await rawFileContents();
    expect(raw.contains(secret), isFalse);
    expect(
      raw.contains('SQLite format 3'),
      isFalse,
      reason: 'header must be encrypted too',
    );

    final reopened = await open(
      const OfflineEncryption.key('correct horse battery staple'),
    );
    expect((await reopened.collection('users').get('u1'))!['passport'], secret);
    await reopened.close();
  });

  test('wrong key cannot open the database', () async {
    final kit = await open(const OfflineEncryption.key('right key'));
    await kit.collection('c').put('1', {'x': 1});
    await kit.close();
    await expectLater(
      open(const OfflineEncryption.key('wrong key')),
      throwsA(anything),
    );
    await expectLater(open(const OfflineEncryption.none()), throwsA(anything));
  });

  test('keys with quotes are handled safely', () async {
    const key = "it's a \"key\"; DROP TABLE records; --";
    final kit = await open(const OfflineEncryption.key(key));
    await kit.collection('c').put('1', {'x': 1});
    await kit.close();
    final again = await open(const OfflineEncryption.key(key));
    expect(await again.collection('c').count(), 1);
    await again.close();
  });

  test(
    'without encryption the data is plaintext (sanity check of the test)',
    () async {
      final kit = await open(const OfflineEncryption.none());
      await kit.collection('users').put('u1', {'passport': secret});
      await kit.close();
      expect((await rawFileContents()).contains(secret), isTrue);
    },
  );

  test('turning on sync uploads documents written while local-only', () async {
    final local = await open(const OfflineEncryption.none());
    await local.collection('todos').put('old', {'t': 'written offline-only'});
    await local.close();

    final server = FakeServer();
    final synced = await OfflineKit.open(
      directory: dir,
      encryption: const OfflineEncryption.none(),
      connectivity: const AlwaysOnlineMonitor(),
      adapter: server.adapter(),
      syncCollections: {'todos'},
      autoSync: false,
    );
    expect(await synced.pendingCount(), 1);
    await synced.sync();
    expect(server.read('todos', 'old'), {'t': 'written offline-only'});
    await synced.close();
  });

  test('performance: 10 000 writes and indexed-free JSON queries', () async {
    final kit = await open(const OfflineEncryption.key('perf'));
    final c = kit.collection('items');
    final sw = Stopwatch()..start();
    await c.putAll({
      for (var i = 0; i < 10000; i++)
        'item$i': {'n': i, 'even': i.isEven, 'name': 'Item $i'},
    });
    final writeMs = sw.elapsedMilliseconds;
    sw.reset();
    final count = await c
        .query()
        .where('even', isEqualTo: true)
        .where('n', isGreaterThan: 5000)
        .count();
    final page = await c.query().orderBy('n', descending: true).limit(50).get();
    final queryMs = sw.elapsedMilliseconds;
    // ignore: avoid_print
    print(
      '10k encrypted writes: ${writeMs}ms, 2 queries over 10k docs: ${queryMs}ms',
    );
    expect(count, 2499);
    expect(page.first['n'], 9999);
    await kit.close();
  });
}
