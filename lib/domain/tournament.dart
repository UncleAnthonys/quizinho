import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/models.dart';
import 'game_mode.dart';
import 'warm_up_cup.dart';

enum MatchLength {
  short(4, 'Short', '4 rounds · ~20 min'),
  medium(6, 'Medium', '6 rounds · ~35 min'),
  long(9, 'Long', '9 rounds · ~50 min');

  const MatchLength(this.rounds, this.label, this.description);
  final int rounds;
  final String label;
  final String description;

  static MatchLength fromName(String? n) =>
      MatchLength.values.firstWhere((m) => m.name == n, orElse: () => MatchLength.medium);
}

class TeamSetup {
  TeamSetup({required this.name, required this.colorIndex, List<String>? players})
      : players = players ?? [];
  String name;
  int colorIndex;

  /// Optional individual names. Enables face-offs and Player of the Match.
  final List<String> players;
}

/// Two (or more) named players going head to head, one per team.
class FaceOff {
  const FaceOff(this.players);

  /// team index → player name
  final Map<int, String> players;
  String nameFor(int team) => players[team] ?? '';
}

class PlayerScore {
  const PlayerScore(this.team, this.name, this.points);
  final int team;
  final String name;
  final int points;
}

class TournamentConfig {
  TournamentConfig({
    required this.teams,
    this.length = MatchLength.medium,
    this.difficulty = Difficulty.medium,
    Set<GameModeId>? modes,
    this.questionsPerRound = 3,
    this.answerSeconds = 15,
    this.bombSeconds = 20,
    this.bombLives = 3,
    this.headsUpSeconds = 60,
    Set<Era>? eras,
    this.gender = FootballGender.men,
    this.warmUp = false,
    this.rounds,
    this.careerRevealSeconds = 6,
  })  : modes = modes ?? {...GameModeId.concreteGames, GameModeId.wildcard},
        eras = (eras == null || eras.isEmpty) ? Era.values.toSet() : eras;

  final List<TeamSetup> teams;
  final MatchLength length;
  final Difficulty difficulty;

  /// Enabled wheel segments. May include [GameModeId.wildcard].
  final Set<GameModeId> modes;
  final int questionsPerRound;

  /// Solo play: how many games in the run (overrides [length]). Not saved.
  final int? rounds;

  /// Career Path: seconds between clubs. Not saved (the demo video shortens it).
  final double careerRevealSeconds;
  final int answerSeconds;
  final int bombSeconds;
  final int bombLives;
  final int headsUpSeconds;

  /// Eras the group wants questions from (all by default).
  final Set<Era> eras;
  int get eraMask => Era.maskOf(eras);

  /// Men's, women's or both — chosen on the home screen.
  final FootballGender gender;

  /// The free Warm-Up Cup: three fixed rounds of hand-picked challenges.
  final bool warmUp;

  /// The same teams in the Warm-Up Cup instead of the full game.
  TournamentConfig asWarmUp() => TournamentConfig(
        teams: teams,
        difficulty: Difficulty.easy,
        modes: WarmUpCup.group.games.toSet(),
        answerSeconds: answerSeconds,
        gender: FootballGender.men,
        warmUp: true,
      );
  int get genderMask => gender.mask;

  /// Women's-only drops games that have no women's questions yet.
  List<GameModeId> get enabledGames => GameModeId.concreteGames
      .where(modes.contains)
      .where((m) => gender != FootballGender.women || m.hasWomensGame)
      .toList();
}

/// Points a single round awarded, before any wildcard multiplier.
class RoundResult {
  RoundResult({required this.mode, required this.points, this.headline = '', this.solo});

  /// Nothing played — zero for everyone.
  factory RoundResult.empty(GameModeId mode, int teamCount) =>
      RoundResult(mode: mode, points: {for (var i = 0; i < teamCount; i++) i: 0});
  final GameModeId mode;

  /// team index → points earned this round
  final Map<int, int> points;
  final String headline;

  /// Solo play (one team): the round's score out of 100, the same scale for
  /// every game so personal bests line up.
  final int? solo;
}

enum TeaserStatus { open, solved, revealed }

/// Where the Half-Time Teaser is: shown at half-time, then open between
/// games until someone gets it, every team has had its one guess, or full time.
class TeaserState {
  TeaserState(this.id);
  final String id;
  TeaserStatus status = TeaserStatus.open;

