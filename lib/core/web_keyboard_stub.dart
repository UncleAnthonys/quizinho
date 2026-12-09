import 'package:flutter/foundation.dart';

/// The app gets the keyboard from Flutter itself (viewInsets).
final ValueNotifier<double> keyboardInset = ValueNotifier(0);

/// Browsers only (see web_keyboard_web.dart): the app opens the keyboard itself.
void primeKeyboard() {}

/// Browsers only: Android phones go full screen (no address or nav bar).
void goFullScreen() {}

/// Browsers only: a short buzz of the phone (Android; the app uses haptics).
void vibrate(int ms) {}

/// Whether [primeKeyboard] opened the keyboard just now.
bool get keyboardPrimed => false;
