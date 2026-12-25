import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../sync/sync_adapter.dart';

/// Syncs with your own HTTP API.
///
/// Protocol (JSON):
///
/// `GET  {base}/sync/pull?collection=todos&cursor=...&limit=500`
/// ```json
/// {"records": [{"id": "1", "data": {...}, "updatedAt": 1735100000000, "deleted": false}],
///  "cursor": "next-position", "hasMore": false}
/// ```
///
/// `POST {base}/sync/push` with `{"changes": [{"collection", "id", "data", "updatedAt", "deleted"}]}`
/// ```json
/// {"rejected": [{"collection": "todos", "id": "1", "reason": "title is required"}]}
/// ```
///
/// The server should store a change only if its `updatedAt` is not older than
/// the stored one (last-write-wins), and return records ordered by a
/// server-side sequence or timestamp so the cursor never skips writes.
class RestSyncAdapter implements SyncAdapter {
  /// Base address of your API, e.g. `https://api.example.com/v1`.
  final Uri baseUri;

  /// Path of the pull endpoint, relative to [baseUri].
  final String pullPath;

  /// Path of the push endpoint, relative to [baseUri].
  final String pushPath;

  /// Extra headers per request, e.g. a fresh auth token.
  final FutureOr<Map<String, String>> Function()? headers;

  /// Maximum time for one HTTP request before it fails and is retried later.
  final Duration timeout;
  final http.Client _client;

  /// Creates an adapter for the API at [baseUri].
  ///
  /// Throws [ArgumentError] for a non-HTTPS [baseUri] unless it points to
  /// localhost or [allowInsecure] is true. Pass [client] to reuse or mock an
  /// HTTP client.
  RestSyncAdapter({
    required this.baseUri,
    this.pullPath = 'sync/pull',
    this.pushPath = 'sync/push',
    this.headers,
    this.timeout = const Duration(seconds: 30),
    bool allowInsecure = false,
    http.Client? client,
  }) : _client = client ?? http.Client() {
    final local = const {
      'localhost',
      '127.0.0.1',
      '10.0.2.2',
    }.contains(baseUri.host);
    if (baseUri.scheme != 'https' && !allowInsecure && !local) {
      throw ArgumentError.value(
        baseUri,
        'baseUri',
        'Use https so synced data is encrypted in transit '
            '(or pass allowInsecure: true for development)',
      );
    }
  }

  Uri _endpoint(String path, [Map<String, String>? query]) => baseUri.replace(
    pathSegments: [
      ...baseUri.pathSegments.where((s) => s.isNotEmpty),
      ...path.split('/').where((s) => s.isNotEmpty),
    ],
    queryParameters: query,
  );

  Future<Map<String, String>> _headers() async => {
    'Accept': 'application/json',
    'Content-Type': 'application/json',
    ...?await headers?.call(),
  };

  @override
  Future<PullResult> pull(PullRequest request) async {
    final uri = _endpoint(pullPath, {
      'collection': request.collection,
      'limit': '${request.limit}',
      if (request.cursor != null) 'cursor': request.cursor!,
    });
    final response = await _client
        .get(uri, headers: await _headers())
        .timeout(timeout);
    final body = _decode(response);
    return PullResult(
      records: [
        for (final r in (body['records'] as List? ?? const []))
          RemoteRecord.fromJson(Map<String, dynamic>.from(r as Map)),
      ],
      cursor: body['cursor']?.toString(),
      hasMore: body['hasMore'] as bool? ?? false,
    );
  }

  @override
  Future<PushResult> push(List<SyncChange> changes) async {
    final response = await _client
        .post(
          _endpoint(pushPath),
          headers: await _headers(),
          body: jsonEncode({
            'changes': changes.map((c) => c.toJson()).toList(),
          }),
        )
        .timeout(timeout);
    final body = _decode(response);
    final byKey = {for (final c in changes) '${c.collection}\u0000${c.id}': c};
    final rejected = <SyncChange, String>{};
    for (final r in (body['rejected'] as List? ?? const [])) {
      final m = r as Map;
      final change = byKey['${m['collection']}\u0000${m['id']}'];
      if (change != null) rejected[change] = '${m['reason'] ?? 'rejected'}';
    }
    return PushResult(rejected: rejected);
  }

  Map<String, dynamic> _decode(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SyncHttpException(response.statusCode, response.body);
    }
    if (response.body.isEmpty) return const {};
    return Map<String, dynamic>.from(jsonDecode(response.body) as Map);
  }

  /// Closes the underlying HTTP client.
  void close() => _client.close();
}

/// The server answered a sync request with a non-2xx status code.
/// The sync is retried later.
class SyncHttpException implements Exception {
  /// HTTP status code of the response.
  final int statusCode;

  /// Response body, shortened to 300 characters.
  final String body;

  /// Creates an exception for a response with [statusCode] and [body].
  SyncHttpException(this.statusCode, String body)
    : body = body.length > 300 ? '${body.substring(0, 300)}…' : body;

  @override
  String toString() => 'SyncHttpException($statusCode): $body';
}
