import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/analytics.dart';
import '../../core/app_services.dart';
import '../../core/app_settings.dart';
import '../../core/sound_service.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../domain/game_mode.dart';
import '../../domain/tournament.dart';
import '../../domain/warm_up_cup.dart';
import '../../games/game_screen_support.dart';
import '../../games/survival/survival_screen.dart';
import '../match_access.dart';
import '../match_flow.dart';
import 'setup_screen.dart';
import '../widgets/common.dart';

/// Games you can play on your own, in Solo Cup order.
const soloGames = [
  GameModeId.clubConnections,
  GameModeId.careerPath,
  GameModeId.pointless,
  GameModeId.checkout501,
  GameModeId.startingXi,
  GameModeId.ticTacToe,
  GameModeId.top10,
  GameModeId.hatTrick,
];

/// How each game is scored when you play it alone — all out of 100.
String soloScoring(GameModeId m) => switch (m) {
      GameModeId.clubConnections => '5 pairs. Right answers score, more for speed and rare picks.',
      GameModeId.careerPath => '5 careers. The fewer clubs you need, the more you score.',
      GameModeId.pointless => '3 categories, one answer each. The rarer your answer, the more you score.',
      GameModeId.checkout501 => 'Check out from 501 in as few darts as you can.',
      GameModeId.startingXi => 'Name as much of the XI as you can. 3 lives.',
      GameModeId.ticTacToe => 'Fill all nine squares in 3 minutes. Faster, with lives to spare, scores more.',
      GameModeId.top10 => 'Name as many of the ten as you can. 3 lives; 10 for each one.',
      GameModeId.hatTrick => '5 sets of three clubs. A point per club your player played for; all three scores most.',
      _ => '',
    };

/// The rules for each game played alone (the party rules talk about teams).
/// [n]: questions in the round.
List<String> soloRules(GameModeId m, {int n = 5}) => switch (m) {
      GameModeId.clubConnections => [
          'Two clubs appear. Name a player who has played for both.',
          '$n pairs, 30 seconds each, one answer. Wrong or out of time scores nothing.',
          'The quicker you answer, the more you score - and a rare pick, a player most people wouldn’t think of, earns a bonus.',
        ],
      GameModeId.careerPath => [
          'A player’s clubs appear one at a time, in career order. Name the player.',
          '$n careers, one answer each. Wrong or out of time scores nothing.',
          'The fewer clubs you need, the more you score - guess on the first club for full marks.',
        ],
      GameModeId.pointless => [
          'A category appears. Give one answer.',
          '3 categories. The rarer your answer, the more you score.',
        ],
      GameModeId.checkout501 => [
          'Start on 501. Name a player: their apps + goals come off.',
          'Over 180 is bust. Check out between 0 and −10 in as few darts as you can.',
        ],
      GameModeId.startingXi => [
          'A famous line-up with the names hidden. Name as many of the XI as you can.',
          '3 lives.',
        ],
      GameModeId.ticTacToe => [
          'Pick a square, then name a player who fits both its headers.',
          'One 3-minute clock for the whole grid - no clock on each answer. A player can only be named once.',
          'A wrong answer or a pass costs a life. 3 lives.',
          'Every square scores; finishing fast and keeping lives scores more. A perfect grid is 100.',
        ],
      GameModeId.top10 => [
          'Name as many of the ten as you can. Each one is worth 10.',
          'A wrong name costs a life. 3 lives.',
        ],
      GameModeId.hatTrick => [
          'Three clubs appear. Name one player: +1 for each club he played for.',
          'All three is a HAT-TRICK - full marks. There’s always at least one.',
          '5 sets. Lock in your points, or hold out for the hat-trick before the clock runs out.',
        ],
      _ => [soloScoring(m)],
    };

/// Play on your own: the real games, scored out of 100 each so personal
/// bests line up — one game, the Solo Cup (all six), or Survival.
class SoloScreen extends StatefulWidget {
  const SoloScreen({super.key});

  @override
  State<SoloScreen> createState() => _SoloScreenState();

