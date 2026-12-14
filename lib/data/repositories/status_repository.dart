import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_endpoints.dart';
import '../../core/network/api_exception.dart';
import '../../core/network/api_providers.dart';
import '../models/service_status.dart';
import '../parsers/status_parser.dart';

final statusRepositoryProvider = Provider<StatusRepository>(
  (ref) => StatusRepository(
    ref.watch(apiClientProvider).ungated,
    lookup: ref.watch(hostLookupProvider),
  ),
);

/// Whether the system finds an address for a host's name.
typedef HostLookup = Future<bool> Function(String host);

final hostLookupProvider = Provider<HostLookup>((ref) => lookUpHost);

Future<bool> lookUpHost(String host) async {
  try {
    return (await InternetAddress.lookup(host)).isNotEmpty;
  } on Object {
    return false;
  }
}

/// Cinemana's health from Shabakaty's public status page. Call it only after
/// API requests fail, to pick the error message.
class StatusRepository {
  StatusRepository(this._api, {this._lookup = lookUpHost});

  final ApiClient _api;
  final HostLookup _lookup;

  /// How long the page may take: it only picks the words of an error that
  /// is already on screen.
  static const limit = Duration(seconds: 5);

  /// Never throws. When the page can't be read in [limit], its name is looked
  /// up: without an answer either, it's [ServiceHealth.noInternet]. One
  /// request alone isn't enough to say that: on the phone it took over 10 s
  /// once, just after the switch to mobile data that worked (2026-12-14).
  Future<ServiceHealth> cinemanaHealth() async {
    try {
      return parseCinemanaHealth(
        await _api.fetch(ApiEndpoints.serviceStatus()).timeout(limit),
      );
    } on ApiException {
      return _unread();
    } on TimeoutException {
      return _unread();
    }
  }

  Future<ServiceHealth> _unread() async {
    final found = await _lookup(Uri.parse(ApiEndpoints.statusUrl).host)
        .timeout(limit, onTimeout: () => false);
    return found ? ServiceHealth.unknown : ServiceHealth.noInternet;
  }
}
