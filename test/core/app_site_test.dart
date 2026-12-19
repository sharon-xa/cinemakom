import 'dart:convert';
import 'dart:typed_data';

import 'package:cinemakom/core/network/app_site.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _Answer implements HttpClientAdapter {
  _Answer(this.body, {this.status = 200, this.type = 'application/json'});

  final String body;
  final int status;
  final String type;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromBytes(
      utf8.encode(body),
      status,
      headers: {
        'content-type': [type],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  Future<String?> tag(_Answer answer) =>
      AppSite.latestTag(dio: Dio()..httpClientAdapter = answer);

  test('reads the tag, and sends nothing of Cinemana or the user', () async {
    final answer = _Answer('{"tag":"v3.1.0","publishedAt":"2026-12-18"}');
    expect(await tag(answer), 'v3.1.0');
    final request = answer.requests.single;
    expect('${request.uri}', 'https://cinemakom.com/version.json');
    for (final name in ['referer', 'origin', 'cookie']) {
      expect(
        request.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains(name)),
      );
    }
  });

  test('anything else is null, never an error', () async {
    expect(await tag(_Answer('<html>', type: 'text/html')), isNull);
    expect(await tag(_Answer('{"tag":')), isNull);
    expect(await tag(_Answer('{"tag":3}')), isNull);
    expect(await tag(_Answer('[]')), isNull);
    expect(await tag(_Answer('{"tag":"v3.1.0"}', status: 503)), isNull);
  });

  test('each language opens its own page', () {
    expect(
      '${AppSite.androidPage(arabic: false)}',
      'https://cinemakom.com/en/#android',
    );
    expect(
      '${AppSite.androidPage(arabic: true)}',
      'https://cinemakom.com/#android',
    );
    expect(
      '${AppSite.computerPage(arabic: false)}',
      'https://cinemakom.com/en/pc/',
    );
    expect(
      '${AppSite.computerPage(arabic: true)}',
      'https://cinemakom.com/pc/',
    );
  });
}
