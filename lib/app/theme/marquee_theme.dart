import 'package:material_ui/material_ui.dart';

import '../../core/platform/platform_info.dart';
import 'marquee_colors.dart';
import 'marquee_text.dart';

/// Picks a value by the button's state: disabled, then pressed, hovered,
/// and [normal] (docs/DESKTOP.md §4).
WidgetStateProperty<T> _byState<T>({
  required T normal,
  T? hovered,
  T? pressed,
  T? disabled,
}) => WidgetStateProperty.resolveWith((states) {
  if (states.contains(WidgetState.disabled)) return disabled ?? normal;
  if (states.contains(WidgetState.pressed)) return pressed ?? hovered ?? normal;
  if (states.contains(WidgetState.hovered)) return hovered ?? normal;
  return normal;
});

/// A 2 px ring outside the button's shape while the keyboard focuses it,
/// else [normal] (docs/DESKTOP.md §4).
WidgetStateProperty<BorderSide?> _sideByState({
  required Color ring,
  BorderSide? normal,
  BorderSide? hovered,
}) => WidgetStateProperty.resolveWith((states) {
  if (states.contains(WidgetState.focused) &&
      !states.contains(WidgetState.disabled)) {
    return BorderSide(
      color: ring,
      width: 2,
      strokeAlign: BorderSide.strokeAlignOutside,
    );
  }
  if (states.contains(WidgetState.hovered)) return hovered ?? normal;
  return normal;
});

extension on ButtonStyle {
  /// This style with [top]'s non-null fields over it.
  ButtonStyle under(ButtonStyle? top) => top?.merge(this) ?? this;
}

const _noOverlay = WidgetStatePropertyAll<Color?>(Colors.transparent);
const _stateAnimation = Duration(milliseconds: 150);

/// The looks of DESIGN.md §5 for a button whose own style sets its colours
/// (the player's controls, over the video): [hovered] and [pressed] fills
/// over [normal], [hoveredSide] while hovered, a 2 px [ring] outside it for
/// the keyboard, the hand and no overlay. Elsewhere than desktop, [style]
/// as it is.
ButtonStyle withMarqueeStates(
  ButtonStyle style, {
  Color? normal,
  required Color hovered,
  required Color pressed,
  BorderSide? side,
  BorderSide? hoveredSide,
  Color ring = MarqueeColors.bulb,
  bool? desktop,
}) {
  if (!(desktop ?? isDesktop)) return style;
  return ButtonStyle(
    backgroundColor: _byState<Color?>(
      normal: normal ?? Colors.transparent,
      hovered: hovered,
      pressed: pressed,
    ),
    side: _sideByState(ring: ring, normal: side, hovered: hoveredSide),
    overlayColor: _noOverlay,
    mouseCursor: WidgetStateMouseCursor.clickable,
    animationDuration: _stateAnimation,
  ).merge(style);
}

/// The style of an icon button with an optional [fill] and [border] (the
/// hero's Favorite is `booth` with a `velvet` border). On desktop it adds
/// the hover, press and focus looks from docs/DESKTOP.md §4; elsewhere it
/// is the plain [fill] and [border].
ButtonStyle marqueeIconButtonStyle({
  Color? fill,
  Color? border,
  Size? fixedSize,
  bool? desktop,
}) {
  final side = border == null ? null : BorderSide(color: border);
  final base = IconButton.styleFrom(
    foregroundColor: MarqueeColors.cream,
    backgroundColor: fill,
    side: side,
    minimumSize: const Size(44, 44),
    fixedSize: fixedSize,
    iconSize: 18,
  );
  if (!(desktop ?? isDesktop)) return base;
  return base.copyWith(
    backgroundColor: _byState<Color?>(
      normal: fill ?? Colors.transparent,
      hovered: MarqueeColors.boothRaised,
      pressed: MarqueeColors.velvet,
    ),
    side: _sideByState(ring: MarqueeColors.bulb, normal: side),
    overlayColor: _noOverlay,
    mouseCursor: WidgetStateMouseCursor.clickable,
    animationDuration: _stateAnimation,
  );
}

