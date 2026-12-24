import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/theme/marquee_colors.dart';
import '../../app/theme/marquee_text.dart';
import '../focus/tv_focusable.dart';
import '../focus/tv_scopes.dart';
import '../focus/tv_screen.dart';
import '../focus/tv_zone.dart';
import '../theme/tv_space.dart';
import '../theme/tv_text.dart';
import '../tv_keys.dart';
import 'tv_focus_look.dart';

/// The letters [showTvKeyboard] shows. Every page is [tvKeyColumns] wide.
enum TvKeyboardLetters {
  english(['qwertyuiop-\'', 'asdfghjkl:.,', 'zxcvbnm&?!()']),
  // Where an Arabic keyboard has them, the hamza forms on keys of their own
  // (there's no long press).
  arabic(['ضصثقفغعهخحجد', 'شسيبلاتنمكطذ', 'ئءؤرىةوزظأإآ']);

  const TvKeyboardLetters(this.rows);

  final List<String> rows;
}

/// The `123` page, the same in both languages.
const tvKeyboardNumbers = ['1234567890-\'', '.,:;!?&()/+#'];

const tvKeyColumns = 12;

/// The longest text the keyboard types: no title or name is near it.
const tvKeyboardMaxLength = 100;

/// Why the keyboard closed.
enum TvKeyboardClosed {
  /// The Search key.
  submitted,

  /// The TV keyboard key: open the TV's own instead.
  systemKeyboard,

  /// Back. The text stays.
  back,
}

/// Whether [showTvKeyboard]'s keyboard is on screen: the shell hides the tab
/// bar meanwhile, so the results have room above it.
final tvKeyboardOpen = ValueNotifier<bool>(false);

/// Our own on-screen keyboard (docs/TV.md §7.6), typing at the end of
/// [controller]'s text. It exists because on some TVs the arrows never reach
/// the TV's own keyboard (a Royal RR43000VSH, Android 14, 2026-12-24;
/// flutter#154924): these keys are `TvFocusable`s like everything else.
///
/// Modal, at the bottom (R9): the arrows can't leave it and Back closes it.
/// The page behind stays visible and keeps updating. When it closes, focus
/// is back on the control that opened it. It never opens the TV's keyboard
/// itself; the caller does, for [TvKeyboardClosed.systemKeyboard].
Future<TvKeyboardClosed> showTvKeyboard(
  BuildContext context, {
  required TextEditingController controller,
  required TvKeyboardLetters letters,
  ValueChanged<String>? onChanged,
  ValueChanged<TvKeyboardLetters>? onLetters,
}) async {
  final opener = FocusManager.instance.primaryFocus;
  final page = TvPageScope.maybeOf(context);
  final closed = await Navigator.of(context, rootNavigator: true).push(
    _TvKeyboardRoute(
      field: controller,
      letters: letters,
      onChanged: onChanged,
      onLetters: onLetters,
    ),
  );
  if (opener != null &&
      (opener.context?.mounted ?? false) &&
      opener.canRequestFocus) {
    opener.requestFocus();
  } else {
    page?.recoverFocus();
  }
  return closed ?? TvKeyboardClosed.back;
}

class _TvKeyboardRoute extends PopupRoute<TvKeyboardClosed> {
  _TvKeyboardRoute({
    required this.field,
    required this.letters,
    required this.onChanged,
    required this.onLetters,
  });

  /// Not `controller`: the route has its own.
  final TextEditingController field;
  final TvKeyboardLetters letters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<TvKeyboardLetters>? onLetters;

  // [tvKeyboardOpen] follows the route itself, so however it goes (closed,
  // or taken away with the page under it) the tab bar comes back.
  bool _popped = false;

  @override
  void install() {
    super.install();
    tvKeyboardOpen.value = true;
  }

  @override
  bool didPop(TvKeyboardClosed? result) {
    _popped = true;
    tvKeyboardOpen.value = false;
    return super.didPop(result);
  }

  @override
  void dispose() {
    // Not now: the tree can't rebuild while it's being taken down.
    if (tvKeyboardOpen.value && !_popped) {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => tvKeyboardOpen.value = false,
      );
    }
    super.dispose();
  }

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => false;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => TvFocusStyle.duration;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Align(
    alignment: Alignment.bottomCenter,
    child: _TvKeyboard(
      controller: field,
      letters: letters,
      onChanged: onChanged,
      onLetters: onLetters,
    ),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return SlideTransition(
      position: Tween(
        begin: const Offset(0, 0.5),
        end: Offset.zero,
      ).chain(CurveTween(curve: TvFocusStyle.curve)).animate(animation),
      child: child,
    );
  }
}

