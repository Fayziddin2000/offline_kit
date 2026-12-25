import 'package:workmanager/workmanager.dart';

import 'offline_kit.dart';

/// Syncs in the background while the app is closed (Android WorkManager,
/// iOS BGTaskScheduler) through the workmanager plugin.
///
/// ```dart
/// @pragma('vm:entry-point')
/// void callbackDispatcher() {
///   Workmanager().executeTask((task, _) => OfflineKitBackground.handleTask(
///         task,
///         open: () => OfflineKit.open(
///           adapter: RestSyncAdapter(baseUri: Uri.parse('https://api.example.com')),
///           syncCollections: {'todos'},
///           autoSync: false,
///         ),
///       ));
/// }
///
/// void main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   await OfflineKitBackground.initialize(callbackDispatcher);
///   await OfflineKitBackground.schedulePeriodicSync();
///   runApp(const MyApp());
/// }
/// ```
///
/// iOS needs extra Xcode setup, see the workmanager README.
abstract final class OfflineKitBackground {
  /// Unique name of the periodic background sync task.
  static const taskName = 'offline_kit.sync';

  /// Initializes workmanager with your top-level [callbackDispatcher].
  /// Call once in `main()` before scheduling.
  static Future<void> initialize(Function callbackDispatcher) =>
      Workmanager().initialize(callbackDispatcher);

  /// Android runs periodic work at most every 15 minutes.
  static Future<void> schedulePeriodicSync({
    Duration frequency = const Duration(minutes: 15),
    bool requireUnmeteredNetwork = false,
  }) => Workmanager().registerPeriodicTask(
    taskName,
    taskName,
    frequency: frequency,
    constraints: Constraints(
      networkType: requireUnmeteredNetwork
          ? NetworkType.unmetered
          : NetworkType.connected,
    ),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
  );

  /// Stops the periodic background sync.
  static Future<void> cancel() => Workmanager().cancelByUniqueName(taskName);

  /// Call from your workmanager callback. Opens the kit, syncs, closes it.
  /// Returns false on failure so the platform retries the task later.
  static Future<bool> handleTask(
    String task, {
    required Future<OfflineKit> Function() open,
  }) async {
    if (task != taskName) return true;
    final kit = await open();
    try {
      return (await kit.sync()).isSuccess;
    } finally {
      await kit.close();
    }
  }
}
