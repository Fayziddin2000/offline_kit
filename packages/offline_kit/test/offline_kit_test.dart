import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_kit/offline_kit.dart';

import 'fake_server.dart';

/// Controllable clock so last-write-wins is deterministic.
class Clock {
  DateTime now = DateTime.utc(2026, 1, 1, 12);
  DateTime call() => now;
  void advance([Duration d = const Duration(seconds: 1)]) => now = now.add(d);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('local storage', () {
    late OfflineKit kit;
    setUp(() async => kit = await OfflineKit.inMemory());
    tearDown(() => kit.close());

    test('add, get, update, delete', () async {
      final todos = kit.collection('todos');
      final doc = await todos.add({'title': 'Milk', 'done': false});
      expect(doc.id, isNotEmpty);
      expect((await todos.get(doc.id))!['title'], 'Milk');

      await todos.update(doc.id, {'done': true});
      final updated = await todos.get(doc.id);
      expect(updated!.data, {'title': 'Milk', 'done': true});

      await todos.delete(doc.id);
      expect(await todos.get(doc.id), isNull);
      expect(await todos.count(), 0);
      expect(doc.isPending, isFalse, reason: 'local-only collection');
    });

    test('queries: filters, nested fields, ordering, paging', () async {
      final c = kit.collection('people');
      await c.putAll({
        'a': {
          'name': 'Ali',
          'age': 30,
          'active': true,
          'city': {'name': 'Tashkent'},
        },
        'b': {
          'name': 'Bobur',
          'age': 25,
          'active': false,
          'city': {'name': 'Samarkand'},
        },
        'c': {
          'name': 'Dilnoza',
          'age': 35,
          'active': true,
          'city': {'name': 'Tashkent'},
        },
        'd': {'name': 'Zarina_100%', 'age': null, 'active': true},
      });

      Future<List<String>> ids(OfflineQuery q) async =>
          (await q.get()).map((d) => d.id).toList();

      expect(await ids(c.query().where('active', isEqualTo: true)), [
        'a',
        'c',
        'd',
      ]);
      expect(
        await ids(
          c
              .query()
              .where('age', isGreaterThan: 26)
              .orderBy('age', descending: true),
        ),
        ['c', 'a'],
      );
      expect(await ids(c.query().where('city.name', isEqualTo: 'Tashkent')), [
        'a',
        'c',
      ]);
      expect(await ids(c.query().where('age', isNull: true)), ['d']);
      expect(await ids(c.query().where('name', whereIn: ['Ali', 'Bobur'])), [
        'a',
        'b',
      ]);
      expect(await ids(c.query().where('name', contains: '100%')), ['d']);
      expect(await ids(c.query().where('name', contains: 'li')), ['a']);
      expect(
        await ids(c.query().where('city.name', isNotEqualTo: 'Tashkent')),
        ['b', 'd'],
      );
      expect(await ids(c.query().orderBy('name').limit(2).offset(1)), [
        'b',
        'c',
      ]);
      expect(await c.query().where('active', isEqualTo: true).count(), 3);
    });

    test('rejects unsafe field names', () {
      final c = kit.collection('x');
      expect(
        () => c.query().where("a') OR 1=1 --", isEqualTo: 1),
        throwsArgumentError,
      );
    });

    test('watch emits on changes', () async {
      final c = kit.collection('todos');
      final emitted = <int>[];
      final sub = c.watchAll().listen((docs) => emitted.add(docs.length));
      await pumpEventQueue();
      await c.add({'t': 1});
      await pumpEventQueue();
      await c.add({'t': 2});
      await pumpEventQueue();
      await sub.cancel();
      expect(emitted, [0, 1, 2]);
    });

    test('stores DateTime and rejects non-JSON values', () async {
      final c = kit.collection('events');
      final when = DateTime.utc(2026, 5, 1, 10);
      await c.put('e', {'at': when});
      expect((await c.get('e'))!['at'], when.toIso8601String());
      expect(await c.query().where('at', isEqualTo: when).count(), 1);
      expect(() => c.put('bad', {'x': Object()}), throwsArgumentError);
    });

    test('key-value store', () async {
      await kit.kv.set('theme', 'dark');
      await kit.kv.set('limits', {'max': 5});
      expect(await kit.kv.get<String>('theme'), 'dark');
      expect(await kit.kv.get<Map>('limits'), {'max': 5});
      await kit.kv.remove('theme');
      expect(await kit.kv.get<String>('theme'), isNull);
      expect(await kit.kv.keys(), ['limits']);
    });
  });

