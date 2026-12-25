// Demo sync server for offline_kit's RestSyncAdapter. Development only.
//
//   dart run server/sync_server.dart            (listens on 127.0.0.1:8080)
//   adb reverse tcp:8080 tcp:8080               (phone's localhost -> this Mac)
//
// Open http://localhost:8080 in a browser: it acts as a second device.
// Data is saved to server/server_data.json, so restarts keep it.
import 'dart:convert';
import 'dart:io';

class Row {
  final String id;
  Map<String, dynamic> data;
  int updatedAt;
  bool deleted;
  int seq;
  Row(this.id, this.data, this.updatedAt, this.deleted, this.seq);
}

final store = <String, Map<String, Row>>{};
var seq = 0;
final dataFile = File.fromUri(Platform.script.resolve('server_data.json'));

void load() {
  if (!dataFile.existsSync()) return;
  final json = jsonDecode(dataFile.readAsStringSync()) as Map<String, dynamic>;
  seq = json['seq'] as int;
  (json['store'] as Map<String, dynamic>).forEach((collection, rows) {
    store[collection] = {
      for (final r in (rows as List).cast<Map<String, dynamic>>())
        r['id'] as String: Row(
          r['id'] as String,
          Map<String, dynamic>.from(r['data'] as Map),
          r['updatedAt'] as int,
          r['deleted'] as bool,
          r['seq'] as int,
        ),
    };
  });
}

void save() {
  dataFile.writeAsStringSync(
    jsonEncode({
      'seq': seq,
      'store': store.map(
        (c, rows) => MapEntry(c, [
          for (final r in rows.values)
            {
              'id': r.id,
              'data': r.data,
              'updatedAt': r.updatedAt,
              'deleted': r.deleted,
              'seq': r.seq,
            },
        ]),
      ),
    }),
  );
}

/// Last-write-wins: an older change never overwrites a newer one.
bool write(
  String collection,
  String id,
  Map<String, dynamic> data,
  int updatedAt,
  bool deleted,
) {
  final rows = store.putIfAbsent(collection, () => {});
  final existing = rows[id];
  if (existing != null && existing.updatedAt > updatedAt) return false;
  rows[id] = Row(id, data, updatedAt, deleted, ++seq);
  save();
  return true;
}

void log(String message) {
  final t = DateTime.now().toIso8601String().substring(11, 19);
  stdout.writeln('[$t] $message');
}

Future<void> main(List<String> args) async {
  final port = args.isNotEmpty ? int.parse(args.first) : 8080;
  load();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  log(
    'offline_kit demo server on http://localhost:$port '
    '(${store.values.fold<int>(0, (n, rows) => n + rows.length)} records loaded)',
  );

  await for (final req in server) {
    try {
      await handle(req);
    } catch (e) {
      log('ERROR ${req.method} ${req.uri}: $e');
      req.response.statusCode = 400;
      req.response.write(jsonEncode({'error': '$e'}));
    }
    await req.response.close();
  }
}