  /// The free solo game: three hand-picked rounds, the same for everyone.
  /// Home's Play Solo button starts it straight away before buying.
  static Future<void> playFree(BuildContext context) async {
    final base = AppScope.read(context).settings.lastConfig();
    final config = TournamentConfig(
      teams: [TeamSetup(name: 'You', colorIndex: 0, players: const [])],
      difficulty: Difficulty.easy,
      modes: WarmUpCup.solo.games.toSet(),
      questionsPerRound: 3,
      answerSeconds: base.answerSeconds,
      bombLives: 3,
      rounds: WarmUpCup.solo.games.length,
      warmUp: true,
    );
    await SoloRun(config: config, games: WarmUpCup.solo.games, cup: true).start(context);
  }
}

class _SoloScreenState extends State<SoloScreen> {
  late Difficulty _difficulty = AppScope.read(context).settings.lastConfig().difficulty;
  late final Set<Era> _eras = {...AppScope.read(context).settings.lastConfig().eras};
  FootballGender _gender = FootballGender.men;

  // The run's results screen saves new bests after this screen's own
  // await has long returned (each game replaces the route before it), so
  // the tiles follow the settings instead.
  late final AppSettings _settings = AppScope.read(context).settings;

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _settings.addListener(_refresh);
  }

  @override
  void dispose() {
    _settings.removeListener(_refresh);
    super.dispose();
  }

  /// Starting XI and Top 10 are men's football only for now.
  List<GameModeId> get _games =>
      [for (final g in soloGames) if (g.hasWomensGame || _gender == FootballGender.men) g];

  /// The free solo taster: three hand-picked rounds, free and replayable.
  Future<void> _playTaster() => SoloScreen.playFree(context);

  Future<void> _play(List<GameModeId> games, {required bool cup}) async {
    if (!await MatchAccess.allowed(context) || !mounted) return;
    final base = AppScope.read(context).settings.lastConfig();
    final config = TournamentConfig(
      teams: [TeamSetup(name: 'You', colorIndex: 0, players: const [])],
      length: MatchLength.medium,
      difficulty: _difficulty,
      modes: games.toSet(),
      questionsPerRound: 5,
      answerSeconds: base.answerSeconds,
      bombSeconds: base.bombSeconds,
      bombLives: 3,
      eras: Set.of(_eras),
      gender: _gender,
      rounds: games.length,
    );
    await SoloRun(config: config, games: games, cup: cup).start(context);
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppScope.of(context).settings;
    final d = _difficulty.name;
    final cupBest = settings.soloBest('cup', d);
    final locked = !AppScope.of(context).fullGame;
    return Scaffold(
      appBar: AppBar(backgroundColor: Palette.pitch, title: Text('SOLO', style: AppText.headline(26))),
      body: PitchBackground(
        child: SafeArea(
          top: false,
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
            // Before buying: the free taster, three hand-picked rounds.
            if (locked) ...[
              _Card(
                color: Palette.gold,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    const Icon(Icons.card_giftcard_rounded, color: Palette.gold, size: 30),
                    const SizedBox(width: 8),
                    Expanded(child: Text('FREE SOLO GAME', style: AppText.headline(30, color: Palette.gold))),
                  ]),
                  const SizedBox(height: 4),
                  const Text('Three quick rounds: Club Connections, Career Path and Pack the Box.',
                      style: TextStyle(color: Palette.text, fontSize: 15, height: 1.35)),
                  const SizedBox(height: 12),
                  BigButton(label: 'Play the free solo game', icon: Icons.sports_soccer, onPressed: _playTaster),
                ]),
              ),
              const SizedBox(height: 18),
            ],
            // Solo Cup: the headline once bought; before that, one more
            // locked row so nothing competes with the free taster.
            if (locked) ...[
              Text('WITH THE FULL GAME', style: AppText.label(14, color: Palette.yellow)),
              const SizedBox(height: 8),
              _Card(
                color: Palette.yellow.withValues(alpha: 0.6),
                onTap: () => _play([..._games]..shuffle(), cup: true),
                child: Row(children: [
                  const Icon(Icons.emoji_events_rounded, color: Palette.yellow, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('SOLO CUP', style: AppText.headline(22, color: Palette.yellow)),
                      Text('All ${_games.length} games, one round each.', style: const TextStyle(color: Palette.muted, fontSize: 13)),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  const Icon(Icons.lock_rounded, color: Palette.muted, size: 20),
                ]),
              ),
              const SizedBox(height: 8),
            ] else
            _Card(
              color: Palette.yellow,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.emoji_events_rounded, color: Palette.yellow, size: 30),
                  const SizedBox(width: 8),
                  Expanded(child: Text('SOLO CUP', style: AppText.headline(30, color: Palette.yellow))),
                  if (cupBest > 0) Text('BEST $cupBest', style: AppText.label(15, color: Palette.text)),
                ]),
                const SizedBox(height: 4),
                Text('All ${_games.length} games, one round each. Every game is out of 100.',
                    style: const TextStyle(color: Palette.muted, fontSize: 14)),
                const SizedBox(height: 12),
                BigButton(
                  label: 'Play the Solo Cup',
                  icon: locked ? Icons.lock_rounded : Icons.sports_soccer,
                  onPressed: () => _play([..._games]..shuffle(), cup: true),
                ),
              ]),
            ),
            if (!locked) ...[
              const SizedBox(height: 18),
              Text('PICK A GAME', style: AppText.label(14, color: Palette.yellow)),
              const SizedBox(height: 8),
            ],
            for (final g in _games)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _GameTile(
                  mode: g,
                  locked: locked,
                  best: settings.soloBest(g.name, d),
                  onTap: () => _play([g], cup: false),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _Card(
                color: Palette.line,
                onTap: () async {
                  if (!await MatchAccess.allowed(context) || !context.mounted) return;
                  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SurvivalScreen()));
                  if (mounted) setState(() {});
                },
                child: Row(children: [
                  const Icon(Icons.favorite_rounded, color: Palette.danger, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('SURVIVAL', style: AppText.headline(22)),
                      const Text('Mixed questions until you run out of lives.',
                          style: TextStyle(color: Palette.muted, fontSize: 13)),
                    ]),
                  ),
                  if (locked)
                    const Icon(Icons.lock_rounded, color: Palette.muted, size: 20)
                  else if (settings.survivalBest(_gender) > 0)
                    Text('BEST ${settings.survivalBest(_gender)}', style: AppText.label(14, color: Palette.text)),
                ]),
              ),
            ),
            // Difficulty, football and eras don't apply to the fixed taster.
            if (!locked) ...[
            const SizedBox(height: 14),
            Text('DIFFICULTY', style: AppText.label(14, color: Palette.yellow)),
            const SizedBox(height: 8),
            SegmentedButton<Difficulty>(
              segments: [for (final x in Difficulty.values) ButtonSegment(value: x, label: Text(x.label))],
              selected: {_difficulty},
              onSelectionChanged: (s) => setState(() => _difficulty = s.first),
              showSelectedIcon: false,
            ),
            const Padding(
              padding: EdgeInsets.only(top: 6, left: 4),
              child: Text('Best scores are kept for each difficulty.', style: TextStyle(color: Palette.muted, fontSize: 13)),
            ),
            const SizedBox(height: 16),
            Text('FOOTBALL', style: AppText.label(14, color: Palette.yellow)),
            const SizedBox(height: 8),
            SegmentedButton<FootballGender>(
              segments: [for (final g in FootballGender.values) ButtonSegment(value: g, label: Text(g.label))],
              selected: {_gender},
              onSelectionChanged: (s) => setState(() => _gender = s.first),
              showSelectedIcon: false,
            ),
            const SizedBox(height: 16),
            Text('ERAS', style: AppText.label(14, color: Palette.yellow)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final e in Era.values)
                FilterChip(
                  label: Text(e.label),
                  selected: _eras.contains(e),
                  // at least one era must stay on
                  onSelected: (on) => setState(() {
                    if (on) {
                      _eras.add(e);
                    } else if (_eras.length > 1) {
                      _eras.remove(e);
                    }
                  }),
                ),
            ]),
            ],
          ]),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child, required this.color, this.onTap});
  final Widget child;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.black.withValues(alpha: 0.3),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: color, width: 1.5)),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(padding: const EdgeInsets.all(14), child: child),
        ),
      );
}

