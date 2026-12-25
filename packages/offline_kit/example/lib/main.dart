import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:offline_kit/offline_kit.dart';
import 'package:path_provider/path_provider.dart';

late final OfflineKit kit;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Encrypted with a random key kept in the Android Keystore (default).
  // Syncs 'todos' with the demo server (server/sync_server.dart). With
  // `adb reverse tcp:8080 tcp:8080` the phone's localhost reaches this Mac.
  kit = await OfflineKit.open(
    name: 'example',
    adapter: RestSyncAdapter(baseUri: Uri.parse('http://localhost:8080')),
    syncCollections: {'todos'},
    syncInterval: const Duration(seconds: 5), // short, for the demo
    writeDebounce: const Duration(milliseconds: 500),
  );
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'offline_kit example',
    theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
    home: const TodoPage(),
  );
}

class TodoPage extends StatefulWidget {
  const TodoPage({super.key});

  @override
  State<TodoPage> createState() => _TodoPageState();
}

class _TodoPageState extends State<TodoPage> {
  final todos = kit.collection('todos');
  final input = TextEditingController();
  bool showDone = true;

  OfflineQuery get query {
    var q = todos.query().orderBy('createdAt', descending: true);
    if (!showDone) q = q.where('done', isEqualTo: false);
    return q;
  }

  Future<void> add() async {
    final text = input.text.trim();
    if (text.isEmpty) return;
    input.clear();
    await todos.add({
      'title': text,
      'done': false,
      'createdAt': DateTime.now(),
    });
  }

  /// Reads the raw database files and checks that no todo title is visible.
  Future<void> checkEncryption() async {
    final titles = (await todos.getAll())
        .map((d) => d['title'] as String)
        .toList();
    final dir = await getApplicationSupportDirectory();
    final bytes = <int>[];
    for (final f in dir.listSync().whereType<File>()) {
      if (f.path.contains('example.sqlite')) {
        bytes.addAll(await f.readAsBytes());
      }
    }
    final raw = latin1.decode(bytes);
    final leaked = titles.where(raw.contains).toList();
    final header = raw.startsWith('SQLite format 3');
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(
          leaked.isEmpty && !header ? 'Encrypted ✅' : 'NOT encrypted ❌',
        ),
        content: Text(
          'Database files: ${bytes.length} bytes\n'
          'Plain SQLite header: ${header ? 'yes' : 'no'}\n'
          'Todo titles found in the file: ${leaked.length} of ${titles.length}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: StreamBuilder<int>(
          stream: query.watchCount(),
          builder: (_, s) => Text('Todos (${s.data ?? 0})'),
        ),
        actions: [
          IconButton(
            tooltip: 'Check encryption',
            icon: const Icon(Icons.lock_outline),
            onPressed: checkEncryption,
          ),
          IconButton(
            tooltip: showDone ? 'Hide done' : 'Show done',
            icon: Icon(showDone ? Icons.visibility : Icons.visibility_off),
            onPressed: () => setState(() => showDone = !showDone),
          ),
        ],
      ),
      body: Column(
        children: [
          const SyncBar(),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: input,
                    decoration: const InputDecoration(
                      hintText: 'New todo',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => add(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: add, child: const Text('Add')),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder<List<OfflineDocument>>(
              stream: query.watch(),
              builder: (context, snapshot) {
                final docs = snapshot.data ?? const [];
                if (docs.isEmpty) {
                  return RefreshIndicator(
                    onRefresh: kit.sync,
                    child: ListView(
                      children: const [
                        SizedBox(height: 120),
                        Center(child: Text('No todos yet')),
                      ],
                    ),
                  );
                }
                return RefreshIndicator(
                  onRefresh: kit.sync,
                  child: ListView.builder(
                    itemCount: docs.length,
                    itemBuilder: (_, i) {
                      final doc = docs[i];
                      return Dismissible(
                        key: ValueKey(doc.id),
                        onDismissed: (_) => todos.delete(doc.id),
                        background: Container(color: Colors.red.shade100),
                        child: CheckboxListTile(
                          value: doc['done'] as bool,
                          title: Text(doc['title'] as String),
                          subtitle: doc.hasSyncError
                              ? Text(
                                  'Rejected: ${doc.syncError}',
                                  style: const TextStyle(color: Colors.red),
                                )
                              : null,
                          secondary: Icon(
                            doc.hasSyncError
                                ? Icons.error_outline
                                : doc.isPending
                                ? Icons.cloud_upload_outlined
                                : Icons.cloud_done_outlined,
                            color: doc.hasSyncError
                                ? Colors.red
                                : doc.isPending
                                ? Colors.orange
                                : Colors.teal,
                          ),
                          onChanged: (v) => todos.update(doc.id, {'done': v}),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Shows the sync phase, the number of unsynced changes and a sync button.
class SyncBar extends StatelessWidget {
  const SyncBar({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<SyncState>(
      stream: kit.syncStates,
      initialData: kit.syncState,
      builder: (context, stateSnap) {
        final state = stateSnap.data!;
        return StreamBuilder<int>(
          stream: kit.watchPendingCount(),
          builder: (context, pendingSnap) {
            final pending = pendingSnap.data ?? 0;
            final (color, icon, label) = switch (state.phase) {
              SyncPhase.syncing => (Colors.blue, Icons.sync, 'Syncing…'),
              SyncPhase.offline => (Colors.grey, Icons.cloud_off, 'Offline'),
              SyncPhase.error => (
                Colors.red,
                Icons.sync_problem,
                'Server unreachable, retrying',
              ),
              SyncPhase.idle => (Colors.teal, Icons.cloud_done, 'Synced'),
            };
            final last = state.lastSyncedAt;
            return Container(
              color: color.withValues(alpha: 0.1),
              padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
              child: Row(
                children: [
                  Icon(icon, color: color, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      [
                        label,
                        if (pending > 0) '$pending pending',
                        if (last != null && state.phase == SyncPhase.idle)
                          'at ${last.toLocal().toIso8601String().substring(11, 19)}',
                      ].join(' · '),
                      style: TextStyle(color: color),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Sync now',
                    icon: Icon(Icons.refresh, color: color),
                    onPressed: kit.sync,
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
