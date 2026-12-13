import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/reachability.dart' show SystemNetwork;
import '../platform/platform_info.dart';

/// Reports whether the device currently has a usable network connection
/// (docs/DOWNLOADS.md §5.5). Wrapped behind an overridable provider so widget
/// and unit tests never hang on an unmocked platform channel.
abstract interface class ConnectivityMonitor {
  /// Emits `true` when online and `false` when offline.
  Stream<bool> get onChanged;

  /// The same, with which network it is, so going from one to another shows
  /// (Wi-Fi to mobile data; docs/OFFLINE.md §4.3). The first one at once.
  Stream<SystemNetwork> get networks;
}

class PlatformConnectivityMonitor implements ConnectivityMonitor {
  PlatformConnectivityMonitor({
    this.pollEvery = const Duration(seconds: 2),
    String? Function()? route,
  }) : _route = route ?? _systemRoute;

  static const _channel = EventChannel(
    'io.github.sharon_xa.cinemakom/connectivity',
  );

  /// How often desktop looks at its routes.
  final Duration pollEvery;

  /// The way out of this computer, `null` when there is none.
  final String? Function() _route;

  /// Every listener shares one watch: Android's channel has one handler, so
  /// a second subscription would silence the first.
  final _listeners = <MultiStreamController<SystemNetwork>>{};
  StreamSubscription<SystemNetwork>? _watch;
  SystemNetwork? _last;

  @override
  Stream<bool> get onChanged => networks.map((n) => n.online).distinct();

  @override
  Stream<SystemNetwork> get networks => Stream.multi((listener) {
    if (_last case final last?) listener.add(last);
    _listeners.add(listener);
    _watch ??= _open().listen((network) {
      if (network == _last) return;
      _last = network;
      for (final l in [..._listeners]) {
        l.add(network);
      }
    }, onError: (Object _) {});
    listener.onCancel = () {
      _listeners.remove(listener);
      if (_listeners.isNotEmpty) return null;
      final watch = _watch;
      _watch = null;
      _last = null;
      return watch?.cancel();
    };
  });

  Stream<SystemNetwork> _open() {
    if (isAndroid) {
      return _channel
          .receiveBroadcastStream()
          .where((event) => event is Map && event['online'] is bool)
          .map(
            (event) => SystemNetwork(
              online: (event as Map)['online'] as bool,
              id: event['network'] as Object?,
            ),
          );
    }
    if (!isLinux && !isWindows) return const Stream.empty();
    return _poll();
  }

  /// Desktop has no network callback, so it asks the system every
  /// [pollEvery] whether there is a way out: a default route, on
  /// Windows through an interface that is up. Wi-Fi off or the cable out takes
  /// it away. Without this, nothing on desktop noticed a lost network: the
  /// row kept its last speed and the ranges' own retries (2 s to 512 s
  /// apart) left a download idle for minutes after the network came back
  /// (docs/DOWNLOADS.md §13.23, fault 3). It reads a table and sends nothing.
  Stream<SystemNetwork> _poll() {
    Timer? timer;
    late final StreamController<SystemNetwork> out;
    void look() {
      SystemNetwork network;
      try {
        final route = _route();
        network = SystemNetwork(online: route != null, id: route);
      } on Object {
        // When in doubt, never stop a download.
        network = const SystemNetwork(online: true);
      }
      if (!out.isClosed) out.add(network);
    }

    out = StreamController<SystemNetwork>(
      onListen: () {
        look();
        timer = Timer.periodic(pollEvery, (_) => look());
      },
      onCancel: () {
        timer?.cancel();
        return out.close();
      },
    );
    return out.stream;
  }
}

String? _systemRoute() {
  if (isLinux) {
    return defaultRoute(
      _read('/proc/net/route'),
      _read('/proc/net/ipv6_route'),
    );
  }
  if (isWindows) return _windowsRoute();
  return '';
}

String _read(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    return '';
  }
}

/// The default route in Linux's routing tables ([ipv4], `/proc/net/route`;
/// [ipv6], `/proc/net/ipv6_route`) that is up and leads somewhere: not the
/// loopback, and not IPv6's built-in "unreachable" default on `lo`. Its
/// interface and gateway, IPv4's lowest metric first; `null` without one.
String? defaultRoute(String ipv4, String ipv6) {
  const rtfUp = 0x1, rtfReject = 0x200;
  String? best;
  var bestMetric = 0;
  for (final line in ipv4.split('\n').skip(1)) {
    final f = line.trim().split(RegExp(r'\s+'));
    if (f.length < 8 || f[0] == 'lo') continue;
    final flags = int.tryParse(f[3], radix: 16) ?? 0;
    if (f[1] == '00000000' &&
        f[7] == '00000000' &&
        flags & rtfUp != 0 &&
        flags & rtfReject == 0) {
      final metric = int.tryParse(f[6]) ?? 0;
      if (best != null && metric >= bestMetric) continue;
      best = '${f[0]} ${f[2]}';
      bestMetric = metric;
    }
  }
  if (best != null) return best;
  for (final line in ipv6.split('\n')) {
    final f = line.trim().split(RegExp(r'\s+'));
    if (f.length < 10 || f[9] == 'lo') continue;
    final flags = int.tryParse(f[8], radix: 16) ?? 0;
    if (f[1] == '00' &&
        RegExp(r'^0+$').hasMatch(f[0]) &&
        flags & rtfUp != 0 &&
        flags & rtfReject == 0) {
      return '${f[9]} ${f[4]}';
    }
  }
  return null;
}