class _GameTile extends StatelessWidget {
  const _GameTile({required this.mode, required this.best, required this.onTap, this.locked = false});
  final GameModeId mode;
  final int best;
  final bool locked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _Card(
        color: mode.color.withValues(alpha: 0.6),
        onTap: onTap,
        child: Row(children: [
          Icon(mode.icon, color: mode.color, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(mode.soloTitle.toUpperCase(), style: AppText.headline(22, color: mode.color)),
              Text(soloScoring(mode), style: const TextStyle(color: Palette.muted, fontSize: 13)),
            ]),
          ),
          const SizedBox(width: 8),
          if (locked)
            const Icon(Icons.lock_rounded, color: Palette.muted, size: 20)
          else
            Text(best > 0 ? 'BEST $best' : 'PLAY', style: AppText.label(14, color: Palette.text)),
        ]),
      );
}

/// One solo session: the [games] in order (Pointless is three one-answer
/// categories), each scored out of 100, then the results.
class SoloRun {
  SoloRun({required this.config, required this.games, required this.cup});
  final TournamentConfig config;
  final List<GameModeId> games;
  final bool cup;

  static const pointlessCategories = 3;

  late final Tournament _t = Tournament(config);
  final Map<GameModeId, List<int>> _scores = {};

  /// Rounds to play: Pointless counts three times.
  late final List<GameModeId> _plan = [
    for (final g in games) ...List.filled(g == GameModeId.pointless ? pointlessCategories : 1, g),
  ];

