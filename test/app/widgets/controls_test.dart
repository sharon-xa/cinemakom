// With the app's real fonts: the test font is as wide at every weight.

import 'dart:convert';

import 'package:cinemakom/app/theme/marquee_colors.dart';
import 'package:cinemakom/app/widgets/controls.dart';
import 'package:cinemakom/app/widgets/pressable.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/app_harness.dart';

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

  // The Library's tabs changed size with every tap (the owner, 2026-12-12).
  for (final (language, label) in [
    ('en', 'Continue watching'),
    ('ar', 'متابعة المشاهدة'),
  ]) {
    testWidgets('selecting never resizes a segment or a chip ($language)', (
      tester,
    ) async {
      await pumpApp(
        tester,
        store: MemoryPreferenceStore({PreferenceKeys.language: language}),
      );
      final context = tester.element(find.byType(Scaffold).last);
      var selected = true;
      late StateSetter update;
      showDialog<void>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Segmented(
                    segments: [(true, label), (false, '$label 2')],
                    selected: selected,
                    onChanged: (_) {},
                  ),
                  FilterPill(label: label, selected: selected, onTap: () {}),
                ],
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      List<Size> sizes() => [
        for (final e in find.text(label).evaluate()) e.size!,
        tester.getSize(find.text('$label 2')),
        tester.getSize(find.byType(Segmented<bool>)),
        tester.getSize(find.byType(FilterPill).last),
      ];
      final before = sizes();
      update(() => selected = false);
      await tester.pumpAndSettle();
      expect(sizes(), before);
    });
  }

  // The owner, 2026-12-12: across a phone, a limit on a tablet, small on
  // desktop.
  group("the Library's tabs", () {
    Future<(Rect, Size, Size)> library(
      WidgetTester tester, {
      required double width,
      String language = 'en',
    }) async {
      await pumpApp(
        tester,
        width: width,
        store: MemoryPreferenceStore({PreferenceKeys.language: language}),
      );
      await tapTab(tester, language == 'ar' ? 'مكتبتي' : 'Library');
      await tester.pumpAndSettle();
      final control = find.byWidgetPredicate((w) => w is Segmented);
      final segments = find.descendant(
        of: control,
        matching: find.byType(Pressable),
      );
      expect(segments, findsNWidgets(2));
      return (
        tester.getRect(control),
        tester.getSize(segments.first),
        tester.getSize(segments.last),
      );
    }

    for (final language in ['en', 'ar']) {
      testWidgets('span a phone in equal halves ($language)', (tester) async {
        final (control, a, b) = await library(
          tester,
          width: 360,
          language: language,
        );
        expect(control.left, MarqueeSpace.xl);
        expect(control.right, 360 - MarqueeSpace.xl);
        expect(a, b);
      });

      testWidgets('stay on the screen at 2× text ($language)', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final (control, a, b) = await library(
          tester,
          width: 360,
          language: language,
        );
        expect(control.width, 360 - 2 * MarqueeSpace.xl);
        expect(control.height, 40);
        for (final text in tester.widgetList<RichText>(
          find.descendant(
            of: find.byWidgetPredicate((w) => w is Segmented),
            matching: find.byType(RichText),
          ),
        )) {
          final label = tester.renderObject<RenderParagraph>(
            find.byWidget(text),
          );
          expect(
            label.getMaxIntrinsicWidth(40),
            lessThanOrEqualTo(label.size.width),
          );
        }
        expect(a, b);
      });
    }

    testWidgets('take at most 400 on a tablet', (tester) async {
      final (_, a, b) = await library(tester, width: 1000);
      expect(a, b);
      expect(a.width + b.width + 8, 400);
    });

    testWidgets(
      'are as small as their labels on desktop',
      (tester) async {
        final (_, a, b) = await library(tester, width: 1000);
        expect(a.width, greaterThan(b.width));
        expect(a.width + b.width, lessThan(300));
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.linux,
        TargetPlatform.windows,
      }),
    );
  });
}