  /// The half-time screen has been shown (from then on it's worth 3).
  bool halfTimeDone = false;

  /// Teams that have had their guess.
  final Set<int> lockedOut = {};
  int? winner;
  String winningAnswer = '';
  int points = 0;

  bool get isOpen => status == TeaserStatus.open;

  Map<String, Object?> toJson() => {
        'id': id,
        'status': status.name,
        'halfTimeDone': halfTimeDone,
        'lockedOut': lockedOut.toList(),
        'winner': winner,
        'answer': winningAnswer,
        'points': points,
      };

  static TeaserState? fromJson(Object? v) {
    if (v is! Map || v['id'] is! String) return null;
    return TeaserState(v['id'] as String)
      ..status = TeaserStatus.values.firstWhere((s) => s.name == v['status'], orElse: () => TeaserStatus.open)
      ..halfTimeDone = v['halfTimeDone'] == true
      ..lockedOut.addAll([for (final t in v['lockedOut'] as List? ?? const []) (t as num).toInt()])
      ..winner = (v['winner'] as num?)?.toInt()
      ..winningAnswer = '${v['answer'] ?? ''}'
      ..points = (v['points'] as num?)?.toInt() ?? 0;
  }
}

class RoundRecord {
  RoundRecord(this.mode, this.points, this.multiplier, this.headline);
  final GameModeId mode;
  final Map<int, int> points; // after multiplier
  final int multiplier;
  final String headline;
}

/// One evening's competition: teams, running scores, rounds played, and
/// which challenges have been used (so nothing repeats).
class Tournament extends ChangeNotifier {
  Tournament(this.config, {Random? random})
      : _random = random ?? Random(),
        scores = List<int>.filled(config.teams.length, 0);

  final TournamentConfig config;
  final Random _random;
  final List<int> scores;
  final List<RoundRecord> rounds = [];
  final Map<GameModeId, Set<String>> _used = {};
  GameModeId? _lastGame;

  /// Phone lying flat between players: buzzer games draw sideways with a
  /// buzzer at each end. Chosen once, sticks for the match.
  bool _tableMode = false;
  bool get tableMode => _tableMode;
  set tableMode(bool on) {
    _tableMode = on;
    notifyListeners();
  }

  /// "team|name" → points scored personally (face-offs, bomb turns).
  final Map<String, int> _playerPoints = {};

  /// "team|name" → times picked, so face-offs rotate fairly.
  final Map<String, int> _picks = {};
  final Map<int, int> _turnIndex = {};

  /// Share of buzzer questions played as face-offs when names are set.
  static const double faceOffChance = 0.5;

  int get teamCount => config.teams.length;
  String teamName(int i) => config.teams[i].name;
  int get roundNumber => rounds.length + 1;
  int get totalRounds => config.rounds ?? (config.warmUp ? WarmUpCup.of(teamCount).games.length : config.length.rounds);
  bool get isFinished => rounds.length >= totalRounds;
  bool get isFinalRound => rounds.length == totalRounds - 1;

  // ---- the Half-Time Teaser -------------------------------------------------

  /// This match's teaser, picked at kick-off (the Warm-Up Cup always has the
  /// same one). Null = none (solo, women's-only).
  TeaserState? teaser;

  /// Whether this match gets a teaser at all.
  bool get wantsTeaser =>
      teamCount > 1 && config.rounds == null && config.gender != FootballGender.women;

  /// Half-time comes after this many rounds (3 of 6, 2 of 4, 4 of 9).
  int get halfTimeAfter => max(1, totalRounds ~/ 2);

  /// The round just played was the last of the first half.
  bool get teaserDue => teaser != null && !teaser!.halfTimeDone && rounds.length >= halfTimeAfter && !isFinished;

  /// Between games: still there to be had, for 3.
  bool get teaserOpen => teaser != null && teaser!.halfTimeDone && teaser!.isOpen;

  /// The teaser can't be found any more (the bank's changed since kick-off):
  /// carry on without one rather than show an empty teaser.
  void dropTeaser() {
    if (teaser == null) return;
    teaser = null;
    notifyListeners();
  }

