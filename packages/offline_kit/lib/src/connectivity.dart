import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

/// Tells offline_kit when the device has a network.
abstract interface class ConnectivityMonitor {
  /// Whether the device currently has a network connection.
  Future<bool> isOnline();

  /// Emits `true` or `false` whenever the network state changes.
  Stream<bool> get onlineChanges;
}

/// Default monitor based on connectivity_plus.
///
/// "Online" only means a network interface is up; the internet may still be
/// unreachable. offline_kit handles that by retrying failed syncs with backoff.
class ConnectivityPlusMonitor implements ConnectivityMonitor {
  final Connectivity _connectivity;

  /// Creates a monitor; pass [connectivity] to use a custom instance.
  ConnectivityPlusMonitor([Connectivity? connectivity])
    : _connectivity = connectivity ?? Connectivity();

  static bool _online(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  @override
  Future<bool> isOnline() async =>
      _online(await _connectivity.checkConnectivity());

  @override
  Stream<bool> get onlineChanges =>
      _connectivity.onConnectivityChanged.map(_online).distinct();
}

/// Always online. For tests and background tasks.
class AlwaysOnlineMonitor implements ConnectivityMonitor {
  /// Creates a monitor that always reports the device as online.
  const AlwaysOnlineMonitor();

  @override
  Future<bool> isOnline() async => true;

  @override
  Stream<bool> get onlineChanges => const Stream.empty();
}