/// The app's single theme (DESIGN.md). [arabic] only changes letter-spacing
/// (see [MarqueeText]); colours and shapes are identical in both languages.
/// [text] swaps in another size table of the same type scale (the TV's,
/// docs/TV.md §6.2); it must match [arabic].
///
/// [desktop] (default: [isDesktop]) adds the mouse looks: hover and press
/// colours, the click cursor and no ripple (docs/DESKTOP.md §4). Phones and
/// the TV keep Material's ripple and focus overlay.
ThemeData buildMarqueeTheme({
  required bool arabic,
  MarqueeText? text,
  bool? desktop,
}) {
  text ??= MarqueeText(arabic: arabic);
  final mouse = desktop ?? isDesktop;
  const c = MarqueeColors.night;

  const scheme = ColorScheme(
    brightness: Brightness.dark,
    primary: MarqueeColors.bulb,
    onPrimary: MarqueeColors.onBulb,
    primaryContainer: MarqueeColors.boothRaised,
    onPrimaryContainer: MarqueeColors.cream,
    secondary: MarqueeColors.creamSoft,
    onSecondary: c,
    tertiary: MarqueeColors.bulbBright,
    onTertiary: MarqueeColors.onBulb,
    error: MarqueeColors.ember,
    onError: c,
    surface: c,
    onSurface: MarqueeColors.cream,
    onSurfaceVariant: MarqueeColors.dust,
    surfaceContainerLowest: c,
    surfaceContainerLow: MarqueeColors.navBar,
    surfaceContainer: MarqueeColors.booth,
    surfaceContainerHigh: MarqueeColors.boothRaised,
    surfaceContainerHighest: MarqueeColors.velvet,
    outline: MarqueeColors.velvetStrong,
    outlineVariant: MarqueeColors.velvet,
    inverseSurface: MarqueeColors.cream,
    onInverseSurface: c,
    inversePrimary: MarqueeColors.onBulb,
    shadow: Colors.transparent,
    scrim: Color(0xCC000000),
    surfaceTint: Colors.transparent,
  );

  const pill = StadiumBorder();
  const panelShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(MarqueeRadius.panel),
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: c,
    canvasColor: c,
    textTheme: text.textTheme,
    // Cheaper than the default sparkle effect. Desktop has no ripple at all
    // (docs/DESKTOP.md rule 3).
    splashFactory: mouse ? NoSplash.splashFactory : InkRipple.splashFactory,
    appBarTheme: AppBarTheme(
      backgroundColor: c,
      foregroundColor: MarqueeColors.cream,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: text.sectionTitle,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            backgroundColor: MarqueeColors.bulb,
            foregroundColor: MarqueeColors.onBulb,
            disabledBackgroundColor: MarqueeColors.velvet,
            disabledForegroundColor: MarqueeColors.dustDim,
            minimumSize: const Size(64, 48),
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 20),
            shape: pill,
            textStyle: text.label,
          ).under(
            mouse
                ? ButtonStyle(
                    backgroundColor: _byState<Color?>(
                      normal: MarqueeColors.bulb,
                      hovered: MarqueeColors.bulbBright,
                      pressed: MarqueeColors.bulbDeep,
                      disabled: MarqueeColors.velvet,
                    ),
                    side: _sideByState(ring: MarqueeColors.cream),
                    overlayColor: _noOverlay,
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    animationDuration: _stateAnimation,
                  )
                : null,
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            foregroundColor: MarqueeColors.cream,
            side: const BorderSide(color: MarqueeColors.velvetStrong),
            minimumSize: const Size(64, 44),
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            shape: pill,
            textStyle: text.label.withWeight(FontWeight.w500),
          ).under(
            mouse
                ? ButtonStyle(
                    backgroundColor: _byState<Color?>(
                      normal: Colors.transparent,
                      hovered: MarqueeColors.booth,
                      pressed: MarqueeColors.boothRaised,
                    ),
                    side: _sideByState(
                      ring: MarqueeColors.bulb,
                      normal: const BorderSide(
                        color: MarqueeColors.velvetStrong,
                      ),
                      hovered: const BorderSide(color: MarqueeColors.cream),
                    ),
                    overlayColor: _noOverlay,
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    animationDuration: _stateAnimation,
                  )
                : null,
          ),
    ),
    textButtonTheme: TextButtonThemeData(
      style:
          TextButton.styleFrom(
            foregroundColor: MarqueeColors.bulb,
            minimumSize: const Size(44, 44),
            textStyle: text.label.withWeight(FontWeight.w500),
          ).under(
            mouse
                ? ButtonStyle(
                    foregroundColor: _byState<Color?>(
                      normal: MarqueeColors.bulb,
                      hovered: MarqueeColors.bulbBright,
                      pressed: MarqueeColors.bulb,
                      disabled: MarqueeColors.dustDim,
                    ),
                    textStyle: WidgetStateProperty.resolveWith((states) {
                      final style = text!.label.withWeight(FontWeight.w500);
                      return states.contains(WidgetState.hovered) &&
                              !states.contains(WidgetState.pressed)
                          ? style.copyWith(decoration: TextDecoration.underline)
                          : style;
                    }),
                    side: _sideByState(ring: MarqueeColors.bulb),
                    overlayColor: _noOverlay,
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    animationDuration: _stateAnimation,
                  )
                : null,
          ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: marqueeIconButtonStyle(desktop: mouse),
    ),
    listTileTheme: ListTileThemeData(
      mouseCursor: mouse ? WidgetStateMouseCursor.clickable : null,
    ),
    iconTheme: const IconThemeData(color: MarqueeColors.cream, size: 22),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: MarqueeColors.bulb,
      linearTrackColor: MarqueeColors.velvet,
      linearMinHeight: 3,
    ),
    dividerTheme: const DividerThemeData(
      color: MarqueeColors.velvet,
      thickness: 1,
      space: 1,
    ),
    cardTheme: const CardThemeData(
      color: MarqueeColors.booth,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(MarqueeRadius.card),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: MarqueeColors.booth,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: MarqueeRadius.panel),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: MarqueeColors.booth,
      // Material's default is the section header's style, whose tracking a
      // title would inherit.
      titleTextStyle: text.title,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: panelShape,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: MarqueeColors.boothRaised,
      contentTextStyle: text.body.copyWith(color: MarqueeColors.cream),
      actionTextColor: MarqueeColors.bulb,
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(MarqueeRadius.card),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: MarqueeColors.booth,
      selectedColor: MarqueeColors.bulb,
      side: const BorderSide(color: MarqueeColors.velvet),
      labelStyle: text.label.withWeight(FontWeight.w500),
      secondaryLabelStyle: text.label.copyWith(color: MarqueeColors.onBulb),
      shape: pill,
      showCheckmark: false,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: MarqueeColors.booth,
      hintStyle: text.body.copyWith(color: MarqueeColors.dust),
      contentPadding: const EdgeInsetsDirectional.symmetric(
        horizontal: 18,
        vertical: 12,
      ),
      border: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(22)),
        borderSide: BorderSide(color: MarqueeColors.velvet),
      ),
      enabledBorder: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(22)),
        borderSide: BorderSide(color: MarqueeColors.velvet),
      ),
      focusedBorder: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(22)),
        borderSide: BorderSide(color: MarqueeColors.bulb, width: 1.5),
      ),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: MarqueeColors.bulb,
      selectionColor: Color(0x59F4B740),
      selectionHandleColor: MarqueeColors.bulb,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(MarqueeColors.velvetStrong),
      radius: const Radius.circular(4),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: const BoxDecoration(
        color: MarqueeColors.boothRaised,
        borderRadius: BorderRadius.all(MarqueeRadius.thumb),
      ),
      textStyle: text.caption.copyWith(color: MarqueeColors.cream),
    ),
    focusColor: const Color(0x33F4B740),
    // Each clickable thing draws its own hover (Pressable, the button
    // themes), not Material's flat cream wash (docs/DESKTOP.md §5.2).
    hoverColor: mouse ? Colors.transparent : const Color(0x14F4EAD7),
    highlightColor: Colors.transparent,
  );
}