/// Windows: the interface the way out leads through, `null` when no default
/// route has an interface that is up.
///
/// The route alone says nothing: with the cable out Windows may keep it, on
/// an interface that is down, and `GetBestInterface` still succeeds (found on
/// the owner's PC, docs/DOWNLOADS.md §13.54). It only says which one
/// Windows uses when several are up (cable and Wi-Fi, a VPN), so going from
/// one to another shows. Reads local tables; nothing is sent.
String? _windowsRoute() {
  final up = windowsDefaultRoutes().where(windowsInterfaceIsUp).toList()
    ..sort();
  if (up.isEmpty) return null;
  final best = _windowsBestInterface();
  return '${best != null && windowsInterfaceIsUp(best) ? best : up.first}';
}

final _iphlpapi = DynamicLibrary.open('iphlpapi.dll');

final _getIpForwardTable2 = _iphlpapi
    .lookupFunction<
      Uint32 Function(Uint16 family, Pointer<Pointer<Uint8>> table),
      int Function(int family, Pointer<Pointer<Uint8>> table)
    >('GetIpForwardTable2');
final _freeMibTable = _iphlpapi
    .lookupFunction<
      Void Function(Pointer<Uint8> table),
      void Function(Pointer<Uint8> table)
    >('FreeMibTable');
final _getIfEntry2 = _iphlpapi
    .lookupFunction<
      Uint32 Function(Pointer<Uint8> row),
      int Function(Pointer<Uint8> row)
    >('GetIfEntry2');

final _getBestInterface = _iphlpapi
    .lookupFunction<
      Uint32 Function(Uint32 dest, Pointer<Uint32> index),
      int Function(int dest, Pointer<Uint32> index)
    >('GetBestInterface');

/// The interface the routing table sends a public address to (8.8.8.8, looked
/// up locally), up or not; `null` without one.
int? _windowsBestInterface() {
  final index = calloc<Uint32>();
  try {
    return _getBestInterface(0x08080808, index) == 0 ? index.value : null;
  } finally {
    calloc.free(index);
  }
}

/// The interfaces (by index) of Windows' default routes, IPv4 and IPv6.
///
/// `MIB_IPFORWARD_TABLE2` is a count, then (from byte 8) rows of 104 bytes:
/// the interface's index at 8, the destination's prefix length at 40.
@visibleForTesting
Set<int> windowsDefaultRoutes() {
  const firstRow = 8, rowSize = 104, indexAt = 8, prefixLengthAt = 40;
  final out = calloc<Pointer<Uint8>>();
  try {
    final error = _getIpForwardTable2(0, out); // 0: both families
    if (error != 0) throw OSError('GetIpForwardTable2', error);
    final table = out.value;
    try {
      return {
        for (var i = 0; i < table.cast<Uint32>().value; i++)
          if (table + firstRow + i * rowSize case final row
              when (row + prefixLengthAt).value == 0)
            (row + indexAt).cast<Uint32>().value,
      };
    } finally {
      _freeMibTable(table);
    }
  } finally {
    calloc.free(out);
  }
}

/// Whether the Windows interface with this [index] is up, and isn't the
/// loopback.
///
/// `MIB_IF_ROW2` (1352 bytes) is asked for by its index at 8, and answers its
/// type at 1128 and its `OperStatus` at 1156.
@visibleForTesting
bool windowsInterfaceIsUp(int index) {
  const size = 1352, indexAt = 8, typeAt = 1128, operStatusAt = 1156;
  const loopback = 24, up = 1;
  final row = calloc<Uint8>(size);
  try {
    (row + indexAt).cast<Uint32>().value = index;
    if (_getIfEntry2(row) != 0) return false; // gone since the routes were read
    return (row + typeAt).cast<Uint32>().value != loopback &&
        (row + operStatusAt).cast<Uint32>().value == up;
  } finally {
    calloc.free(row);
  }
}

/// Always-online stub used in tests unless overridden.
class AlwaysOnlineConnectivity implements ConnectivityMonitor {
  const AlwaysOnlineConnectivity();

  @override
  Stream<bool> get onChanged => const Stream.empty();

  @override
  Stream<SystemNetwork> get networks => const Stream.empty();
}

final connectivityMonitorProvider = Provider<ConnectivityMonitor>(
  (ref) => PlatformConnectivityMonitor(),
);
