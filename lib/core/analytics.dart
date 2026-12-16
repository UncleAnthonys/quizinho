import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../multiplayer/rooms_config.dart';

/// Anonymous usage counts, so we can see how Quizinho is played: where people
/// stop, which games they like, what leads to the unlock.
///
/// Each install gets a random ID made here (not an Apple, Google or
/// advertising ID), so one install's steps can be followed; nothing about the
/// person - no names, no answers, no location. Events go to the same
/// database as the rooms, under ev/, which apps can add to but nobody can
/// read except the hourly stats job (.github/workflows/analytics.yml), which
/// turns them into the dashboard at quizinho.app/stats.
abstract final class Analytics {
  static http.Client? _client;
  static String _id = '';
  static String _source = '';
  static DateTime? _pausedAt;
  static AppLifecycleListener? _lifecycle;

  /// Off in tests and debug runs (no network, no noise in the numbers).
  static bool get enabled => _client != null;

  /// Starts sending, from app start.
  static Future<void> init() async {
    if (kDebugMode || !roomsEnabled || _client != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      var id = prefs.getString('analyticsId') ?? '';
      final firstOpen = id.isEmpty;
      if (firstOpen) {
        final r = Random.secure();
        const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
        id = String.fromCharCodes([for (var i = 0; i < 16; i++) chars.codeUnitAt(r.nextInt(chars.length))]);
        await prefs.setString('analyticsId', id);
      }
      _id = id;
      _source = kIsWeb ? 'web' : defaultTargetPlatform.name;
      _client = http.Client();
      if (firstOpen) log('install');
      log('open');
      // Back after half an hour or more away: a new visit.
      _lifecycle = AppLifecycleListener(
        onHide: () => _pausedAt = DateTime.now(),
        onShow: () {
          final away = _pausedAt == null ? Duration.zero : DateTime.now().difference(_pausedAt!);
          _pausedAt = null;
          if (away >= const Duration(minutes: 30)) log('open');
        },
      );
    } catch (e) {
      debugPrint('Analytics off: $e');
    }
  }

  /// Records [event] with a few small [props] (strings, numbers, true/false).
  static void log(String event, [Map<String, Object?> props = const {}]) {
    final client = _client;
    if (client == null) return;
    final p = <String, Object>{
      for (final e in props.entries.take(8))
        if (e.value case final String v) e.key: v.length > 40 ? v.substring(0, 40) : v
        else if (e.value case final num v) e.key: v
        else if (e.value case final bool v) e.key: v,
    };
    client
        .post(
          Uri.parse('$roomsDatabaseUrl/ev.json'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'i': _id,
            'e': event,
            if (p.isNotEmpty) 'p': p,
            's': _source,
            't': {'.sv': 'timestamp'},
          }),
        )
        .then((r) {
      if (r.statusCode >= 300) debugPrint('Event not saved: HTTP ${r.statusCode}');
    }, onError: (Object e) => debugPrint('Event not saved: $e'));
  }

  /// The listener that spots a new visit (kept so it isn't collected).
  @visibleForTesting
  static AppLifecycleListener? get lifecycle => _lifecycle;
}
