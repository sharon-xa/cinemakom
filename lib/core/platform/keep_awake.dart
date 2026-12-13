import 'dart:async';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../diagnostics/event_log.dart';
import 'platform_info.dart';

/// Asks the system not to sleep by itself (the screen may still turn off).
/// Closing the lid, the Sleep button and a closed app work as always.
abstract interface class SleepBlocker {
  /// Whether the system took the request.
  bool block();
  void release();
}

/// Keeps a Windows PC awake while a download runs (docs/DOWNLOADS.md
/// decision 20): unattended, Windows sleeps after its idle time and the
/// download stops until someone wakes it.
///
/// Holds on for [linger] after the last download stops, so the moment
/// between two downloads of a queue, or a short retry, never lets an
/// already idle PC go to sleep.
class DownloadsKeepAwake {
  DownloadsKeepAwake(this._blocker, {this.linger = const Duration(minutes: 1)});

  final SleepBlocker _blocker;
  final Duration linger;
  Timer? _release;
  bool _held = false;

  // ignore: avoid_positional_boolean_parameters
  void downloading(bool active) {
    if (active) {
      _release?.cancel();
      _release = null;
      if (_held) return;
      _held = _blocker.block();
      logEvent(
        'downloads',
        _held ? 'the PC stays awake' : "couldn't keep the PC awake",
      );
    } else if (_held && _release == null) {
      _release = Timer(linger, _letGo);
    }
  }

  void dispose() {
    _release?.cancel();
    if (_held) _letGo();
  }

  void _letGo() {
    _release = null;
    _held = false;
    _blocker.release();
    logEvent('downloads', 'the PC may sleep again');
  }
}

/// `null` where nothing is needed: Android runs downloads in a foreground
/// service, and Linux was left as it is (the owner's decision was for
/// Windows).
final downloadsKeepAwakeProvider = Provider<DownloadsKeepAwake?>((ref) {
  if (!isWindows) return null;
  final awake = DownloadsKeepAwake(WindowsSleepBlocker());
  ref.onDispose(awake.dispose);
  return awake;
});

typedef _CreateC = IntPtr Function(Pointer<_ReasonContext> context);
typedef _Create = int Function(Pointer<_ReasonContext> context);
typedef _RequestC = Int32 Function(IntPtr request, Int32 type);
typedef _Request = int Function(int request, int type);
typedef _CloseC = Int32 Function(IntPtr handle);
typedef _Close = int Function(int handle);

/// `REASON_CONTEXT` with a plain text; the union's other member (a text from
/// a DLL) is the larger one and sets the size.
final class _ReasonContext extends Struct {
  @Uint32()
  external int version;
  @Uint32()
  external int flags;
  external Pointer<Utf16> text;
  external Pointer<Void> unused1;
  external Pointer<Void> unused2;
}

/// A Windows power request (`powercfg /requests` lists it with its reason).
/// Not `SetThreadExecutionState`: that is one state a thread, and the
/// player's wakelock clears it when a video stops. Windows drops the request
/// with the process, so a crash never leaves the PC awake.
class WindowsSleepBlocker implements SleepBlocker {
  static const _simpleText = 0x1; // POWER_REQUEST_CONTEXT_SIMPLE_STRING
  static const _systemRequired = 1; // PowerRequestSystemRequired

  int? _request;

  @override
  bool block() {
    if (_request != null) return true;
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final create = kernel32.lookupFunction<_CreateC, _Create>(
        'PowerCreateRequest',
      );
      final set = kernel32.lookupFunction<_RequestC, _Request>(
        'PowerSetRequest',
      );
      final close = kernel32.lookupFunction<_CloseC, _Close>('CloseHandle');
      final text = 'Cinemakom is downloading a video'.toNativeUtf16();
      final context = calloc<_ReasonContext>();
      try {
        context.ref
          ..flags = _simpleText
          ..text = text;
        final request = create(context);
        if (request == 0 || request == -1) return false;
        if (set(request, _systemRequired) == 0) {
          close(request);
          return false;
        }
        _request = request;
        return true;
      } finally {
        calloc
          ..free(context)
          ..free(text);
      }
    } on Object {
      return false;
    }
  }

  @override
  void release() {
    final request = _request;
    if (request == null) return;
    _request = null;
    try {
      // Closing the handle ends the request.
      DynamicLibrary.open('kernel32.dll')
          .lookupFunction<_CloseC, _Close>('CloseHandle')(request);
    } on Object {
      // Nothing to do: it ends with the app.
    }
  }
}