class _TvKeyboard extends StatefulWidget {
  const _TvKeyboard({
    required this.controller,
    required this.letters,
    required this.onChanged,
    required this.onLetters,
  });

  final TextEditingController controller;
  final TvKeyboardLetters letters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<TvKeyboardLetters>? onLetters;

  @override
  State<_TvKeyboard> createState() => _TvKeyboardState();
}

class _TvKeyboardState extends State<_TvKeyboard> {
  late TvKeyboardLetters _letters = widget.letters;
  bool _numbers = false;

  /// The letters have three rows; the keyboard keeps that height when `123`
  /// shows its two.
  static const _rows = 3;
  static const double _gap = 8;

  void _set(String text) {
    if (text == widget.controller.text) return;
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    widget.onChanged?.call(text);
  }

  void _type(String character) {
    final text = widget.controller.text;
    if (text.length + character.length > tvKeyboardMaxLength) return;
    _set(text + character);
  }

  /// A whole character as it's read, not a code unit.
  void _delete() =>
      _set(widget.controller.text.characters.skipLast(1).toString());

  /// Once only: a second press while it slides away must not pop the page
  /// under it.
  void _close(TvKeyboardClosed how) {
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.of(context).pop(how);
    }
  }

  void _switchLetters() {
    setState(() {
      _letters = _letters == TvKeyboardLetters.english
          ? TvKeyboardLetters.arabic
          : TvKeyboardLetters.english;
      _numbers = false;
    });
    widget.onLetters?.call(_letters);
  }

  /// The last thing typed came from a real keyboard. Enter there means
  /// "search"; pressed as OK it would type the letter in focus.
  bool _byHand = false;

  /// A real keyboard types too, whatever key has the focus. It gets the
  /// keys the focused one didn't use: letters, Space, Backspace (which is
  /// Back elsewhere on TV).
  KeyEventResult _onRealKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      if (event is! KeyUpEvent) {
        _byHand = true;
        _delete();
      }
      return KeyEventResult.handled;
    }
    final character = tvTypedCharacter(event);
    if (character == null) return KeyEventResult.ignored;
    _byHand = true;
    _type(character);
    return KeyEventResult.handled;
  }

  /// Every key asks this first.
  KeyEventResult _onAnyKey(KeyEvent event) {
    final key = event.logicalKey;
    if (_arrows.contains(key)) {
      _byHand = false;
    } else if (_byHand &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter)) {
      if (event is KeyDownEvent) _close(TvKeyboardClosed.submitted);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static final _arrows = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  };

  /// OK held on delete deletes until it comes up. The release after that
  /// isn't one more press.
  bool _deletingHeld = false;
  KeyEventResult _deleteKey(KeyEvent event) {
    if (_onAnyKey(event) == KeyEventResult.handled) {
      return KeyEventResult.handled;
    }
    if (!tvSelectKeys.contains(event.logicalKey)) return KeyEventResult.ignored;
    switch (event) {
      case KeyDownEvent():
        _deletingHeld = false;
      case KeyRepeatEvent():
        _deletingHeld = true;
        _delete();
        return KeyEventResult.handled;
      case KeyUpEvent():
        if (_deletingHeld) {
          _deletingHeld = false;
          return KeyEventResult.handled;
        }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final rows = _numbers ? tvKeyboardNumbers : _letters.rows;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onRealKey,
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          TvSpace.safeH,
          12,
          TvSpace.safeH,
          TvSpace.safeV,
        ),
        decoration: const BoxDecoration(
          color: MarqueeColors.booth,
          border: Border(top: BorderSide(color: MarqueeColors.velvet)),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: TvScreen(
            builder: (context, _) => Directionality(
              // Keyboards aren't mirrored: ض is where Q is, in Arabic too, and
              // so are the arrows between the keys.
              textDirection: TextDirection.ltr,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TvZone.grid(
                    order: 0,
                    columns: tvKeyColumns,
                    initial: true,
                    keyline: 0,
                    child: Column(
                      children: [
                        for (var r = 0; r < _rows; r++)
                          Padding(
                            padding: const EdgeInsets.only(bottom: _gap),
                            child: SizedBox(
                              height: TvSpace.minTarget,
                              child: r >= rows.length
                                  ? null
                                  : Row(
                                      children: [
                                        for (var c = 0; c < tvKeyColumns; c++)
                                          Expanded(
                                            child: Padding(
                                              padding: EdgeInsets.only(
                                                left: c == 0 ? 0 : _gap,
                                              ),
                                              child: _Key(
                                                onKey: _onAnyKey,
                                                index: r * tvKeyColumns + c,
                                                label: rows[r][c],
                                                letter: true,
                                                onSelect: () =>
                                                    _type(rows[r][c]),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  TvZone.row(
                    order: 1,
                    // Down always lands on space, with delete beside it.
                    initialIndex: 3,
                    remember: false,
                    keyline: 0,
                    child: SizedBox(
                      height: TvSpace.minTarget,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 72,
                            child: _Key(
                              onKey: _onAnyKey,
                              index: 0,
                              label: _numbers
                                  ? (_letters == TvKeyboardLetters.english
                                        ? 'abc'
                                        : 'أبج')
                                  : '123',
                              onSelect: () =>
                                  setState(() => _numbers = !_numbers),
                            ),
                          ),
                          const SizedBox(width: _gap),
                          SizedBox(
                            width: 104,
                            child: _Key(
                              onKey: _onAnyKey,
                              index: 1,
                              // The language it switches to
                              label: _letters == TvKeyboardLetters.english
                                  ? l10n.languageArabic
                                  : l10n.languageEnglish,
                              onSelect: _switchLetters,
                            ),
                          ),
                          const SizedBox(width: _gap),
                          SizedBox(
                            width: 140,
                            child: _Key(
                              onKey: _onAnyKey,
                              index: 2,
                              label: l10n.tvKeyboardSystem,
                              onSelect: () =>
                                  _close(TvKeyboardClosed.systemKeyboard),
                            ),
                          ),
                          const SizedBox(width: _gap),
                          Expanded(
                            child: _Key(
                              onKey: _onAnyKey,
                              index: 3,
                              label: l10n.tvKeySpace,
                              icon: Icons.space_bar,
                              onSelect: () => _type(' '),
                            ),
                          ),
                          const SizedBox(width: _gap),
                          SizedBox(
                            width: 88,
                            child: _Key(
                              index: 4,
                              label: l10n.tvKeyDelete,
                              icon: Icons.backspace_outlined,
                              onSelect: _delete,
                              onKey: _deleteKey,
                            ),
                          ),
                          const SizedBox(width: _gap),
                          SizedBox(
                            width: 88,
                            child: _Key(
                              onKey: _onAnyKey,
                              index: 5,
                              label: l10n.tvKeyClear,
                              onSelect: () => _set(''),
                            ),
                          ),
                          const SizedBox(width: _gap),
                          SizedBox(
                            width: 120,
                            child: _Key(
                              onKey: _onAnyKey,
                              index: 6,
                              label: l10n.navSearch,
                              primary: true,
                              onSelect: () =>
                                  _close(TvKeyboardClosed.submitted),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One key: 48 tall, a `boothRaised` fill and the `bulb` ring when focused.
class _Key extends StatelessWidget {
  const _Key({
    required this.index,
    required this.label,
    required this.onSelect,
    this.icon,
    this.letter = false,
    this.primary = false,
    this.onKey,
  });

  final int index;
  final String label;
  final VoidCallback onSelect;
  final IconData? icon;

  /// A character: drawn larger than the words.
  final bool letter;
  final bool primary;
  final KeyEventResult Function(KeyEvent event)? onKey;

  static const double _radius = 10;

  @override
  Widget build(BuildContext context) {
    final text = MarqueeTvText.of(context);
    final color = primary ? MarqueeColors.onBulb : MarqueeColors.cream;
    return TvFocusable(
      index: index,
      label: label,
      onSelect: onSelect,
      onKey: onKey,
      private: true,
      builder: (context, focused) => TvRing(
        on: focused,
        radius: _radius,
        color: primary ? MarqueeColors.cream : MarqueeColors.bulb,
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: primary
                ? MarqueeColors.bulb
                : focused
                ? MarqueeColors.boothRaised
                : MarqueeColors.night,
            borderRadius: BorderRadius.circular(_radius),
          ),
          child: icon != null
              ? Icon(icon, size: 22, color: color)
              : Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      (letter ? text.title.copyWith(fontSize: 22) : text.label)
                          .withWeight(FontWeight.w500)
                          .copyWith(color: color, height: 1.2),
                ),
        ),
      ),
    );
  }
}