  Future<void> start(BuildContext context) {
    Analytics.log('solo_start', {'free': config.warmUp, 'cup': cup, 'level': config.difficulty.name, 'games': games.length});
    return Navigator.of(context).push(_route(_next(0)));
  }

  Route<void> _route(Widget page) => MaterialPageRoute<void>(builder: (_) => page);

  /// Before each game: what it is and how it's scored (skipped between
  /// Pointless categories).
  Widget _next(int i) {
    final mode = _plan[i];
    final continuing = i > 0 && _plan[i - 1] == mode;
    if (continuing) return _game(i);
    return _SoloIntro(
      mode: mode,
      count: config.questionsPerRound,
      taster: config.warmUp,
      welcome: config.warmUp && i == 0,
      step: config.warmUp
          ? 'FREE SOLO GAME · ROUND ${games.indexOf(mode) + 1} OF ${games.length}'
          : cup
              ? 'GAME ${games.indexOf(mode) + 1} OF ${games.length}'
              : 'SOLO',
      onGo: (context) {
        Analytics.log('game_start', {'solo': true, 'free': config.warmUp, 'mode': mode.name});
        Navigator.of(context).pushReplacement(_route(_game(i)));
      },
    );
  }

  Widget _game(int i) {
    final mode = _plan[i];
    return Builder(
      builder: (context) => MatchFlow.gameFor(
        mode,
        RoundContext(
          tournament: _t,
          multiplier: 1,
          onComplete: (result) {
            final score = result.solo ?? 0;
            (_scores[mode] ??= []).add(score);
            // The score strip shows your running total — once per game (after
            // Pointless's last category), so the round count matches the run.
            final lastOfGame = i + 1 >= _plan.length || _plan[i + 1] != mode;
            if (lastOfGame) Analytics.log('game_end', {'solo': true, 'free': config.warmUp, 'mode': mode.name});
            if (lastOfGame) _t.recordRound(RoundResult(mode: mode, points: {0: scores[mode]!}), multiplier: 1);
            final nav = Navigator.of(context);
            if (i + 1 < _plan.length) {
              nav.pushReplacement(_route(_next(i + 1)));
            } else {
              nav.pushReplacement(_route(_SoloResults(run: this)));
            }
          },
        ),
      ),
    );
  }