  /// A team got the teaser.
  void awardTeaser(int team, int points, String answer) {
    final s = teaser;
    if (s == null || !s.isOpen) return;
    scores[team] += points;
    s
      ..status = TeaserStatus.solved
      ..winner = team
      ..winningAnswer = answer
      ..points = points;
    notifyListeners();
  }

  // ---- saving, so a match survives the app being closed --------------------

  /// Everything needed to carry on this match later.
  Map<String, Object?> toJson() => {
        'config': {
          'teams': [
            for (final t in config.teams) {'name': t.name, 'color': t.colorIndex, 'players': t.players},
          ],
          'length': config.length.name,
          'difficulty': config.difficulty.name,
          'modes': [for (final m in config.modes) m.name],
          'questionsPerRound': config.questionsPerRound,
          'answerSeconds': config.answerSeconds,
          'bombSeconds': config.bombSeconds,
          'bombLives': config.bombLives,
          'headsUpSeconds': config.headsUpSeconds,
          'eras': config.eraMask,
          'gender': config.gender.name,
          'warmUp': config.warmUp,
        },
        'scores': scores,
        'rounds': [
          for (final r in rounds)
            {
              'mode': r.mode.name,
              'points': {for (final e in r.points.entries) '${e.key}': e.value},
              'multiplier': r.multiplier,
              'headline': r.headline,
            },
        ],
        'used': {for (final e in _used.entries) e.key.name: e.value.toList()},
        'seenPlayers': seenPlayers.toList(),
        'seenClubs': seenClubs.toList(),
        'lastGame': _lastGame?.name,
        'tableMode': _tableMode,
        'playerPoints': _playerPoints,
        'picks': _picks,
        'turnIndex': {for (final e in _turnIndex.entries) '${e.key}': e.value},
        'holds': _holds,
        if (teaser != null) 'teaser': teaser!.toJson(),
        if (penaltyWinner != null) 'pens': {'winner': penaltyWinner, 'goals': {for (final e in penaltyGoals.entries) '${e.key}': e.value}},
      };

  /// A match saved with [toJson]; null if it can't be read.
  static Tournament? fromJson(Map<String, Object?> j, {Random? random}) {
    try {
      final c = j['config']! as Map;
      final config = TournamentConfig(
        teams: [
          for (final t in c['teams'] as List)
            TeamSetup(
              name: '${(t as Map)['name']}',
              colorIndex: (t['color'] as num).toInt(),
              players: [for (final p in t['players'] as List) '$p'],
            ),
        ],
        length: MatchLength.fromName(c['length'] as String?),
        difficulty: Difficulty.fromName(c['difficulty'] as String?),
        modes: {for (final m in c['modes'] as List) if (GameModeId.fromName('$m') case final g?) g},
        questionsPerRound: (c['questionsPerRound'] as num).toInt(),
        answerSeconds: (c['answerSeconds'] as num).toInt(),
        bombSeconds: (c['bombSeconds'] as num).toInt(),
        bombLives: (c['bombLives'] as num).toInt(),
        headsUpSeconds: (c['headsUpSeconds'] as num).toInt(),
        eras: Era.fromMask((c['eras'] as num).toInt()),
        gender: FootballGender.fromName(c['gender'] as String?),
        warmUp: c['warmUp'] == true,
      );
      final t = Tournament(config, random: random);
      final sc = j['scores'] as List;
      for (var i = 0; i < t.scores.length && i < sc.length; i++) {
        t.scores[i] = (sc[i] as num).toInt();
      }
      for (final r in j['rounds'] as List) {
        final m = r as Map;
        final mode = GameModeId.fromName('${m['mode']}');
        if (mode == null) continue;
        t.rounds.add(RoundRecord(
          mode,
          {for (final e in (m['points'] as Map).entries) int.parse('${e.key}'): (e.value as num).toInt()},
          (m['multiplier'] as num).toInt(),
          '${m['headline'] ?? ''}',
        ));
      }
      for (final e in (j['used'] as Map? ?? const {}).entries) {
        final mode = GameModeId.fromName('${e.key}');
        if (mode != null) t._used[mode] = {for (final id in e.value as List) '$id'};
      }
      t._lastGame = j['lastGame'] == null ? null : GameModeId.fromName('${j['lastGame']}');
      t.noteSeen(
        players: [for (final id in (j['seenPlayers'] as List?) ?? const []) '$id'],
        clubs: [for (final id in (j['seenClubs'] as List?) ?? const []) '$id'],
      );
      t._tableMode = j['tableMode'] == true;
      Map<String, int> counts(Object? v) => {for (final e in (v as Map? ?? const {}).entries) '${e.key}': (e.value as num).toInt()};
      t._playerPoints.addAll(counts(j['playerPoints']));
      t._picks.addAll(counts(j['picks']));
      t._holds.addAll(counts(j['holds']));
      t.teaser = TeaserState.fromJson(j['teaser']);
      if (j['pens'] case final Map pens) {
        t.penaltyWinner = (pens['winner'] as num?)?.toInt();
        t.penaltyGoals = {
          for (final e in ((pens['goals'] as Map?) ?? const {}).entries) int.parse('${e.key}'): (e.value as num).toInt(),
        };
      }
      for (final e in counts(j['turnIndex']).entries) {
        t._turnIndex[int.parse(e.key)] = e.value;
      }
      return t;
    } catch (_) {
      return null;
    }
  }

