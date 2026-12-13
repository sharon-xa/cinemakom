import 'dart:async';
import 'dart:io';

import 'package:cinemakom/core/downloads/connectivity_monitor.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Desktop's network watch (docs/DOWNLOADS.md §13.23, fault 3): a default
/// route means online. The tables are the real ones of this PC and the
/// laptop (2026-12-10).
void main() {
  const header =
      'Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n';
  const wifi =
      '${header}wlp0s20f3\t00000000\t0100A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\n'
      'wlp0s20f3\t0000A8C0\t00000000\t0001\t0\t0\t600\t00FFFFFF\t0\t0\t0\n';
  const cableAndDocker =
      '${header}enp8s0\t00000000\t0100A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0\n'
      'docker0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n';
  const dockerOnly =
      '${header}docker0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n';
  // IPv6's built-in unreachable default, on lo (flags 0x00200200: reject).
  const v6Unreachable =
      '00000000000000000000000000000000 00 00000000000000000000000000000000 00 '
      '00000000000000000000000000000000 ffffffff 00000001 00000000 00200200       lo\n';
  const v6Default =
      '00000000000000000000000000000000 00 00000000000000000000000000000000 00 '
      'fe800000000000000000000000000001 00000400 00000001 00000000 00450003 wlp0s20f3\n';

  group('defaultRoute', () {
    test('Wi-Fi or a cable with a gateway is online', () {
      expect(defaultRoute(wifi, v6Unreachable), isNotNull);
      expect(defaultRoute(cableAndDocker, v6Unreachable), isNotNull);
    });

    test('Wi-Fi off: only the header (or a local bridge) is offline', () {
      expect(defaultRoute(header, v6Unreachable), isNull);
      expect(defaultRoute(dockerOnly, v6Unreachable), isNull);
      expect(defaultRoute('', ''), isNull);
    });

    test('an IPv6 default route on a real interface is online', () {
      expect(defaultRoute(header, v6Unreachable + v6Default), isNotNull);
    });
  });

  group('which network it is', () {
    const otherWifi =
        '${header}wlp0s20f3\t00000000\t012BA8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\n';

    test('another gateway is another network', () {
      expect(defaultRoute(wifi, ''), 'wlp0s20f3 0100A8C0');
      expect(defaultRoute(otherWifi, ''), isNot(defaultRoute(wifi, '')));
    });

    test('the lowest metric wins, whatever the order', () {
      final both =
          header +
          wifi.substring(header.length) +
          cableAndDocker.substring(header.length);
      expect(defaultRoute(both, ''), 'enp8s0 0100A8C0');
    });
  });

  // The real tables of the machine it runs on, against Windows' own words.
  // With the cable out the default route stays, on an interface that is down
  // (docs/DOWNLOADS.md §13.54).
  test('Windows: the routes and interfaces are read right', () async {
    Future<List<String>> ask(String command) async {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        command,
      ]);
      return [
        for (final line in '${r.stdout}'.split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
      ];
    }

    final routes = await ask(
      r"Get-NetRoute | ? { $_.DestinationPrefix -in '0.0.0.0/0','::/0' } | "
      '% ifIndex | Sort-Object -Unique',
    );
    expect(windowsDefaultRoutes(), {for (final i in routes) int.parse(i)});

    final adapters = await ask(
      r'Get-NetAdapter | % { "$($_.ifIndex) $($_.ifOperStatus)" }',
    );
    expect(adapters, isNotEmpty);
    for (final line in adapters) {
      final [index, status] = line.split(' ');
      expect(
        windowsInterfaceIsUp(int.parse(index)),
        status == 'Up',
        reason: line,
      );
    }
    expect(windowsInterfaceIsUp(1), isFalse, reason: 'the loopback');
    expect(windowsInterfaceIsUp(987654), isFalse, reason: 'no such interface');
  }, skip: !Platform.isWindows);

  test('Windows: online says which interface, offline none', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final network = await PlatformConnectivityMonitor().networks.first;
    expect(network.online, windowsDefaultRoutes().any(windowsInterfaceIsUp));
    if (network.online) {
      expect(windowsInterfaceIsUp(int.parse('${network.id}')), isTrue);
    } else {
      expect(network.id, isNull);
    }
  }, skip: !Platform.isWindows);

  group('the desktop poller', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.linux);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('answers at once, then each change only', () {
      fakeAsync((async) {
        var route = true;
        final seen = <bool>[];
        final monitor = PlatformConnectivityMonitor(
          route: () => route ? 'wlan0' : null,
        );
        final sub = monitor.onChanged.listen(seen.add);
        async.flushMicrotasks();
        expect(seen, [true]);
        async.elapse(const Duration(seconds: 10));
        expect(seen, [true]);
        route = false;
        async.elapse(const Duration(seconds: 2));
        expect(seen, [true, false]);
        async.elapse(const Duration(minutes: 20));
        expect(seen, [true, false]);
        route = true;
        async.elapse(const Duration(seconds: 2));
        expect(seen, [true, false, true]);
        unawaited(sub.cancel());
        async.elapse(const Duration(seconds: 10));
        expect(async.periodicTimerCount, 0);
      });
    });

    test('two listeners share one watch, and both hear each network', () {
      fakeAsync((async) {
        var route = 'wifi';
        final monitor = PlatformConnectivityMonitor(route: () => route);
        final online = <bool>[];
        final networks = <Object?>[];
        final a = monitor.onChanged.listen(online.add);
        async.elapse(const Duration(seconds: 5));
        // Later, and still told at once
        final b = monitor.networks.listen((n) => networks.add(n.id));
        async.flushMicrotasks();
        expect(networks, ['wifi']);
        expect(async.periodicTimerCount, 1);
        // Both online: nothing for the downloads, a change for the rest
        route = 'hotspot';
        async.elapse(const Duration(seconds: 2));
        expect(online, [true]);
        expect(networks, ['wifi', 'hotspot']);
        unawaited(a.cancel());
        expect(async.periodicTimerCount, 1);
        unawaited(b.cancel());
        async.flushMicrotasks();
        expect(async.periodicTimerCount, 0);
      });
    });

    test('a table it cannot read never stops downloads', () {
      fakeAsync((async) {
        final seen = <bool>[];
        PlatformConnectivityMonitor(
          route: () => throw const FormatException('no'),
        ).onChanged.listen(seen.add);
        async.elapse(const Duration(seconds: 5));
        expect(seen, [true]);
      });
    });
  });
}