  /// Screenshots: the results screen for a run with these [scores].
  @visibleForTesting
  Widget resultsFor(Map<GameModeId, int> scores) {
    for (final e in scores.entries) {
      _scores[e.key] = [e.value];
    }
    return _SoloResults(run: this);
  }

  /// Each game's score out of 100 (Pointless: the average of its categories).
  Map<GameModeId, int> get scores => {
        for (final e in _scores.entries) e.key: (e.value.reduce((a, b) => a + b) / e.value.length).round(),
      };
}

/// The free taster's "with your mates" line for each of its games: what
/// the party version adds that you can't get alone.
String? _withMates(GameModeId m) => switch (m) {
      GameModeId.clubConnections => 'With your mates: first to buzz answers. Get it wrong and they steal it.',
      GameModeId.careerPath => 'With your mates: buzz the moment you know him. Guess wrong and you’re locked out.',
      GameModeId.ticTacToe => 'With your mates it’s Noughts & Crosses: take turns, block their lines, steal their squares.',
      _ => null,
    };

class _MatesCard extends StatelessWidget {
  const _MatesCard(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.3), borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          const Icon(Icons.people_alt_rounded, color: Palette.gold),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 16, color: Palette.text))),
        ]),
      );
}

/// Before a solo game: its rules (folded away behind "Rules" once you've
/// played it alone before), then Kick off.
class _SoloIntro extends StatefulWidget {
  const _SoloIntro(
      {required this.mode, required this.step, required this.onGo, this.count = 5, this.taster = false, this.welcome = false});
  final GameModeId mode;
  final String step;
  final int count;

  /// The free taster: always the rules, and how it plays with mates.
  final bool taster;

  /// The free solo game's first round: say what it is before kick-off
  /// (in place of the step line and the mates card).
  final bool welcome;
  final void Function(BuildContext context) onGo;

  @override
  State<_SoloIntro> createState() => _SoloIntroState();
}

class _SoloIntroState extends State<_SoloIntro> {
  GameModeId get mode => widget.mode;
  String get _seenKey => 'solo_${mode.name}';
  late bool _showRules = widget.taster || !AppScope.read(context).settings.rulesSeen(_seenKey);

  @override
  Widget build(BuildContext context) => Scaffold(
        body: PitchBackground(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    icon: const Icon(Icons.close_rounded, color: Palette.muted),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
                // Rules and all: centred, and scaled down on a small phone
                // rather than overflowing.
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) => FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SizedBox(
                        width: box.maxWidth,
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                            if (widget.welcome)
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: Palette.gold.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: Palette.gold, width: 1.5),
                                ),
                                child: Column(children: [
                                  Text('FREE SOLO GAME', style: AppText.headline(22, color: Palette.gold)),
                                  const SizedBox(height: 4),
                                  const Text(
                                    'Three quick rounds to test your football knowledge. The full game has 10 different games to play solo or against your mates.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Palette.text, fontSize: 15, height: 1.35),
                                  ),
                                ]),
                              )
                            else
                              Text(widget.step, style: AppText.label(15, color: Palette.text)),
                            const SizedBox(height: 12),
                            Icon(mode.icon, color: mode.color, size: 56),
                            const SizedBox(height: 8),
                            Text(mode.soloTitle.toUpperCase(), textAlign: TextAlign.center, style: AppText.headline(44, color: mode.color)),
                            Text(mode.tagline, textAlign: TextAlign.center, style: const TextStyle(color: Palette.muted, fontSize: 16)),
                            const SizedBox(height: 20),
                            if (_showRules)
                              for (final (i, r) in soloRules(mode, n: widget.count).indexed)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    CircleAvatar(
                                        radius: 13,
                                        backgroundColor: mode.color,
                                        child: Text('${i + 1}', style: AppText.headline(15, color: Palette.pitchDeep))),
                                    const SizedBox(width: 12),
                                    Expanded(child: RuleText(r, style: const TextStyle(fontSize: 17, height: 1.4))),
                                  ]),
                                )
                            else
                              TextButton.icon(
                                onPressed: () => setState(() => _showRules = true),
                                icon: const Icon(Icons.menu_book_rounded, color: Palette.yellow),
                                label: Text('RULES', style: AppText.label(16, color: Palette.yellow)),
                              ),
                            if (widget.taster && !widget.welcome && _withMates(mode) != null) ...[
                              const SizedBox(height: 8),
                              _MatesCard(_withMates(mode)!),
                            ],
                        ]),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                BigButton(
                  label: 'Kick off',
                  icon: Icons.sports_soccer,
                  onPressed: () {
                    final s = AppScope.read(context);
                    s.sound.play(Sfx.whistle);
                    s.haptic(HapticStrength.medium);
                    s.settings.markRulesSeen(_seenKey);
                    widget.onGo(context);
                  },
                ),
              ]),
            ),
          ),
        ),
      );
}