  Set<String> usedIds(GameModeId mode) => _used.putIfAbsent(mode, () => <String>{});
  void markUsed(GameModeId mode, String id) => usedIds(mode).add(id);

  /// Players who've come up this match, in any game - named by anyone, or
  /// the answer to a question (a career, a hat-trick, the teaser's) - and the
  /// clubs that have been asked about. Later questions steer away from them:
  /// the same player game after game (Forlán in the teaser, the grid and
  /// Club Connections) felt like a repeat.
  final Set<String> seenPlayers = {};
  final Set<String> seenClubs = {};

  void noteSeen({Iterable<String> players = const [], Iterable<String> clubs = const []}) {
    seenPlayers.addAll(players);
    seenClubs.addAll(clubs);
  }

  /// How much a question would repeat this match: 10 for each of its key
  /// players already seen, 1 for each club.
  double repeats({Iterable<String> players = const [], Iterable<String> clubs = const []}) =>
      10.0 * players.where(seenPlayers.contains).length + clubs.where(seenClubs.contains).length;

  /// Face-offs need at least one named player in every team.
  bool get hasPlayerNames => config.teams.every((t) => t.players.isNotEmpty);

  /// Every team is one person (a 1 v 1, names added for phone buzzers):
  /// face-offs and Player of the Match would just repeat the team result.
  bool get everyTeamSolo => config.teams.every((t) => t.players.length <= 1);

  static String _key(int team, String name) => '$team|$name';

  /// Least-picked player in [team] (random among ties); records the pick.
  String _pickPlayer(int team) {
    final names = config.teams[team].players;
    final fewest = names.map((n) => _picks[_key(team, n)] ?? 0).reduce(min);
    final options = names.where((n) => (_picks[_key(team, n)] ?? 0) == fewest).toList();
    final name = options[_random.nextInt(options.length)];
    _picks[_key(team, name)] = fewest + 1;
    return name;
  }

  /// Roll for a face-off on the next buzzer question. Null = whole-team question.
  FaceOff? maybeFaceOff() {
    if (!hasPlayerNames || everyTeamSolo || _random.nextDouble() >= faceOffChance) return null;
    return FaceOff({for (var t = 0; t < teamCount; t++) t: _pickPlayer(t)});
  }

  /// Next player in [team] for turn-based games, cycling in order. Null if no names.
  String? nextTurnPlayer(int team) {
    final names = config.teams[team].players;
    if (names.isEmpty) return null;
    final i = _turnIndex[team] ?? 0;
    _turnIndex[team] = i + 1;
    return names[i % names.length];
  }

  final Map<String, int> _holds = {};

  /// Who holds the phone next (Heads Up): random, but nobody goes twice until
  /// everyone in the team has had a go. Null if no names.
  String? fairRandomPlayer(int team) {
    final names = config.teams[team].players;
    if (names.isEmpty) return null;
    final fewest = names.map((n) => _holds[_key(team, n)] ?? 0).reduce(min);
    final options = names.where((n) => (_holds[_key(team, n)] ?? 0) == fewest).toList();
    final name = options[_random.nextInt(options.length)];
    _holds[_key(team, name)] = fewest + 1;
    return name;
  }

