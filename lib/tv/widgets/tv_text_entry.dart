import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/theme/marquee_colors.dart';
import '../../core/diagnostics/event_log.dart';
import '../focus/tv_back.dart';
import '../focus/tv_focusable.dart';
import '../focus/tv_scopes.dart';
import '../tv_keys.dart';
import '../../app/theme/marquee_text.dart';
import '../theme/tv_space.dart';
import '../theme/tv_text.dart';
import 'tv_focus_look.dart';
import 'tv_keyboard.dart';

/// A text field the remote can't fall into (docs/TV.md R8): moving through
/// the screen focuses a button that looks like the field. OK opens our
/// keyboard ([showTvKeyboard]), or the TV's own with [systemKeyboard]; its
/// Search key or Back closes it and gives the arrows back to the zones.
/// Item [index] of its zone.
class TvTextEntry extends StatefulWidget {
  const TvTextEntry({
    super.key,
    required this.index,
    required this.controller,
    required this.label,
    this.onChanged,
    this.onSubmitted,
    this.textInputAction = TextInputAction.search,
    this.systemKeyboard = false,
  });

  final int index;
  final TextEditingController controller;

  /// What the field is for ("Search"): its accessible name and hint.
  final String label;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextInputAction textInputAction;

  /// Opens the TV's keyboard, not ours (Settings → Search keyboard).
  final bool systemKeyboard;

  @override
  State<TvTextEntry> createState() => _TvTextEntryState();
}

class _TvTextEntryState extends State<TvTextEntry> {
  late final _field = FocusNode(
    debugLabel: 'TvTextEntry field',
    onKeyEvent: _onFieldKey,
  );
  final _button = GlobalKey();

  /// Typing with the TV's keyboard: the field is there and has the focus.
  bool _editing = false;

  /// Our keyboard is open. There's no field: it writes to the controller.
  bool _ours = false;

  /// The letters our keyboard showed last; the app's language at first.
  TvKeyboardLetters? _letters;

  /// The search box design: a 56 dp pill.
  static const double height = 56;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _start() =>
      widget.systemKeyboard ? _startSystem() : unawaited(_startOurs());

  /// A letter from a real keyboard (USB, Bluetooth) on the box starts typing
  /// with it.
  KeyEventResult _onBoxKey(KeyEvent event) {
    final character = tvTypedCharacter(event);
    if (character == null || character.trim().isEmpty) {
      return KeyEventResult.ignored;
    }
    if (!_ours && !_editing) {
      final text = widget.controller.text + character;
      widget.controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      widget.onChanged?.call(text);
      _start();
    }
    return KeyEventResult.handled;
  }

  Future<void> _startOurs() async {
    if (_ours) return;
    setState(() => _ours = true);
    final arabic = Localizations.localeOf(context).languageCode == 'ar';
    final closed = await showTvKeyboard(
      context,
      controller: widget.controller,
      letters:
          _letters ??
          (arabic ? TvKeyboardLetters.arabic : TvKeyboardLetters.english),
      onChanged: widget.onChanged,
      onLetters: (letters) => _letters = letters,
    );
    if (!mounted) return;
    setState(() => _ours = false);
    switch (closed) {
      case TvKeyboardClosed.submitted:
        widget.onSubmitted?.call(widget.controller.text);
      case TvKeyboardClosed.systemKeyboard:
        _startSystem();
      case TvKeyboardClosed.back:
        break;
    }
  }