/// Full time: each game's score, the total, and personal bests.
class _SoloResults extends StatefulWidget {
  const _SoloResults({required this.run});
  final SoloRun run;

  @override
  State<_SoloResults> createState() => _SoloResultsState();
}

class _SoloResultsState extends State<_SoloResults> {
  late final Map<GameModeId, int> _scores = widget.run.scores;
  final Map<String, int> _oldBests = {};
  final Set<String> _newBests = {};
  late final int _total = _scores.values.fold(0, (a, b) => a + b);

  @override
  void initState() {
    super.initState();
    final s = AppScope.read(context);
    final d = widget.run.config.difficulty.name;
    Analytics.log('solo_end', {'free': widget.run.config.warmUp, 'cup': widget.run.cup, 'score': _total});
    if (widget.run.config.warmUp) {
      // The free solo game keeps no bests - and once played, it's locked.
      s.settings.markFreeSoloPlayed();
      return;
    }
    for (final e in _scores.entries) {
      _oldBests[e.key.name] = s.settings.soloBest(e.key.name, d);
      if (s.settings.recordSolo(e.key.name, d, e.value)) _newBests.add(e.key.name);
    }
    if (widget.run.cup) {
      _oldBests['cup'] = s.settings.soloBest('cup', d);
      if (s.settings.recordSolo('cup', d, _total)) _newBests.add('cup');
    }
    if (_newBests.isNotEmpty) {
      s.sound.play(Sfx.fanfare);
      s.sound.play(Sfx.cheer);
    }
  }