  void creditPlayer(int team, String name, int points) {
    if (name.isEmpty || points <= 0) return;
    _playerPoints[_key(team, name)] = (_playerPoints[_key(team, name)] ?? 0) + points;
  }

  /// Individual scores, best first.
  List<PlayerScore> get playerTable {
    final list = [
      for (final e in _playerPoints.entries)
        PlayerScore(int.parse(e.key.split('|').first), e.key.substring(e.key.indexOf('|') + 1), e.value),
    ]..sort((a, b) => b.points.compareTo(a.points));
    return list;
  }

  /// Wheel segments shown to players (enabled games, plus wildcard if on).
  List<GameModeId> get wheelSegments {
    final games = config.enabledGames;
    final segs = <GameModeId>[...games];
    if (config.modes.contains(GameModeId.wildcard) && games.isNotEmpty) segs.add(GameModeId.wildcard);
    return segs.isEmpty ? GameModeId.concreteGames : segs;
  }

  /// Picks where the wheel lands. Avoids the same game twice in a row when
  /// there is a choice, and never opens a match on the double-points wildcard.
  GameModeId spin() {
    if (config.warmUp) {
      final games = WarmUpCup.of(teamCount).games;
      return games[min(rounds.length, games.length - 1)];
    }
    var segs = wheelSegments;
    if (rounds.isEmpty && segs.length > 1) segs = segs.where((m) => m != GameModeId.wildcard).toList();
    final options = _fresh(segs);
    final pick = options[_random.nextInt(options.length)];
    if (pick != GameModeId.wildcard) _lastGame = pick;
    return pick;
  }

  /// The real game behind a wildcard.
  GameModeId resolveWildcard() {
    final games = config.enabledGames.isEmpty ? GameModeId.concreteGames : config.enabledGames;
    final options = _fresh(games);
    final pick = options[_random.nextInt(options.length)];
    _lastGame = pick;
    return pick;
  }

  /// [games] not played yet this match (the wildcard always stays in); once
  /// they've all been played, anything but the last one.
  List<GameModeId> _fresh(List<GameModeId> games) {
    final played = {for (final r in rounds) r.mode, if (_lastGame != null) _lastGame!};
    final unplayed = [for (final m in games) if (m == GameModeId.wildcard || !played.contains(m)) m];
    if (unplayed.any((m) => m != GameModeId.wildcard)) return unplayed;
    final notLast = [for (final m in games) if (m != _lastGame) m];
    return notLast.isEmpty ? games : notLast;
  }

  void recordRound(RoundResult result, {int multiplier = 1}) {
    final applied = <int, int>{};
    result.points.forEach((team, pts) {
      final p = pts * multiplier;
      scores[team] += p;
      applied[team] = p;
    });
    rounds.add(RoundRecord(result.mode, applied, multiplier, result.headline));
    notifyListeners();
  }

  /// Team indices, best first. Ties keep setup order.
  List<int> get standings {
    final idx = List<int>.generate(teamCount, (i) => i);
    idx.sort((a, b) {
      final c = scores[b].compareTo(scores[a]);
      return c != 0 ? c : a.compareTo(b);
    });
    return idx;
  }

  /// A drawn match settled on penalties: the winner, and every team's goals.
  int? penaltyWinner;
  Map<int, int> penaltyGoals = {};

  /// Level at the top at full time (penalties can settle it).
  bool get drawn => teamCount > 1 && leaders.length > 1;

  /// Who won the match: the leaders, or the penalty winner.
  List<int> get champions => penaltyWinner != null ? [penaltyWinner!] : leaders;

  /// "4–2": the winner's penalties first, then the best of the rest.
  String? get penaltyScore {
    final w = penaltyWinner;
    if (w == null) return null;
    final rest = [for (final e in penaltyGoals.entries) if (e.key != w) e.value];
    return '${penaltyGoals[w] ?? 0}–${rest.isEmpty ? 0 : rest.reduce(max)}';
  }

  /// All teams sharing the top score (more than one = a draw).
  List<int> get leaders {
    final top = scores.reduce(max);
    return [for (var i = 0; i < teamCount; i++) if (scores[i] == top) i];
  }
}