  group('sync', () {
    late FakeServer server;
    late Clock clock;

    Future<OfflineKit> device({
      ConflictResolver? resolver,
      SyncAdapter? adapter,
    }) => OfflineKit.inMemory(
      adapter: adapter ?? server.adapter(),
      syncCollections: {'notes'},
      conflictResolver: resolver ?? ConflictStrategy.lastWriteWins,
      clock: clock.call,
    );

    setUp(() {
      server = FakeServer();
      clock = Clock();
    });

    test('changes go through the outbox to another device', () async {
      final a = await device();
      final b = await device();
      final doc = await a.collection('notes').add({'text': 'hello'});
      expect(doc.isPending, isTrue);
      expect(await a.pendingCount(), 1);

      final report = await a.sync();
      expect(report.isSuccess, isTrue);
      expect(report.pushed, 1);
      expect(await a.pendingCount(), 0);
      expect(server.read('notes', doc.id), {'text': 'hello'});

      await b.sync();
      expect((await b.collection('notes').get(doc.id))!['text'], 'hello');
      await a.close();
      await b.close();
    });

    test('several edits collapse into one push', () async {
      final a = await device();
      final notes = a.collection('notes');
      await notes.put('n', {'v': 1});
      await notes.put('n', {'v': 2});
      await notes.put('n', {'v': 3});
      final report = await a.sync();
      expect(report.pushed, 1);
      expect(server.read('notes', 'n'), {'v': 3});
      await a.close();
    });

    test('deletes are synced', () async {
      final a = await device();
      final b = await device();
      await a.collection('notes').put('n', {'v': 1});
      await a.sync();
      await b.sync();
      clock.advance();
      await a.collection('notes').delete('n');
      await a.sync();
      expect(server.isDeleted('notes', 'n'), isTrue);
      await b.sync();
      expect(await b.collection('notes').get('n'), isNull);
      await a.close();
      await b.close();
    });

    test('offline: changes are kept and pushed later', () async {
      final adapter = server.adapter();
      final a = await device(adapter: adapter);
      (adapter as dynamic).offline = true;
      await a.collection('notes').put('n', {'v': 1});
      final failed = await a.sync();
      expect(failed.isSuccess, isFalse);
      expect(a.syncState.phase, SyncPhase.error);
      expect(await a.pendingCount(), 1);

      (adapter as dynamic).offline = false;
      final ok = await a.sync();
      expect(ok.isSuccess, isTrue);
      expect(server.read('notes', 'n'), {'v': 1});
      expect(a.syncState.phase, SyncPhase.idle);
      await a.close();
    });

    test('rejected changes are marked and not retried', () async {
      final a = await device(
        adapter: server.adapter(reject: (c) => c.data['v'] == 'bad'),
      );
      final notes = a.collection('notes');
      await notes.put('good', {'v': 'ok'});
      await notes.put('bad', {'v': 'bad'});
      final report = await a.sync();
      expect(report.pushed, 1);
      expect(report.rejected, 1);
      final bad = await notes.get('bad');
      expect(bad!.hasSyncError, isTrue);
      expect(bad.syncError, 'invalid');
      expect((await a.sync()).rejected, 0, reason: 'not retried');

      await notes.put('bad', {'v': 'fixed'}); // editing again retries it
      expect((await a.sync()).pushed, 1);
      await a.close();
    });

    test('an edit made while pushing is not lost', () async {
      final adapter = server.adapter();
      final a = await device(adapter: adapter);
      final notes = a.collection('notes');
      await notes.put('n', {'v': 1});
      var edited = false;
      (adapter as dynamic).duringPush = () async {
        if (edited) return;
        edited = true;
        clock.advance();
        await notes.put('n', {'v': 2});
      };
      await a.sync();
      // The engine queues another run for the edit made during the push.
      expect(server.read('notes', 'n'), {'v': 2});
      expect(await a.pendingCount(), 0);
      await a.close();
    });

    group('conflicts', () {
      /// Both devices have 'n' synced, then both edit it offline;
      /// device b edits later than a.
      Future<(OfflineKit, OfflineKit)> conflict({
        ConflictResolver? resolver,
      }) async {
        final a = await device(resolver: resolver);
        final b = await device(resolver: resolver);
        await a.collection('notes').put('n', {'title': 'base', 'body': 'base'});
        await a.sync();
        await b.sync();
        clock.advance();
        await a.collection('notes').put('n', {
          'title': 'from A',
          'body': 'base',
        });
        clock.advance();
        await b.collection('notes').put('n', {
          'title': 'base',
          'body': 'from B',
        });
        return (a, b);
      }

      Future<Map<String, dynamic>?> data(OfflineKit k) async =>
          (await k.collection('notes').get('n'))?.data;

      test('last write wins (default)', () async {
        final (a, b) = await conflict();
        await b.sync(); // newer edit reaches the server first
        final report = await a.sync(); // older local edit loses
        expect(report.conflicts, 1);
        expect(await data(a), {'title': 'base', 'body': 'from B'});
        expect(server.read('notes', 'n'), {'title': 'base', 'body': 'from B'});
        await a.close();
        await b.close();
      });

      test('last write wins when the older edit syncs first', () async {
        final (a, b) = await conflict();
        await a.sync();
        await b.sync(); // b is newer: keeps its version and pushes it
        await a.sync();
        expect(await data(a), {'title': 'base', 'body': 'from B'});
        expect(await data(b), {'title': 'base', 'body': 'from B'});
        await a.close();
        await b.close();
      });

      test('server wins', () async {
        final (a, b) = await conflict(resolver: ConflictStrategy.serverWins);
        await a.sync();
        await b.sync();
        expect(await data(b), {'title': 'from A', 'body': 'base'});
        await a.close();
        await b.close();
      });

      test('client wins', () async {
        final (a, b) = await conflict(resolver: ConflictStrategy.clientWins);
        await b.sync();
        await a.sync(); // a's older edit still wins
        expect(server.read('notes', 'n'), {'title': 'from A', 'body': 'base'});
        await b.sync();
        expect(await data(b), {'title': 'from A', 'body': 'base'});
        await a.close();
        await b.close();
      });

      test('custom resolver can merge', () async {
        SyncConflict? seen;
        final (a, b) = await conflict(
          resolver: (c) {
            seen = c;
            return ConflictResolution.merge({
              'title': c.local.data['title'] != 'base'
                  ? c.local.data['title']
                  : c.remote.data['title'],
              'body': c.local.data['body'] != 'base'
                  ? c.local.data['body']
                  : c.remote.data['body'],
            });
          },
        );
        await b.sync();
        await a.sync();
        expect(seen!.local.data['title'], 'from A');
        expect(seen!.remote.data['body'], 'from B');
        const merged = {'title': 'from A', 'body': 'from B'};
        expect(await data(a), merged);
        expect(server.read('notes', 'n'), merged);
        await b.sync();
        expect(await data(b), merged);
        await a.close();
        await b.close();
      });
    });

    test('pulls large data sets in pages', () async {
      for (var i = 0; i < 1234; i++) {
        server.write('notes', 'n$i', {'i': i}, updatedAt: 1);
      }
      final a = await device();
      final report = await a.sync();
      expect(report.pulled, 1234);
      expect(await a.collection('notes').count(), 1234);
      expect((await a.sync()).pulled, 0, reason: 'cursor stored');
      await a.close();
    });
  });
}
