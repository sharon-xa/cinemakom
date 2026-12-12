// Continue cards with the app's real fonts: an Arabic line is taller than
// its style says, which the test font doesn't show (a card overflowed at 2×
// text, 2026-12-12).

import 'dart:convert';

import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/watch_progress.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/features/library/widgets/continue_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/app_harness.dart';

void main() {
  setUpAll(() async {
    final manifest = await rootBundle.loadString('FontManifest.json');
    for (final family in json.decode(manifest) as List) {
      final loader = FontLoader(family['family'] as String);
      for (final font in family['fonts'] as List) {
        loader.addFont(rootBundle.load(font['asset'] as String));
      }
      await loader.load();
    }
  });

  const long = LocalizedText(
    en: 'The Lord of the Rings: The Fellowship of the Ring',
    ar: 'سيد الخواتم: رفقة الخاتم، النسخة الممتدة الكاملة',
  );
  WatchProgress left40(String id, {String? series}) => WatchProgress(
    videoId: id,
    seriesId: series,
    season: series == null ? null : 2,
    episode: series == null ? null : 5,
    position: const Duration(minutes: 60),
    duration: const Duration(minutes: 100),
    updatedAt: DateTime(2026, 11, 19),
    title: long,
    kind: series == null ? VideoKind.movies : VideoKind.series,
  );

  for (final language in ['en', 'ar']) {
    for (final scale in [1.0, 1.3, 1.5, 2.0]) {
      testWidgets('fit at $scale× text ($language)', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpApp(
          tester,
          width: 360,
          store: MemoryPreferenceStore({PreferenceKeys.language: language}),
          library: MemoryLibraryRepository([
            left40('m'),
            left40('e', series: 's'),
          ]),
        );
        await tester.ensureVisible(find.byType(ContinueCard).first);
        await tester.pumpAndSettle();
        await tester.tap(findTab(language == 'en' ? 'Library' : 'مكتبتي'));
        await tester.pumpAndSettle();
        expect(find.byType(ContinueCard), findsNWidgets(2));
      });
    }
  }
}
