// ignore_for_file: avoid_print
// Minimal example: sync a 'todos' collection with Supabase.
// Run sql/setup.sql in your project first, and sign the user in before
// opening the kit.
import 'package:offline_kit/offline_kit.dart';
import 'package:offline_kit_supabase/offline_kit_supabase.dart';
import 'package:supabase/supabase.dart';

Future<void> main() async {
  final client = SupabaseClient(
    'https://YOUR-PROJECT.supabase.co',
    'YOUR-ANON-KEY',
  );
  await client.auth.signInWithPassword(
    email: 'user@example.com',
    password: 'secret',
  );

  final kit = await OfflineKit.open(
    adapter: SupabaseSyncAdapter(client),
    syncCollections: {'todos'},
  );

  final todos = kit.collection('todos');
  await todos.add({'title': 'Works offline', 'done': false});

  final report = await kit.sync();
  print(report); // SyncReport(pulled: ..., pushed: 1, ...)

  await kit.close();
}
