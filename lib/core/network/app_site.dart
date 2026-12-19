import 'package:dio/dio.dart';

/// Cinemakom's own website (github.com/sharon-xa/cinemakom-website): the
/// latest version, and the pages that offer it. Not Cinemana's, so its
/// requests never carry `ApiClient.defaultHeaders`, and nothing about the
/// user or the device goes with them.
abstract final class AppSite {
  static const host = 'cinemakom.com';

  /// `{"tag": "v3.0.2", …}`: the release the website offers.
  static const versionUrl = 'https://$host/version.json';

  /// What people type on a TV.
  static const tvAddress = '$host/tv';

  /// The page with the Android file, in the app's language.
  static Uri androidPage({required bool arabic}) =>
      Uri.parse('https://$host/${arabic ? '' : 'en/'}#android');

  /// The page with the Windows installer and the Linux command.
  static Uri computerPage({required bool arabic}) =>
      Uri.parse('https://$host/${arabic ? '' : 'en/'}pc/');

  static const _limit = Duration(seconds: 10);

  /// The latest release's tag ("v3.0.2"), or `null` when it can't be read.
  /// Never throws.
  static Future<String?> latestTag({Dio? dio}) async {
    final client =
        dio ??
        Dio(
          BaseOptions(
            connectTimeout: _limit,
            sendTimeout: _limit,
            receiveTimeout: _limit,
            headers: const {'User-Agent': 'Cinemakom'},
          ),
        );
    try {
      final answer = await client.get<Object?>(versionUrl);
      return switch (answer.data) {
        {'tag': final String tag} => tag,
        _ => null,
      };
    } on Object {
      return null;
    } finally {
      if (dio == null) client.close();
    }
  }
}
