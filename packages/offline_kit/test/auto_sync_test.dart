import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_kit/offline_kit.dart';

import 'fake_server.dart';

class FakeConnectivity implements ConnectivityMonitor {
  bool online;
  final _controller = StreamController<bool>.broadcast();
  FakeConnectivity(this.online);

  void set(bool value) {
    online = value;
    _controller.add(value);
  }

  @override
  Future<bool> isOnline() async => online;

  @override
  Stream<bool> get onlineChanges => _controller.stream;
}

Future<void> waitFor(bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('syncs automatically after a write', () async {
    final server = FakeServer();
    final kit = await OfflineKit.inMemory(
      adapter: server.adapter(),
      syncCollections: {'notes'},
      autoSync: true,
    );
    await kit.collection('notes').put('n', {'v': 1});
    await waitFor(() => server.read('notes', 'n') != null);
    await kit.close();
  });

  test('waits while offline and syncs when the network returns', () async {
    final server = FakeServer();
    final net = FakeConnectivity(false);
    final kit = await OfflineKit.inMemory(
      adapter: server.adapter(),
      syncCollections: {'notes'},
      autoSync: true,
      connectivity: net,
    );
    expect(kit.syncState.phase, SyncPhase.offline);
    await kit.collection('notes').put('n', {'v': 1});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(server.read('notes', 'n'), isNull);
    expect(await kit.pendingCount(), 1);

    net.set(true);
    await waitFor(() => server.read('notes', 'n') != null);
    await waitFor(() => kit.syncState.phase == SyncPhase.idle);
    expect(await kit.pendingCount(), 0);
    await kit.close();
  });
}
