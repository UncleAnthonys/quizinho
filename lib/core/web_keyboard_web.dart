import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

/// Keyboard height (CSS px = logical px) from Chrome's VirtualKeyboard API.
/// web/index.html sets overlaysContent = true, so the page isn't squashed
/// (jerky); instead the guest screen pads itself by this much.
final ValueNotifier<double> keyboardInset = _watch();

ValueNotifier<double> _watch() {
  final out = ValueNotifier<double>(0);
  _noAutocorrect();
  try {
    final nav = globalContext['navigator'];
    final vk = nav is JSObject ? nav['virtualKeyboard'] : null;
    if (vk is JSObject) {
      vk.callMethod<JSAny?>(
        'addEventListener'.toJS,
        'geometrychange'.toJS,
        ((JSAny? _) {
          final rect = vk['boundingRect'];
          final h = rect is JSObject ? (rect['height'] as JSNumber?)?.toDartDouble ?? 0 : 0.0;
          out.value = h;
        }).toJS,
      );
    }
  } catch (e) {
    debugPrint('Keyboard size not available: $e');
  }
  return out;
}

web.HTMLInputElement? _primer;
DateTime? _primedAt;
Timer? _release;

/// Opens the keyboard from a tap (the buzzer), before the answer box exists.
/// Phone browsers - iPhone Safari above all - only open the keyboard when a
/// text field is focused during a tap, and the answer box arrives a moment
/// later, after the main phone takes the buzz. So an invisible field takes
/// the keyboard now and the answer box takes it over when it appears
/// ([keyboardPrimed] lets it focus itself). If no answer box comes (the
/// buzz lost), the keyboard closes again.
void primeKeyboard() {
  try {
    // Android: focusing now opens the keyboard. iPhone: only when the finger
    // lifts (touchend) - the buzzer fires on touch-down - so it's also done
    // then, by the listener below.
    _focusPrimer();
    _armedUntil = DateTime.now().add(const Duration(milliseconds: 1500));
    if (!_listening) {
      _listening = true;
      web.window.addEventListener(
        'touchend',
        ((web.Event _) {
          final until = _armedUntil;
          if (until == null || DateTime.now().isAfter(until)) return;
          _armedUntil = null;
          _focusPrimer();
        }).toJS,
        // Capture: runs inside the touchend itself, before anything else.
        web.AddEventListenerOptions(capture: true, passive: true),
      );
    }
  } catch (e) {
    debugPrint('Keyboard not primed: $e');
  }
}

DateTime? _armedUntil;
bool _listening = false;

void _focusPrimer() {
  final input = _primer ??= (web.document.createElement('input') as web.HTMLInputElement)
    ..type = 'text'
    ..setAttribute('aria-hidden', 'true')
    ..setAttribute('autocomplete', 'off')
    ..setAttribute('autocorrect', 'off')
    ..setAttribute('autocapitalize', 'off')
    ..spellcheck = false
    ..style.cssText = 'position:fixed;top:0;left:0;width:1px;height:1px;opacity:0;'
        'font-size:16px;border:0;padding:0;pointer-events:none;';
  if (input.parentNode == null) web.document.body?.append(input);
  input.focus();
  _primedAt = DateTime.now();
  _release?.cancel();
  _release = Timer(const Duration(seconds: 4), () {
    if (web.document.activeElement == input) input.blur();
  });
}

/// The keyboard was opened by a tap in the last few seconds: an answer box
/// that appears now may focus itself and keep it.
bool get keyboardPrimed {
  final at = _primedAt;
  return at != null && DateTime.now().difference(at) < const Duration(seconds: 4);
}

/// Player names aren't words: an Android keyboard (Gboard) "corrects"
/// "kasper" to "jasper" on the space bar. It follows the text field's
/// spellcheck/autocorrect settings, which Flutter's own field doesn't fully
/// set, so every field gets them as it takes the focus (before the keyboard
/// reads them).
void _noAutocorrect() {
  try {
    web.document.addEventListener(
      'focusin',
      ((web.Event e) {
        final target = e.target;
        if (target == null) return;
        final el = target as web.Element;
        final tag = el.tagName.toUpperCase();
        if (tag != 'INPUT' && tag != 'TEXTAREA') return;
        el
          ..setAttribute('autocomplete', 'off')
          ..setAttribute('autocorrect', 'off')
          ..setAttribute('autocapitalize', 'off')
          ..setAttribute('spellcheck', 'false');
      }).toJS,
      true.toJS,
    );
  } catch (e) {
    debugPrint('Autocorrect not turned off: $e');
  }
}

bool get _android => web.window.navigator.userAgent.contains('Android');

/// A joined Android phone takes the whole screen - no address bar, no
/// navigation bar - from a tap (browsers only allow it then). iPhone Safari
/// can't, so it's Android only. If they leave full screen, the next tap
/// (picking their name, a buzz) brings it back.
void goFullScreen() {
  try {
    if (!_android || web.document.fullscreenElement != null) return;
    final page = web.document.documentElement;
    if (page == null) return;
    // Refused (an old browser, a setting): stay as it is.
    unawaited(page.requestFullscreen().toDart.then((_) {}, onError: (Object _) {}));
  } catch (e) {
    debugPrint('Full screen not available: $e');
  }
}

/// A short buzz of the phone (Android browsers; iPhone Safari has none).
void vibrate(int ms) {
  try {
    if (_android) web.window.navigator.vibrate(ms.toJS);
  } catch (_) {}
}
