import 'package:offline_kit/offline_kit.dart';

/// In-memory backend that behaves like the Supabase setup: server-side
/// last-write-wins on push and a monotonic sequence as the pull cursor.
class FakeServer {
  final Map<String, Map<String, _Row>> _data = {};
  int _seq = 0;

  void write(
    String collection,
    String id,
    Map<String, dynamic> data, {
    required int updatedAt,
    bool deleted = false,
  }) {
    final rows = _data.putIfAbsent(collection, () => {});
    final existing = rows[id];
    if (existing != null && existing.updatedAt > updatedAt) return; // LWW
    rows[id] = _Row(id, Map.of(data), updatedAt, deleted, ++_seq);
  }

  Map<String, dynamic>? read(String collection, String id) {
    final r = _data[collection]?[id];
    return r == null || r.deleted ? null : r.data;
  }

  bool isDeleted(String collection, String id) =>
      _data[collection]?[id]?.deleted ?? false;

  SyncAdapter adapter({bool Function(SyncChange)? reject}) =>
      _FakeAdapter(this, reject);
}

class _Row {
  final String id;
  final Map<String, dynamic> data;
  final int updatedAt;
  final bool deleted;
  final int seq;
  _Row(this.id, this.data, this.updatedAt, this.deleted, this.seq);
}

class _FakeAdapter implements SyncAdapter {
  final FakeServer server;
  final bool Function(SyncChange)? reject;
  bool offline = false;
  int pushCalls = 0;
  Future<void> Function()? duringPush;

  _FakeAdapter(this.server, this.reject);

  @override
  Future<PullResult> pull(PullRequest request) async {
    if (offline) throw Exception('offline');
    final after = int.tryParse(request.cursor ?? '') ?? 0;
    final rows =
        (server._data[request.collection]?.values ?? const <_Row>[])
            .where((r) => r.seq > after)
            .toList()
          ..sort((a, b) => a.seq.compareTo(b.seq));
    final page = rows.take(request.limit).toList();
    return PullResult(
      records: [
        for (final r in page)
          RemoteRecord(
            id: r.id,
            data: Map.of(r.data),
            updatedAt: r.updatedAt,
            deleted: r.deleted,
          ),
      ],
      cursor: page.isEmpty ? request.cursor : '${page.last.seq}',
      hasMore: rows.length > page.length,
    );
  }

  @override
  Future<PushResult> push(List<SyncChange> changes) async {
    if (offline) throw Exception('offline');
    pushCalls++;
    await duringPush?.call();
    final rejected = <SyncChange, String>{};
    for (final c in changes) {
      if (reject?.call(c) ?? false) {
        rejected[c] = 'invalid';
        continue;
      }
      server.write(
        c.collection,
        c.id,
        c.data,
        updatedAt: c.updatedAt,
        deleted: c.deleted,
      );
    }
    return PushResult(rejected: rejected);
  }
}
