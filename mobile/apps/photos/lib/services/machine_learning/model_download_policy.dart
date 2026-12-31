import 'package:connectivity_plus/connectivity_plus.dart';

/// Unknown connections and VPN-only reports never authorize a large download.
/// Cached models do not need a connection and are handled before this check.
bool permitsModelDownload(
  List<ConnectivityResult> connections, {
  required bool allowMobileData,
}) =>
    connections.contains(ConnectivityResult.wifi) ||
    connections.contains(ConnectivityResult.ethernet) ||
    (allowMobileData && connections.contains(ConnectivityResult.mobile));
