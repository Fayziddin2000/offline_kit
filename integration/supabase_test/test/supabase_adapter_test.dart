// Runs SupabaseSyncAdapter against a local Supabase stack (see README.md).
// Reads SUPABASE_URL and SUPABASE_ANON_KEY from the environment.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_kit/offline_kit.dart';
import 'package:offline_kit_supabase/offline_kit_supabase.dart';
import 'package:supabase/supabase.dart';

final url = Platform.environment['SUPABASE_URL'] ?? 'http://127.0.0.1:54321';
final anonKey = Platform.environment['SUPABASE_ANON_KEY'] ?? '';
const kongContainer = 'supabase_kong_offline_kit_test';
const password = 'test-password-123';

// Pure Dart clients have no storage for the PKCE flow.
SupabaseClient newClient() => SupabaseClient(
  url,
  anonKey,
  authOptions: const AuthClientOptions(authFlowType: AuthFlowType.implicit),
);

final run = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
var _n = 0;

/// A new user for each test, so tests never see each other's records.
Future<String> newUser() async {
  final email = 'user_${run}_${_n++}@example.com';
  final client = newClient();
  await client.auth.signUp(email: email, password: password);
  await client.dispose();
  return email;
}

/// A client for one "device", signed in as [email] (or anonymous).
Future<SupabaseClient> clientFor(String? email) async {
  final client = newClient();
  if (email != null) {
    await client.auth.signInWithPassword(email: email, password: password);
  }
  addTearDown(client.dispose);
  return client;
}

