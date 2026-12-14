import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/data/models/service_status.dart';
import 'package:cinemakom/data/repositories/status_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

typedef F = FakeApiClient;

void main() {
  test('reads the status page', () async {
    final api = F([F.fixtureAt(ApiEndpoints.statusUrl, 'service_status')]);
    expect(
      await StatusRepository(api).cinemanaHealth(),
      isNot(ServiceHealth.unknown),
    );
  });

  test("never throws: a page that can't be read is unknown, and no internet "
      "when its name isn't found", () async {
    final api = F([F.path(ApiEndpoints.statusUrl, offline)]);
    Future<ServiceHealth> health({required bool found}) =>
        StatusRepository(api, lookup: (_) async => found).cinemanaHealth();
    expect(await health(found: true), ServiceHealth.unknown);
    expect(await health(found: false), ServiceHealth.noInternet);
  });
}
