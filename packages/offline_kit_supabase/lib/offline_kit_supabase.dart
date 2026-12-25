/// Supabase / Postgres sync adapter for offline_kit.
library;

import 'package:offline_kit/offline_kit.dart';
import 'package:supabase/supabase.dart';

/// Syncs offline_kit with Supabase. Run `sql/setup.sql` in your project first.
///
/// ```dart
/// final kit = await OfflineKit.open(
///   adapter: SupabaseSyncAdapter(Supabase.instance.client),
///   syncCollections: {'todos', 'notes'},
/// );
/// ```
///
/// The user must be signed in: records are stored per user and protected by
/// Row Level Security.
class SupabaseSyncAdapter implements SyncAdapter {
  /// The Supabase client; the user must be signed in.
  final SupabaseClient client;

  /// Table created by `sql/setup.sql`.
  final String table;

  /// Push function created by `sql/setup.sql`.
  final String pushFunction;

  /// Each new sync re-reads this many sequence numbers before the last
  /// position, so writes committed out of order by concurrent transactions
  /// are never skipped. Re-read records that did not change are ignored.
  final int seqOverlap;

  /// Whether a signed-in user is required (true for `sql/setup.sql`, whose
  /// Row Level Security only allows signed-in users). Without a session the
  /// adapter throws [SupabaseSignInRequiredException], so changes stay
  /// queued and are pushed once the user signs in, instead of being refused
  /// by the server as permission errors.
  final bool requireSignIn;

  /// Creates an adapter. Change [table] and [pushFunction] only if you
  /// renamed them in `sql/setup.sql`.
  SupabaseSyncAdapter(
    this.client, {
    this.table = 'offline_records',
    this.pushFunction = 'offline_kit_push',
    this.seqOverlap = 1000,
    this.requireSignIn = true,
  });

  // Cursor format: "123" = high-water mark (next pull starts with overlap),
  // "p123" = continue right after seq 123 (next page of the same pull).
  @override
  Future<PullResult> pull(PullRequest request) async {
    _checkSignedIn();
    final raw = request.cursor ?? '0';
    final continuing = raw.startsWith('p');
    final mark = int.parse(continuing ? raw.substring(1) : raw);
    final after = continuing ? mark : (mark - seqOverlap).clamp(0, mark);

    final List<dynamic> rows = await client
        .from(table)
        .select('id, data, updated_at, deleted, seq')
        .eq('collection', request.collection)
        .gt('seq', after)
        .order('seq', ascending: true)
        .limit(request.limit);

    var high = mark;
    final records = <RemoteRecord>[];
    for (final r in rows.cast<Map<String, dynamic>>()) {
      final seq = (r['seq'] as num).toInt();
      if (seq > high) high = seq;
      records.add(
        RemoteRecord(
          id: r['id'] as String,
          data: Map<String, dynamic>.from((r['data'] as Map?) ?? const {}),
          updatedAt: (r['updated_at'] as num).toInt(),
          deleted: r['deleted'] as bool? ?? false,
        ),
      );
    }
    final hasMore = rows.length >= request.limit;
    final lastSeq = rows.isEmpty ? after : (rows.last['seq'] as num).toInt();
    return PullResult(
      records: records,
      cursor: hasMore ? 'p$lastSeq' : '$high',
      hasMore: hasMore,
    );
  }

  @override
  Future<PushResult> push(List<SyncChange> changes) async {
    _checkSignedIn();
    try {
      await _send(changes);
      return const PushResult.ok();
    } on PostgrestException catch (e) {
      if (!_isPermanent(e) || changes.length == 1) {
        if (_isPermanent(e)) {
          return PushResult(rejected: {changes.single: e.message});
        }
        rethrow;
      }
    }
    // One change in the batch is invalid: send them one by one to find it,
    // so the valid ones are still stored.
    final rejected = <SyncChange, String>{};
    for (final change in changes) {
      try {
        await _send([change]);
      } on PostgrestException catch (e) {
        if (!_isPermanent(e)) rethrow;
        rejected[change] = e.message;
      }
    }
    return PushResult(rejected: rejected);
  }

  void _checkSignedIn() {
    if (requireSignIn && client.auth.currentSession == null) {
      throw const SupabaseSignInRequiredException();
    }
  }

  Future<void> _send(List<SyncChange> changes) => client.rpc(
    pushFunction,
    params: {'changes': changes.map((c) => c.toJson()).toList()},
  );

  /// Errors that retrying will not fix: invalid data, constraint and
  /// permission violations. Network and server errors are retried.
  static bool _isPermanent(PostgrestException e) {
    final code = e.code ?? '';
    return code.startsWith('22') || // data exception
        code.startsWith('23') || // integrity constraint violation
        code == '42501'; // insufficient privilege / RLS
  }
}

/// Thrown by [SupabaseSyncAdapter] when no user is signed in. Sync is retried
/// later; queued changes are kept.
class SupabaseSignInRequiredException implements Exception {
  /// Creates the exception.
  const SupabaseSignInRequiredException();

  @override
  String toString() =>
      'SupabaseSignInRequiredException: sign in before syncing; '
      'changes stay queued until then.';
}