Future<OfflineKit> device(
  SupabaseClient client, {
  ConflictResolver resolver = ConflictStrategy.lastWriteWins,
}) async {
  final kit = await OfflineKit.inMemory(
    adapter: SupabaseSyncAdapter(client),
    syncCollections: {'todos'},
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

Future<Map<String, dynamic>?> serverRow(SupabaseClient c, String id) => c
    .from('offline_records')
    .select()
    .eq('collection', 'todos')
    .eq('id', id)
    .maybeSingle();

Future<void> docker(List<String> args) async {
  final r = await Process.run('docker', args);
  if (r.exitCode != 0) throw StateError('docker $args: ${r.stderr}');
}

void main() {
  setUpAll(() {
    if (anonKey.isEmpty) fail('Set SUPABASE_ANON_KEY (see README.md).');
  });

  test('push and pull between two devices of one user', () async {
    final user = await newUser();
    final ca = await clientFor(user), cb = await clientFor(user);
    final a = await device(ca), b = await device(cb);

    await a.collection('todos').put('t1', {'title': 'Milk', 'done': false});
    expect((await synced(a)).pushed, 1);

    final row = await serverRow(ca, 't1');
    expect(row!['data'], {'title': 'Milk', 'done': false});
    expect(row['deleted'], false);
    expect(row['user_id'], ca.auth.currentUser!.id);

    await synced(b);
    expect((await b.collection('todos').get('t1'))!.data['title'], 'Milk');

    final again = await synced(a);
    expect(again.conflicts, 0);
    expect(await a.pendingCount(), 0);
  });

  test('updates and deletes propagate', () async {
    final user = await newUser();
    final ca = await clientFor(user);
    final a = await device(ca), b = await device(await clientFor(user));

    await a.collection('todos').put('t1', {'title': 'Bread', 'done': false});
    await synced(a);
    await synced(b);

    await b.collection('todos').update('t1', {'done': true});
    await synced(b);
    await synced(a);
    expect((await a.collection('todos').get('t1'))!.data, {
      'title': 'Bread',
      'done': true,
    });

    await a.collection('todos').delete('t1');
    await synced(a);
    expect((await serverRow(ca, 't1'))!['deleted'], true);
    await synced(b);
    final gone = await b.collection('todos').get('t1');
    expect(gone == null || gone.isDeleted, isTrue);
    expect(await b.collection('todos').count(), 0);
  });

  for (final laterDevice in ['A', 'B']) {
    test('last write wins: device $laterDevice edits later', () async {
      final user = await newUser();
      final ca = await clientFor(user);
      final a = await device(ca), b = await device(await clientFor(user));
      await a.collection('todos').put('t1', {'title': 'original'});
      await synced(a);
      await synced(b);

      final first = laterDevice == 'A' ? b : a;
      final second = laterDevice == 'A' ? a : b;
      await first.collection('todos').update('t1', {'title': 'edit 1'});
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await second.collection('todos').update('t1', {'title': 'edit 2'});

      await synced(first);
      expect((await synced(second)).conflicts, greaterThan(0));
      await synced(first);

      for (final kit in [a, b]) {
        expect(
          (await kit.collection('todos').get('t1'))!.data['title'],
          'edit 2',
        );
        expect(await kit.pendingCount(), 0);
      }
      expect((await serverRow(ca, 't1'))!['data']['title'], 'edit 2');
    });
  }

  test('an older push never overwrites a newer row on the server', () async {
    final user = await newUser();
    final ca = await clientFor(user);
    final a = await device(ca);
    await a.collection('todos').put('t1', {'title': 'new'});
    await synced(a);
    final stored = (await serverRow(ca, 't1'))!['updated_at'] as int;

    // A late, older change straight to the push function (as a device with
    // a slow clock or a delayed request would send it).
    await ca.rpc(
      'offline_kit_push',
      params: {
        'changes': [
          {
            'collection': 'todos',
            'id': 't1',
            'data': {'title': 'old'},
            'updatedAt': stored - 1000,
            'deleted': false,
          },
        ],
      },
    );
    expect((await serverRow(ca, 't1'))!['data']['title'], 'new');
  });

  test('server wins: the server version replaces a local edit', () async {
    final user = await newUser();
    final ca = await clientFor(user);
    final a = await device(ca);
    final s = await device(
      await clientFor(user),
      resolver: ConflictStrategy.serverWins,
    );
    await a.collection('todos').put('t1', {'title': 'original'});
    await synced(a);
    await synced(s);

    await a.collection('todos').update('t1', {'title': 'from A'});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await s.collection('todos').update('t1', {'title': 'from S'});

    await synced(a);
    await synced(s);
    expect((await s.collection('todos').get('t1'))!.data['title'], 'from A');
    expect(await s.pendingCount(), 0);
    expect((await serverRow(ca, 't1'))!['data']['title'], 'from A');
  });

  test('users only see their own records (Row Level Security)', () async {
    final u1 = await newUser(), u2 = await newUser();
    final c1 = await clientFor(u1), c2 = await clientFor(u2);
    final k1 = await device(c1), k2 = await device(c2);

    await k1.collection('todos').put('same-id', {'title': 'user 1'});
    await synced(k1);
    await k2.collection('todos').put('same-id', {'title': 'user 2'});
    await synced(k2);

    await synced(k1);
    expect(
      (await k1.collection('todos').get('same-id'))!.data['title'],
      'user 1',
    );
    expect(
      (await k2.collection('todos').get('same-id'))!.data['title'],
      'user 2',
    );
    final visibleTo2 = await c2.from('offline_records').select('data');
    expect(visibleTo2.map((r) => r['data']['title']), ['user 2']);
  });

  test(
    'a change the database refuses is rejected, the rest is stored',
    () async {
      final user = await newUser();
      final ca = await clientFor(user);
      final a = await device(ca);

      await a.collection('todos').put('bad', {'title': 'FORBIDDEN'});
      await a.collection('todos').put('good', {'title': 'fine'});
      final report = await synced(a);
      expect(report.rejected, 1);

      final bad = await a.collection('todos').get('bad');
      expect(bad!.hasSyncError, isTrue);
      expect(bad.syncError, isNotEmpty);
      expect(await serverRow(ca, 'bad'), isNull);
      expect((await serverRow(ca, 'good'))!['data']['title'], 'fine');
    },
  );

  test('not signed in: changes wait and are pushed after sign-in', () async {
    final user = await newUser();
    final client = await clientFor(null);
    final a = await device(client);

    await a.collection('todos').put('t1', {'title': 'before sign-in'});
    final report = await a.sync();
    expect(report.isSuccess, isFalse);
    final doc = (await a.collection('todos').get('t1'))!;
    expect(doc.hasSyncError, isFalse, reason: 'must not be rejected for good');
    expect(await a.pendingCount(), 1);

    await client.auth.signInWithPassword(email: user, password: password);
    expect((await synced(a)).pushed, 1);
    expect((await serverRow(client, 't1'))!['data']['title'], 'before sign-in');
  });

  test(
    'server down: edits stay pending and are pushed later',
    () async {
      final user = await newUser();
      final ca = await clientFor(user);
      final a = await device(ca), b = await device(await clientFor(user));

      await docker(['stop', kongContainer]);
      try {
        await a.collection('todos').put('t1', {'title': 'written offline'});
        final report = await a.sync().timeout(const Duration(seconds: 60));
        expect(report.isSuccess, isFalse);
        expect(await a.pendingCount(), 1);
        expect((await a.collection('todos').get('t1'))!.hasSyncError, isFalse);
      } finally {
        await docker(['start', kongContainer]);
      }
      // Wait until the API answers again.
      for (var i = 0; i < 60; i++) {
        try {
          await ca.from('offline_records').select('id').limit(1);
          break;
        } catch (_) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }

      expect((await synced(a)).pushed, 1);
      await synced(b);
      expect(
        (await b.collection('todos').get('t1'))!.data['title'],
        'written offline',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('pages through 1200 documents', () async {
    final user = await newUser();
    final a = await device(await clientFor(user));
    final b = await device(await clientFor(user));
    const total = 1200;

    await a.collection('todos').putAll({
      for (var i = 0; i < total; i++) 'd$i': {'title': 'item $i', 'n': i},
    });
    final watch = Stopwatch()..start();
    expect((await synced(a)).pushed, total);
    final pushMs = watch.elapsedMilliseconds;

    watch.reset();
    final pulled = await synced(b);
    final pullMs = watch.elapsedMilliseconds;
    expect(pulled.pulled, greaterThanOrEqualTo(total));
    expect(await b.collection('todos').count(), total);
    expect((await b.collection('todos').get('d777'))!.data['n'], 777);

    await a.collection('todos').update('d5', {'title': 'changed'});
    await synced(a);
    await synced(b);
    expect((await b.collection('todos').get('d5'))!.data['title'], 'changed');

    // ignore: avoid_print
    print('PERF push $total: ${pushMs}ms, pull $total: ${pullMs}ms');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