  void _startSystem() {
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _field.requestFocus();
    });
  }

  /// Back to D-pad moves, focus on the box again.
  bool _stop() {
    if (!_editing) return false;
    setState(() => _editing = false);
    final button = _button.currentContext;
    if (button != null) Focus.of(button).requestFocus();
    return true;
  }

  /// The TV's keyboard covers part of the screen.
  bool get _systemKeyboardShown => View.of(context).viewInsets.bottom > 0;

  bool _loggedStray = false;

  /// The remote's keys while typing with the TV's keyboard. Open, it takes
  /// them itself on most TVs, so one that gets here means it's closed: Back
  /// closes it without telling the app, which left the box typing, and the
  /// arrows and OK doing nothing (found on the TCL, 2026-12-12). Up and Down
  /// leave the box, OK opens the keyboard again.
  ///
  /// On some TVs the arrows come here with the keyboard still on screen (a
  /// Royal RR43000VSH, 2026-12-24): leaving the box then closed it at once.
  /// They do nothing there; Back leaves.
  KeyEventResult _onFieldKey(FocusNode node, KeyEvent event) {
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      _ => null,
    };
    if (direction != null) {
      if (_systemKeyboardShown) {
        if (!_loggedStray) {
          _loggedStray = true;
          logEvent('key', "the arrows don't reach the TV's keyboard");
        }
        return KeyEventResult.handled;
      }
      if (event is KeyDownEvent && _stop()) {
        TvZoneScope.maybeOf(context)?.move(widget.index, direction);
      }
      return KeyEventResult.handled;
    }
    // Not Enter: on a real keyboard it's the field's own Done
    if (event.logicalKey == LogicalKeyboardKey.select ||
        event.logicalKey == LogicalKeyboardKey.gameButtonA) {
      if (event is KeyDownEvent) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.show');
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeTvText.of(context);
    // The button stays in the tree while typing, so its zone keeps the item
    // and focus comes back to it.
    return Stack(
      children: [
        TvFocusable(
          index: widget.index,
          label: widget.label,
          onSelect: _start,
          onKey: _onBoxKey,
          // Typing moves focus into the field; the box keeps the ring.
          builder: (context, focused) => TvRing(
            on: focused || _editing || _ours,
            radius: TvRing.pill,
            gap: TvFocusStyle.buttonGap,
            child: Container(
              key: _button,
              height: height,
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 22),
              alignment: AlignmentDirectional.centerStart,
              decoration: ShapeDecoration(
                color: focused || _editing || _ours
                    ? MarqueeColors.boothRaised
                    : MarqueeColors.booth,
                shape: const StadiumBorder(
                  side: BorderSide(color: MarqueeColors.velvetStrong),
                ),
              ),
              // While typing, the field is drawn over the text's place.
              child: Row(
                children: [
                  const Icon(
                    Icons.search,
                    size: 22,
                    color: MarqueeColors.cream,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _editing
                        ? const SizedBox.shrink()
                        : ListenableBuilder(
                            listenable: widget.controller,
                            builder: (context, _) => _BoxText(
                              value: widget.controller.text,
                              hint: widget.label,
                              typing: _ours,
                            ),
                          ),
                  ),
                  if (focused && !_editing)
                    Text(
                      l10n.tvPressOkToType,
                      style: text.caption
                          .withWeight(FontWeight.w600)
                          .copyWith(color: MarqueeColors.bulb),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (_editing)
          Positioned.fill(
            child: TvBack(
              onBack: _stop,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(58, 0, 22, 0),
                child: Center(
                  child: TextField(
                    focusNode: _field,
                    controller: widget.controller,
                    textInputAction: widget.textInputAction,
                    style: text.body.copyWith(color: MarqueeColors.cream),
                    cursorColor: MarqueeColors.bulb,
                    // The box is the field's look: none of the theme's
                    // fill or borders (its focused one drew a second ring).
                    decoration: InputDecoration(
                      isCollapsed: true,
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      hintText: widget.label,
                      hintStyle: text.body.copyWith(color: MarqueeColors.dust),
                    ),
                    onChanged: widget.onChanged,
                    onSubmitted: (v) {
                      _stop();
                      widget.onSubmitted?.call(v);
                    },
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The box's text: the hint while it's empty. While our keyboard is
/// [typing], a cursor stands after the last letter, and a text longer than
/// the box shows its end (where the typing is) instead of its start.
class _BoxText extends StatelessWidget {
  const _BoxText({
    required this.value,
    required this.hint,
    required this.typing,
  });

  final String value;
  final String hint;
  final bool typing;

  /// The first letter that has a direction gives the text its own.
  static final _firstLetter = RegExp(r'\p{L}', unicode: true);
  static final _arabic = RegExp(r'\p{Script=Arabic}', unicode: true);

  @override
  Widget build(BuildContext context) {
    final style = MarqueeTvText.of(context).body.copyWith(
      height: 1.2,
      color: value.isEmpty ? MarqueeColors.dust : MarqueeColors.cream,
    );
    if (!typing) {
      return Text(
        value.isEmpty ? hint : value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final ambient = Directionality.of(context);
    final letter = _firstLetter.stringMatch(value);
    final direction = letter == null
        ? ambient
        : _arabic.hasMatch(letter)
        ? TextDirection.rtl
        : TextDirection.ltr;
    const cursor = SizedBox(
      width: 2,
      height: 22,
      child: ColoredBox(color: MarqueeColors.bulb),
    );
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        // Resting on the end of the text, whichever side that is.
        reverse: direction == ambient,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.maxWidth),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              textDirection: direction,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (value.isEmpty) ...[
                  cursor,
                  const SizedBox(width: 4),
                  Text(hint, maxLines: 1, style: style),
                ] else ...[
                  // Its spaces too: a space just typed moves the cursor.
                  Text(
                    value.replaceAll(' ', '\u00A0'),
                    maxLines: 1,
                    softWrap: false,
                    textDirection: direction,
                    style: style,
                  ),
                  const SizedBox(width: 2),
                  cursor,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