  /// The free taster's end: no score (it's the same questions every time,
  /// so a number means nothing) - just the push to play it with mates, on
  /// one screen, scaled down to fit a small phone rather than scrolling.
  Widget _tasterEnd(BuildContext context) => Scaffold(
        body: PitchBackground(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Column(children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) => FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SizedBox(
                        width: box.maxWidth,
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Text('FULL TIME', style: AppText.label(16, color: Palette.yellow)),
                          const SizedBox(height: 14),
                          const SoloTasterEnd(),
                        ]),
                      ),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text('DONE', style: AppText.label(16, color: Palette.text)),
                ),
              ]),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    final cup = run.cup;
    final single = cup ? null : _scores.entries.first;
    final headline = cup ? _total : (single?.value ?? 0);
    final max = cup ? 100 * _scores.length : 100;
    final key = cup ? 'cup' : single!.key.name;
    final isNew = _newBests.contains(key);
    final oldBest = _oldBests[key] ?? 0;
    if (run.config.warmUp) return _tasterEnd(context);
    return Scaffold(
      body: PitchBackground(
        child: SafeArea(
          child: ListView(padding: const EdgeInsets.fromLTRB(20, 24, 20, 24), children: [
            Text(run.config.warmUp ? 'FREE SOLO GAME' : (cup ? 'SOLO CUP' : single!.key.soloTitle.toUpperCase()),
                textAlign: TextAlign.center, style: AppText.label(16, color: Palette.yellow)),
            const SizedBox(height: 8),
            Text('$headline', textAlign: TextAlign.center, style: AppText.headline(96, color: Palette.yellow)),
            Text(run.config.warmUp ? 'OUT OF $max' : 'OUT OF $max · ${run.config.difficulty.label.toUpperCase()}',
                textAlign: TextAlign.center, style: AppText.label(15, color: Palette.text)),
            const SizedBox(height: 10),
            if (!run.config.warmUp)
            Center(
              child: isNew
                  ? Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      decoration: BoxDecoration(color: Palette.gold, borderRadius: BorderRadius.circular(10)),
                      child: Text(oldBest > 0 ? 'NEW BEST! (WAS $oldBest)' : 'NEW BEST!',
                          style: AppText.headline(22, color: Palette.pitchDeep)),
                    )
                  : Text('BEST: $oldBest', style: AppText.headline(24, color: Palette.muted)),
            ),
            if (cup) ...[
              const SizedBox(height: 20),
              for (final e in _scores.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(children: [
                    Icon(e.key.icon, color: e.key.color),
                    const SizedBox(width: 10),
                    Expanded(child: Text(e.key.soloTitle.toUpperCase(), style: AppText.headline(20, color: e.key.color))),
                    if (_newBests.contains(e.key.name))
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Text('BEST!', style: AppText.label(13, color: Palette.gold)),
                      ),
                    Text('${e.value}', style: AppText.headline(28)),
                  ]),
                ),
            ],
            const SizedBox(height: 24),
            BigButton(
              label: 'Play again',
              icon: Icons.replay_rounded,
              onPressed: () {
                final nav = Navigator.of(context);
                nav.pop();
                SoloRun(config: run.config, games: [...run.games]..shuffle(), cup: run.cup).start(nav.context);
              },
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text('DONE', style: AppText.label(16, color: Palette.text)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The end of the free taster: what playing with mates adds, then start a
/// free game with them now, or send it to the group chat for later.
class SoloTasterEnd extends StatelessWidget {
  const SoloTasterEnd();

  static const _message = 'Fancy a game of Quizinho? It\u2019s a football quiz we play on our phones - '
      'buzzers, steals, bragging rights. Only one of us needs the app: https://quizinho.app';

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Palette.card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Palette.gold, width: 2),
          boxShadow: [BoxShadow(color: Palette.gold.withValues(alpha: 0.35), blurRadius: 16)],
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('THINK YOU KNOW BALL?', textAlign: TextAlign.center, style: AppText.headline(30, color: Palette.gold)),
          const Text('Now prove it against your mates.',
              textAlign: TextAlign.center, style: TextStyle(color: Palette.text, fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          for (final (icon, head, line) in const [
            (Icons.touch_app_rounded, 'EVERYONE GETS A BUZZER', 'Your mates join on their phones. No app needed.'),
            (Icons.swap_horiz_rounded, 'STEAL THE SHOW', 'Beat them to the buzzer. Steal their points.'),
            (Icons.casino_rounded, 'ANYTHING CAN HAPPEN', 'Wildcards, head-to-head battles and penalty shootouts.'),
            (Icons.emoji_events_rounded, 'BRAGGING RIGHTS ON THE LINE', 'One tournament. One winner. No excuses.'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, color: Palette.yellow, size: 24)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(head, style: AppText.headline(18, color: Palette.text)),
                    Text(line, style: const TextStyle(color: Palette.muted, fontSize: 14, height: 1.3)),
                  ]),
                ),
              ]),
            ),
          const SizedBox(height: 10),
          BigButton(
            label: 'Play free with mates',
            icon: Icons.groups_rounded,
            onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const SetupScreen())),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
              side: const BorderSide(color: Palette.yellow, width: 2),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: () => SharePlus.instance.share(ShareParams(text: _message)),
            icon: const Icon(Icons.send_rounded, color: Palette.yellow),
            label: Text('SEND TO THE GROUP CHAT', style: AppText.headline(18, color: Palette.yellow)),
          ),
        ]),
      );
}