Future<void> handle(HttpRequest req) async {
  final path = req.uri.path;
  final res = req.response;

  if (req.method == 'GET' && path == '/sync/pull') {
    final collection = req.uri.queryParameters['collection']!;
    final after = int.tryParse(req.uri.queryParameters['cursor'] ?? '') ?? 0;
    final limit = int.tryParse(req.uri.queryParameters['limit'] ?? '') ?? 500;
    final rows =
        (store[collection]?.values ?? const <Row>[])
            .where((r) => r.seq > after)
            .toList()
          ..sort((a, b) => a.seq.compareTo(b.seq));
    final page = rows.take(limit).toList();
    if (page.isNotEmpty) {
      log('PULL $collection: ${page.length} record(s) after seq $after');
    }
    _json(res, {
      'records': [
        for (final r in page)
          {
            'id': r.id,
            'data': r.data,
            'updatedAt': r.updatedAt,
            'deleted': r.deleted,
          },
      ],
      'cursor': '${page.isEmpty ? after : page.last.seq}',
      'hasMore': rows.length > page.length,
    });
    return;
  }

  if (req.method == 'POST' && path == '/sync/push') {
    final body =
        jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
    final rejected = [];
    for (final c in (body['changes'] as List).cast<Map<String, dynamic>>()) {
      final data = Map<String, dynamic>.from(c['data'] as Map);
      // Example of server-side validation: rejected changes are reported back.
      if (c['deleted'] != true &&
          (data['title'] as String?)?.trim().isEmpty == true) {
        rejected.add({
          'collection': c['collection'],
          'id': c['id'],
          'reason': 'title is empty',
        });
        continue;
      }
      final stored = write(
        c['collection'] as String,
        c['id'] as String,
        data,
        (c['updatedAt'] as num).toInt(),
        c['deleted'] as bool? ?? false,
      );
      log(
        'PUSH ${c['collection']}/${c['id']} '
        '${c['deleted'] == true ? 'DELETED' : jsonEncode(data)}${stored ? '' : '  (ignored: server is newer)'}',
      );
    }
    _json(res, {'rejected': rejected});
    return;
  }

  // ------------------------------------------------ browser "second device"
  if (req.method == 'POST' && path.startsWith('/admin/')) {
    final form = Uri.splitQueryString(await utf8.decodeStream(req));
    final now = DateTime.now().millisecondsSinceEpoch;
    final todos = store['todos'] ?? {};
    switch (path) {
      case '/admin/add':
        final title = form['title']?.trim() ?? '';
        if (title.isNotEmpty) {
          final id = 'web-${now.toRadixString(36)}';
          write(
            'todos',
            id,
            {
              'title': title,
              'done': false,
              'createdAt': DateTime.now().toUtc().toIso8601String(),
            },
            now,
            false,
          );
          log('WEB  added "$title"');
        }
      case '/admin/toggle':
        final r = todos[form['id']];
        if (r != null) {
          write(
            'todos',
            r.id,
            {...r.data, 'done': r.data['done'] != true},
            now,
            false,
          );
          log('WEB  toggled "${r.data['title']}"');
        }
      case '/admin/delete':
        final r = todos[form['id']];
        if (r != null) {
          write('todos', r.id, {}, now, true);
          log('WEB  deleted "${r.data['title']}"');
        }
    }
    res
      ..statusCode = HttpStatus.seeOther
      ..headers.set('Location', '/');
    return;
  }

  if (req.method == 'GET' && path == '/') {
    res.headers.contentType = ContentType.html;
    res.write(_page());
    return;
  }

  res.statusCode = 404;
}

void _json(HttpResponse res, Object body) {
  res.headers.contentType = ContentType.json;
  res.write(jsonEncode(body));
}

String _esc(Object? s) => const HtmlEscape().convert('$s');

String _page() {
  final rows = (store['todos']?.values.toList() ?? [])
    ..sort((a, b) => b.seq.compareTo(a.seq));
  final items = rows.map((r) {
    if (r.deleted) {
      return '<tr class="del"><td colspan="2">deleted</td><td>${_esc(r.id)}</td><td>${r.seq}</td><td></td></tr>';
    }
    return '''
<tr>
  <td><form method="post" action="/admin/toggle"><input type="hidden" name="id" value="${_esc(r.id)}">
    <button class="chk">${r.data['done'] == true ? '☑' : '☐'}</button></form></td>
  <td class="${r.data['done'] == true ? 'done' : ''}">${_esc(r.data['title'])}</td>
  <td class="mono">${_esc(r.id)}</td>
  <td>${r.seq}</td>
  <td><form method="post" action="/admin/delete"><input type="hidden" name="id" value="${_esc(r.id)}">
    <button class="x">✕</button></form></td>
</tr>''';
  }).join();
  return '''<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>offline_kit server</title>
<meta http-equiv="refresh" content="3">
<style>
body{font-family:-apple-system,system-ui,sans-serif;max-width:760px;margin:40px auto;padding:0 16px;color:#1f2937}
h1{font-size:22px}p{color:#6b7280}
table{width:100%;border-collapse:collapse;margin-top:16px}
td{padding:8px;border-bottom:1px solid #e5e7eb}
.mono{font-family:ui-monospace,monospace;font-size:12px;color:#6b7280}
.done{text-decoration:line-through;color:#9ca3af}.del td{color:#d1d5db;font-style:italic}
button{border:0;background:none;font-size:18px;cursor:pointer}.x{color:#ef4444}
input[name=title]{padding:8px;width:60%;font-size:15px}.add{background:#0d9488;color:#fff;border-radius:6px;padding:8px 14px;font-size:15px}
</style></head><body>
<h1>offline_kit demo server — "second device"</h1>
<p>Server state of the <b>todos</b> collection. Refreshes every 3 s. Changes made here reach the phone on its next sync.</p>
<form method="post" action="/admin/add"><input name="title" placeholder="New todo from the browser" autofocus>
<button class="add">Add</button></form>
<table><tr><td></td><td><b>Title</b></td><td><b>id</b></td><td><b>seq</b></td><td></td></tr>$items</table>
</body></html>''';
}
