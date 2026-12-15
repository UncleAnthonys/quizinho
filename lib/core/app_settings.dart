import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/models.dart';
import '../data/question_history.dart';
import '../domain/game_mode.dart';
import '../domain/tournament.dart';

/// Preferences + the last match setup, so a group can rematch in two taps.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._prefs);

  final SharedPreferences _prefs;

  /// Separator for storing a team's player names in one string.
  static const _sep = '\u001F';

  /// Games that existed before new-game tracking was added.
  static const _modesBeforeTracking = ['clubConnections', 'careerPath', 'startingXi', 'wildcard'];

  static Future<AppSettings> load() async => AppSettings._(await SharedPreferences.getInstance());

  bool get soundOn => _prefs.getBool('soundOn') ?? true;
  bool get commentaryOn => _prefs.getBool('commentaryOn') ?? true;
  bool get hapticsOn => _prefs.getBool('hapticsOn') ?? true;
  bool get voiceOn => !forceVoiceOff && (_prefs.getBool('voiceOn') ?? true);

  /// Turns voice answers off for this run without saving it (demo videos).
  static bool forceVoiceOff = false;

  set soundOn(bool v) => _setBool('soundOn', v);
  set commentaryOn(bool v) => _setBool('commentaryOn', v);
  set hapticsOn(bool v) => _setBool('hapticsOn', v);
  set voiceOn(bool v) => _setBool('voiceOn', v);

  /// Men's / both / women's football — the switch on the home screen.
  FootballGender get gender => FootballGender.fromName(_prefs.getString('gender'));
  set gender(FootballGender g) {
    _prefs.setString('gender', g.name);
    notifyListeners();
  }

  /// Survival personal best, kept separately for men's, women's and both.
  int survivalBest(FootballGender g) => _prefs.getInt('survivalBest_${g.name}') ?? 0;

  /// Saves [score] if it beats the best; returns true when it's a new record.
  bool recordSurvival(FootballGender g, int score) {
    if (score <= survivalBest(g)) return false;
    _prefs.setInt('survivalBest_${g.name}', score);
    notifyListeners();
    return true;
  }

  /// Solo personal bests, per game (or 'cup') and difficulty — an Easy best
  /// never stands against Expert.
  int soloBest(String what, String difficulty) => _prefs.getInt('soloBest_${what}_$difficulty') ?? 0;

  /// The Comeback: today's result and the season so far (JSON), kept here.
  String? get comeback => _prefs.getString('comeback');
  set comeback(String? v) => v == null ? _prefs.remove('comeback') : _prefs.setString('comeback', v);

  /// Saves [score] if it beats the best; true when it's a new record.
  bool recordSolo(String what, String difficulty, int score) {
    if (score <= soloBest(what, difficulty)) return false;
    _prefs.setInt('soloBest_${what}_$difficulty', score);
    notifyListeners();
    return true;
  }

  /// Games whose full rules this phone has already been shown before a
  /// round; after that the intro is a short card with a Rules button.
  bool rulesSeen(String mode) => (_prefs.getStringList('rulesSeen') ?? const []).contains(mode);
  void markRulesSeen(String mode) {
    final seen = _prefs.getStringList('rulesSeen') ?? const [];
    if (!seen.contains(mode)) _prefs.setStringList('rulesSeen', [...seen, mode]);
  }

  /// The one-off full-game unlock (set by [Purchases] once the store confirms it).
  bool get unlocked => _prefs.getBool('fullGameUnlocked') ?? false;
  set unlocked(bool v) => _setBool('fullGameUnlocked', v);

  /// Finished the free Warm-Up Cup — the next match needs the full game.
  bool get warmUpPlayed => _prefs.getBool('warmUpPlayed') ?? false;
  void markWarmUpPlayed() => _setBool('warmUpPlayed', true);

  /// We've asked for an App Store / Play rating (once, after a paid game).
  bool get reviewAsked => _prefs.getBool('reviewAsked') ?? false;
  void markReviewAsked() => _setBool('reviewAsked', true);

  /// The free solo game has been played to the end (it's the same questions
  /// every time, so once is enough - after that Solo is locked).
  bool get freeSoloPlayed => _prefs.getBool('freeSoloPlayed') ?? false;
  void markFreeSoloPlayed() => _setBool('freeSoloPlayed', true);

  /// The match in progress (see Tournament.toJson), so closing the app — or
  /// iPhone closing it in the background — doesn't lose it. Old ones expire.
  Map<String, Object?>? get savedMatch {
    final raw = _prefs.getString('savedMatch');
    if (raw == null) return null;
    try {
      final m = jsonDecode(raw) as Map<String, Object?>;
      final at = DateTime.fromMillisecondsSinceEpoch((m['at'] as num?)?.toInt() ?? 0);
      if (DateTime.now().difference(at) > const Duration(hours: 12)) return null;
      return m;
    } catch (_) {
      return null;
    }
  }

  void saveMatch(Map<String, Object?> match) {
    _prefs.setString('savedMatch', jsonEncode({...match, 'at': DateTime.now().millisecondsSinceEpoch}));
    notifyListeners();
  }

  void clearMatch() {
    _prefs.remove('savedMatch');
    notifyListeners();
  }

  /// This phone, for joining rooms (random, made once).
  String get deviceId {
    var id = _prefs.getString('deviceId');
    if (id == null) {
      final r = Random.secure();
      id = List.generate(12, (_) => r.nextInt(36).toRadixString(36)).join();
      _prefs.setString('deviceId', id);
    }
    return id;
  }

  /// Every question this phone has been asked, across matches and solo runs.
  late final QuestionHistory history = QuestionHistory(
    read: _prefs.getStringList,
    write: _prefs.setStringList,
  );

  /// The player last chose the keyboard over the mic: answer boxes open
  /// ready to type, and the mic waits to be tapped. Tapping it switches back.
  /// Saved quietly (no rebuild mid-answer).
  bool get typeAnswers => _prefs.getBool('typeAnswers') ?? false;
  set typeAnswers(bool v) {
    if (v != typeAnswers) _prefs.setBool('typeAnswers', v);
  }

  void _setBool(String key, bool v) {
    _prefs.setBool(key, v);
    notifyListeners();
  }

  /// Last-used setup, or sensible defaults for a first match.
  TournamentConfig lastConfig() {
    final names = _prefs.getStringList('teamNames') ?? const ['Home', 'Away'];
    final colours = _prefs.getStringList('teamColours') ?? const ['0', '1'];
    final players = _prefs.getStringList('teamPlayers') ?? const [];
    final modeNames = _prefs.getStringList('modes');
    final modes = modeNames?.map(GameModeId.fromName).whereType<GameModeId>().where((m) => m.playable).toSet();
    // Games added since the last save are switched on automatically.
    final known = (_prefs.getStringList('knownModes') ?? _modesBeforeTracking).toSet();
    modes?.addAll(GameModeId.values.where((m) => m.playable && !known.contains(m.name)));
    return TournamentConfig(
      teams: [
        for (var i = 0; i < names.length; i++)
          TeamSetup(
            name: names[i],
            colorIndex: i < colours.length ? int.tryParse(colours[i]) ?? i : i,
            players: i < players.length && players[i].isNotEmpty ? players[i].split(_sep) : null,
          ),
      ],
      length: MatchLength.fromName(_prefs.getString('length')),
      difficulty: Difficulty.fromName(_prefs.getString('difficulty')),
      modes: (modes == null || modes.isEmpty) ? null : modes,
      // After buzzing you should know it: 5/8/12s (older saves of 10/15/20 move to 8).
      // 12s default (8 was too tight for Club Connections and Career Path);
      // a new key, so phones that saved the old 8 start on 12 too.
      answerSeconds: const {12, 15, 20}.contains(_prefs.getInt('answerSecs')) ? _prefs.getInt('answerSecs')! : 15,
      bombSeconds: _prefs.getInt('bombSeconds') ?? 20,
      bombLives: _prefs.getInt('bombLives') ?? 3,
      headsUpSeconds: _prefs.getInt('headsUpSeconds') ?? 60,
      eras: Era.fromMask(_prefs.getInt('eras') ?? Era.allMask),
      gender: gender,
    );
  }

  Future<void> saveConfig(TournamentConfig c) async {
    await _prefs.setStringList('teamNames', [for (final t in c.teams) t.name]);
    await _prefs.setStringList('teamColours', [for (final t in c.teams) '${t.colorIndex}']);
    await _prefs.setStringList('teamPlayers', [for (final t in c.teams) t.players.join(_sep)]);
    await _prefs.setStringList('modes', [for (final m in c.modes) m.name]);
    await _prefs.setString('length', c.length.name);
    await _prefs.setString('difficulty', c.difficulty.name);
    await _prefs.setInt('answerSecs', c.answerSeconds);
    await _prefs.setInt('bombSeconds', c.bombSeconds);
    await _prefs.setInt('bombLives', c.bombLives);
    await _prefs.setInt('headsUpSeconds', c.headsUpSeconds);
    await _prefs.setInt('eras', c.eraMask);
    await _prefs.setStringList('knownModes', [for (final m in GameModeId.values) if (m.playable) m.name]);
  }
}
