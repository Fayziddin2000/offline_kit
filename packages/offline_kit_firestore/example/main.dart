// ignore_for_file: avoid_print
// Minimal example: sync a 'todos' collection with Cloud Firestore.
// Initialize Firebase and sign the user in before opening the kit.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:offline_kit/offline_kit.dart';
import 'package:offline_kit_firestore/offline_kit_firestore.dart';

Future<void> openKit(String uid) async {
  final kit = await OfflineKit.open(
    adapter: FirestoreSyncAdapter(
      FirebaseFirestore.instance,
      collectionRef: (db, name) =>
          db.collection('users').doc(uid).collection(name),
    ),
    syncCollections: {'todos'},
  );

  final todos = kit.collection('todos');
  await todos.add({'title': 'Works offline', 'done': false});
  todos.watchAll().listen((docs) => print('${docs.length} todos'));
}
