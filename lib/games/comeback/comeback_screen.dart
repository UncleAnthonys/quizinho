import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../core/app_services.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/question_history.dart';
import '../../domain/player_index.dart';
import '../../ui/screens/setup_screen.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/player_picker.dart';
import '../career_path/career_path_screen.dart' show CareerTrail;
import '../club_connections/club_connections_screen.dart' show ClubsCard;
import '../hat_trick/hat_trick_screen.dart' show HatTrickCard;
import '../starting_xi/starting_xi_screen.dart' show XiFormation;
import 'comeback_match.dart';

/// One attack's question: what to show, how to judge an answer, and the
/// corner that follows a big chance.
class _Question {
  _Question({
    required this.kind,
    required this.id,
    required this.ask,
    required this.scoring,
    required this.view,
    required this.index,
    required this.judge,
    required this.answers,
  });
  final AttackKind kind;

  /// The question's id (for Keeper Up's hit rate).
  final String id;

  /// The instruction, big ("NAME A PLAYER WHO PLAYED FOR ALL 3"), and how
  /// it scores, small ("3 = GOAL · 2 = CORNER").
  final String ask;
  final String scoring;

  /// The question; [compact] while the keyboard's up.
  final Widget Function(double answered, bool compact) view;
  final PlayerIndex index;

  /// (outcome, rare, perfect).
  final (Outcome, bool, bool) Function(Player p, double answered) judge;

  /// The right answers (best first), shown when you miss - (title, names).
  final (String, List<String>) Function() answers;

}

/// THE COMEBACK - the free daily game (see [ComebackMatch]).
class ComebackScreen extends StatefulWidget {
  const ComebackScreen({super.key, this.match, this.practice = false});

  /// Another day's match, for practice: never saved to the season.
  final bool practice;

  /// Today's match unless given (the screenshots give one).
  final ComebackMatch? match;

  @override
  State<ComebackScreen> createState() => _ComebackScreenState();
}

class _ComebackScreenState extends State<ComebackScreen> with SingleTickerProviderStateMixin {
  late final AppServices s = AppScope.read(context);
  late final ComebackMatch m = widget.match ?? ComebackMatch(day: comebackDay(DateTime.now()));
  late final Ticker _ticker = createTicker(_onFrame);
  final _watch = Stopwatch();
  Duration _last = Duration.zero;
  _Question? _q;
  ClubConnection? _save;
  ClubConnection? _corner; // a corner: its own quick question

  /// The right answers, after a miss: (title, names).
  (String, List<String>)? _reveal;

  (String, List<String>) _saveAnswers() => _pairAnswers(_save!);

  (String, List<String>) _pairAnswers(ClubConnection c) {
    return (
      c.answerIds.length == 1 ? 'THE ONLY ANSWER' : '${c.answerIds.length} RIGHT ANSWERS',
      [for (final id in c.answerIds) s.repo.players.byId(id)?.name ?? id]..sort(),
    );
  }
  bool _loading = false;
  final _rng = Random();
  final Map<AttackKind, Set<String>> _used = {};
  final Set<String> _usedSaves = {};
  String _line = '';

  @override
  void initState() {
    super.initState();
    m.addListener(_changed);
    _watch.start();
    _ticker.start();
  }

  /// Every frame: the clock moves smoothly (only the clock redraws - see
  /// [_Ticking]). Real time, so leaving the tab doesn't stop it.
  void _onFrame(Duration _) {
    final now = _watch.elapsed;
    final dt = (now - _last).inMicroseconds / 1e6;
    _last = now;
    if (dt > 0 && m.tick(dt)) _timeUp();
  }

  /// Rebuilds [build] as the clock ticks - and nothing else.
  Widget _ticking(Widget Function() build) =>
      ValueListenableBuilder<double>(valueListenable: m.time, builder: (_, __, ___) => build());

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _ticker.dispose();
    m.removeListener(_changed);
    m.dispose();
    super.dispose();
  }

  // ---- the day's record ----------------------------------------------------

  Map<String, Object?> get _record {
    try {
      return Map<String, Object?>.from(jsonDecode(s.settings.comeback ?? '{}') as Map);
    } catch (_) {
      return {};
    }
  }

  bool get _playedToday => _record['day'] == m.day;

  void _saveResult() {
    final r = _record;
    if (widget.practice || r['day'] == m.day) return; // a replay or practice doesn't count
    final season = Map<String, Object?>.from((r['season'] as Map?) ?? const {});
    int n(String k) => (season[k] as num?)?.toInt() ?? 0;
    season['p'] = n('p') + 1;
    season[m.result.toLowerCase()] = n(m.result.toLowerCase()) + 1;
    season['gf'] = n('gf') + m.us;
    season['ga'] = n('ga') + m.them;
    s.settings.comeback = jsonEncode({'day': m.day, 'score': '${m.us}–${m.them}', 'result': m.result, 'season': season});
  }

  // ---- questions ------------------------------------------------------------

  Set<String> _usedFor(AttackKind k) => _used.putIfAbsent(k, () => <String>{});
  int _fame(Player p) => p.fame;

  /// Today's pick for this slot: the same for everyone who plays today (same
  /// route, same data) - at the route's level, then easier, then any.
  Future<T?> _daily<T>(Difficulty d, int seed, Future<T?> Function(Set<int>? levels, int seed) pick) async =>
      await pick(d.allowedLevels, seed) ?? await pick(d.atMostLevels, seed) ?? await pick(null, seed);

  /// Every answer to this match's Club Connections so far: the next pair
  /// mustn't share one (Hull + Man United, then Leicester + Sheffield United
  /// would both be Harry Maguire).
  final _answeredBefore = <String>{};

  Future<ClubConnection?> _freshConnection(Difficulty d, int seed) async {
    final repo = AppScope.of(context).repo;
    final skip = <String>{};
    ClubConnection? first;
    for (var i = 0; i < 8; i++) {
      final c = await _daily(d, seed + i * 7919,
          (l, sd) => repo.pickClubConnection(eras: _eras, levels: l, exclude: {..._usedFor(AttackKind.connections), ...skip}, seed: sd));
      if (c == null) return first;
      first ??= c;
      if (!c.answerIds.any(_answeredBefore.contains)) return c;
      skip.add(c.id);
    }
    return first;
  }

  /// Keeper Up's pick: today's first one at [levels] that [accept]s - very
  /// hard but gettable (about 1 in 3 should get it).
  Future<T?> _keeperPick<T>(Set<int> levels, int seed, Set<String> used,
      Future<T?> Function(Set<int> levels, Set<String> exclude, int seed) pick,
      String Function(T) id, bool Function(T) accept) async {
    final rejected = <String>{};
    for (var i = 0; i < 120; i++) {
      final t = await pick(levels, {...used, ...rejected}, seed + i * 7919);
      if (t == null) return null;
      if (accept(t)) return t;
      rejected.add(id(t));
    }
    return null;
  }

  /// Keeper Up's Club Connections: a British club, and 3-8 answers (Marseille
  /// / Middlesbrough, not Pisa / Spezia or QPR / Spurs).
  static bool _gettable(ClubConnection c) =>
      (c.clubA.country == 'GBR' || c.clubB.country == 'GBR') && c.answerIds.length >= 3 && c.answerIds.length <= 8;

  static Set<int>? _three(Set<int>? l) => l == null ? null : {for (final v in l) v > 3 ? 3 : v};

  /// [slot]: 0 the attack, 1 a Super Sub's swap, 2 the save after it.
  int _seed(int slot) => m.day * 1000 + m.attackNo * 10 + slot;

  Future<_Question?> _make(AttackKind kind, Difficulty d, int seed, {bool keeper = false}) async {
    final repo = s.repo;
    final history = s.challenges.history;
    final base = s.repo.players;
    switch (kind) {
      case AttackKind.hatTrick:
        final set0 =
            await _daily(d, seed, (l, sd) => repo.pickHatTrick(eras: _eras, levels: _three(l), exclude: _usedFor(kind), seed: sd));
        if (set0 == null) return null;
        _usedFor(kind).add(set0.id);
        history.add('hattrick', set0.id);
        final (set, extras) = (await s.hatTrickRosters).fill(set0);
        final names = [for (final c in set.clubs) c.name];
        final index = extras.isEmpty ? base : PlayerIndex.extended(base, extras);
        return _Question(
          kind: kind,
          id: set0.id,
          ask: 'NAME A PLAYER WHO PLAYED FOR ALL 3 CLUBS',
          scoring: 'ALL 3 = ⭐ TOP ANSWER, +2 MIN INJURY TIME · 2 OF THE 3 STILL COUNTS',
          view: (_, compact) => HatTrickCard(clubs: names, compact: compact, points: false),
          answers: () {
            final names = [for (final id in set.heroes) (index.byId(id)?.name ?? id)]..sort();
            return names.isNotEmpty
                ? (names.length == 1 ? 'THE HAT-TRICK ANSWER' : 'THE HAT-TRICK ANSWERS', names)
                : ('PLAYED FOR TWO OF THEM', [for (final id in set.twos) index.byId(id)?.name ?? id]..sort());
          },
          index: index,
          judge: (p, _) {
            final hits = set.hits(p.id);
            final o = [Outcome.counter, Outcome.possession, Outcome.bigChance, Outcome.goal][hits];
            return (o, hits > 0 && hits < 3 && _fame(p) <= 2, hits == 3);
          },
        );
      case AttackKind.connections:
        final c = (keeper
                ? await _keeperPick({3, 4}, seed, _usedFor(kind),
                    (l, ex, sd) => repo.pickClubConnection(eras: _eras, levels: l, exclude: ex, seed: sd), (c) => c.id, _gettable)
                : null) ??
            await _freshConnection(d, seed);
        if (c == null) return null;
        _usedFor(kind).add(c.id);
        _answeredBefore.addAll(c.answerIds);
        history.add('conn', c.id);
        return _Question(
          kind: kind,
          id: c.id,
          ask: 'NAME A PLAYER WHO PLAYED FOR BOTH CLUBS',
          scoring: '⭐ A RARE NAME',
          view: (_, compact) => ClubsCard(a: c.clubA.name, b: c.clubB.name, compact: compact),
          answers: () => (
                c.answerIds.length == 1 ? 'THE ONLY ANSWER' : '${c.answerIds.length} RIGHT ANSWERS',
                [for (final id in c.answerIds) base.byId(id)?.name ?? id]..sort(),
              ),
          index: base,
          judge: (p, _) {
            final right = c.answerIds.contains(p.id);
            return (right ? Outcome.bigChance : Outcome.counter, right && _fame(p) <= 3, false);
          },
        );
      case AttackKind.top10:
        final bank = await s.top10;
        final list = bank.pick(difficulty: d, history: QuestionHistory(), random: Random(seed));
        if (list == null) return null;
        return _Question(
          kind: kind,
          id: list.id,
          ask: list.prompt.toUpperCase(),
          scoring: 'NAME ANY OF THE TOP 10 · ⭐ A TOP 3 ANSWER',
          view: (_, __) => const SizedBox.shrink(), // the ask is the question
          answers: () => ('THE TEN', [for (final e in list.entries) '${e.rank}. ${e.name}']),
          index: base,
          judge: (p, _) {
            final i = list.indexOf(p.id);
            if (i == null) return (Outcome.counter, false, false);
            return (i < 3 ? Outcome.goal : Outcome.bigChance, false, i < 3);
          },
        );
      case AttackKind.career:
        final cp = await _daily(d, seed, (l, sd) => repo.pickCareerPath(eras: _eras, levels: l, exclude: _usedFor(kind), seed: sd));
        if (cp == null) return null;
        _usedFor(kind).add(cp.id);
        history.add('career', cp.id);
        int shown(double t) => min(cp.spells.length, 1 + (t / 3).floor());
        return _Question(
          kind: kind,
          id: cp.id,
          ask: 'WHOSE CAREER IS THIS?',
          scoring: 'A NEW CLUB EVERY 3 SECONDS · ⭐ NAME HIM ON THE FIRST CLUB',
          view: (t, compact) => CareerTrail(spells: cp.spells, shown: shown(t), highlight: shown(t) - 1, maxHeight: compact ? 90 : 220),
          answers: () => ('IT WAS', [cp.player.name]),
          index: base,
          judge: (p, t) => p.id == cp.player.id ? (Outcome.goal, false, shown(t) == 1) : (Outcome.counter, false, false),
        );
      case AttackKind.xi:
        final match = await _daily(d, seed, (l, sd) => repo.pickMatch(eras: _eras, levels: l, exclude: _usedFor(kind), seed: sd));
        if (match == null) return null;
        _usedFor(kind).add(match.id);
        history.add('match', match.id);
        // Who's hidden goes with the route: the best-known four on easy, the
        // least-known on hard (Alli, not Kane), a mix on medium.
        final outfield = [for (final l in match.lineup) if (l.position != 'GK') l]..shuffle(Random(seed));
        int fame(LineupSlot l) => base.byId(l.playerId)?.fame ?? 0;
        if (d == Difficulty.easy) outfield.sort((a, b) => fame(b).compareTo(fame(a)));
        if (d == Difficulty.hard || d == Difficulty.expert) outfield.sort((a, b) => fame(a).compareTo(fame(b)));
        final hidden = {for (final l in outfield.take(4)) l.playerId};
        return _Question(
          kind: kind,
          id: match.id,
          ask: 'NAME A PLAYER MISSING FROM THIS XI',
          scoring: '⭐ A RARE NAME',
          view: (_, compact) => _MissingXi(match: match, hidden: hidden, compact: compact),
          answers: () => (
                'THE MISSING MEN',
                [for (final l in match.lineup) if (hidden.contains(l.playerId)) l.playerName],
              ),
          index: base,
          judge: (p, _) {
            final right = hidden.contains(p.id);
            return (right ? Outcome.bigChance : Outcome.counter, right && _fame(p) <= 2, false);
          },
        );
    }
  }

  Future<void> _attack(AttackRoute route) async {
    if (_loading) return;
    setState(() => _loading = true);
    final keeper = route == AttackRoute.keeperUp;
    // Keeper Up is always Club Connections: one name, right or wrong - no
    // "two out of three" half-answers.
    var q = await _make(keeper ? AttackKind.connections : m.nextKind, route.difficulty, _seed(0), keeper: keeper);
    for (final k in AttackKind.values) {
      if (q != null) break;
      q = await _make(k, route.difficulty, _seed(0), keeper: keeper);
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _q = q;
      _reveal = null;
      _line = '';
    });
    if (q != null) m.attackWith(route);
  }

  Future<void> _superSub() async {
    final q = _q;
    final route = m.route;
    if (q == null || route == null || m.subUsed) return;
    final next = await _make(q.kind, route.difficulty, _seed(1)) ??
        await _make(AttackKind.connections, route.difficulty, _seed(1));
    if (!mounted || next == null) return;
    setState(() => _q = next);
    m.substitute();
  }

  void _answered(Player p) {
    final q = _q;
    if (q == null && m.phase != ComebackPhase.defend) return;
    switch (m.phase) {
      case ComebackPhase.attack:
        final (o, rare, perfect) = q!.judge(p, m.answerSeconds);
        m.attackResult(o, rare: rare, perfect: perfect, answer: p.name, star: perfect
            ? switch (q.kind) {
                AttackKind.top10 => 'Top 3 answer',
                AttackKind.hatTrick => 'All three clubs',
                AttackKind.career => 'Named on the first club',
                _ => 'Top answer',
              }
            : 'Rare name');
        final missed = o == Outcome.counter || o == Outcome.possession;
        _reveal = missed ? q.answers() : null;
        _line = _pick(switch (m.lastOutcome!) {
          Outcome.goal => _goalLines(),
          Outcome.bigChance => _cornerLines,
          Outcome.possession => m.passes > 0 ? _passLines : _possessionLines,
          Outcome.counter => m.route == AttackRoute.buildUp ? _lostLines : _counterLines,
        });
      case ComebackPhase.corner:
        final scored = _corner?.answerIds.contains(p.id) ?? false;
        m.cornerResult(scored, answer: p.name);
        _reveal = scored || _corner == null ? null : _pairAnswers(_corner!);
        _line = _pick(scored ? _goalLines() : _clearedLines);
      case ComebackPhase.defend:
        final saved = _save?.answerIds.contains(p.id) ?? false;
        _reveal = saved || _save == null ? null : _saveAnswers();
        m.defendResult(saved);
        _line = _pick(saved ? _saveLines : _concededLines);
      default:
        return;
    }
  }

  void _timeUp() {
    switch (m.phase) {
      case ComebackPhase.attack:
        _reveal = _q?.answers();
        m.attackResult(Outcome.counter);
        _line = 'Too long on the ball!';
      case ComebackPhase.corner:
        _reveal = _corner == null ? null : _pairAnswers(_corner!);
        m.cornerResult(false);
        _line = 'Took too long - saved.';
      case ComebackPhase.defend:
        _reveal = _save == null ? null : _saveAnswers();
        m.defendResult(false);
        _line = _pick(_concededLines);
      default:
        return;
    }
  }

  /// A save to make: a pair at the route's level (medium for ten men).
  Future<bool> _loadSave() async {
    final level = switch (m.route) {
      // Saves are a step easier than the attack: a miss hurts, but you can survive it.
      AttackRoute.routeOne => Difficulty.medium,
      _ => Difficulty.easy,
    };
    _save = await _daily(level, _seed(2), (l, sd) => s.repo.pickClubConnection(eras: _eras, levels: l, exclude: _usedSaves, seed: sd));
    if (_save != null) _usedSaves.add(_save!.id);
    return _save != null;
  }

  Future<void> _kickOff() async {
    if (m.scenario.tenMen && !await _loadSave()) return;
    if (mounted) m.kickOff();
  }

  Future<void> _carryOn() async {
    _reveal = null;
    if (m.midMove) return _attack(AttackRoute.buildUp); // the next pass
    if (m.nextIsCorner) {
      _corner = await _daily(Difficulty.medium, _seed(3),
          (l, sd) => s.repo.pickClubConnection(eras: _eras, levels: l, exclude: {..._usedSaves, ...?_corner == null ? null : {_corner!.id}}, seed: sd));
      if (_corner != null) _usedSaves.add(_corner!.id);
      if (_corner == null) return m.cornerResult(false);
    }
    if (m.nextIsSave && !await _loadSave()) {
      m.defendResult(true);
      return;
    }
    m.carryOn();
    if (m.phase == ComebackPhase.fullTime) {
      _saveResult();
      _line = _fullTimeLine();
    }
  }

  /// 1:23 - match minutes as minutes and seconds.
  static String _mmss(double minutes) {
    final s = (minutes * 60).floor();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  // ---- commentary -----------------------------------------------------------

  String _pick(List<String> l) => l[_rng.nextInt(l.length)];
  /// After a goal - by where it's left you.
  List<String> _goalLines() {
    final d = m.us - m.them;
    if (d < -1) return const ['They’ve got one back!', 'The comeback is ON!', 'Game on!', 'Get the ball - back to the middle!'];
    if (d == -1) return const ['One more and it’s level!', 'They’re rattled now!', 'The comeback is ON!'];
    if (d == 0) return const ['LEVEL!', 'All square!', 'From nowhere - it’s level!'];
    if (d == 1) return const ['IN FRONT!', 'What a turnaround!', 'They’re ahead!'];
    return const ['Rubbing it in!', 'Another one!', 'This is a rout!', 'Cruising now.'];
  }
  static const _cornerLines = ['He’s brought him down!', 'Straight to the spot!', 'Clumsy challenge!', 'The ref points to the spot!'];
  static const _passLines = ['Lovely ball.', 'Keep it moving!', 'Patient. Probing.', 'Tiki-taka!'];
  static const _possessionLines = ['Patient. Too patient?', 'Keeping it - but the clock’s ticking.', 'Sideways and backwards.'];
  static const _counterLines = ['Caught on the break!', 'Lost it - they’re away!', 'Big trouble at the back!'];
  static const _lostLines = ['Gave it away - but they couldn’t punish it.', 'Breakdown in midfield.'];
  static const _clearedLines = ['Saved!', 'Off the post!', 'Over the bar!', 'The keeper guessed right.'];
  static const _saveLines = ['WHAT A SAVE!', 'Kept out - brilliant!', 'Off the line!'];
  static const _concededLines = ['They’ve scored. Disaster.', 'Punished on the break.', 'Sloppy - and they’ve made you pay.'];

  String _fullTimeLine() {
    final diff = m.us - m.them;
    final started = m.scenario.us - m.scenario.them;
    if (diff > 0 && started < 0) return 'What a comeback!';
    if (diff > 0) return diff >= 3 ? 'Absolutely cruising.' : 'Job done.';
    if (diff == 0) return started < 0 ? 'A point from nowhere.' : 'Honours even.';
    if (started > 0) return 'Bottled it.';
    return diff <= -3 ? 'Sacked in the morning.' : 'Not today.';
  }

  // ---- screens --------------------------------------------------------------

  @override
  Widget build(BuildContext context) => Scaffold(
        resizeToAvoidBottomInset: true,
        body: PitchBackground(
          child: SafeArea(
            child: switch (m.phase) {
              ComebackPhase.intro => _intro(),
              ComebackPhase.choose => _choose(),
              ComebackPhase.attack || ComebackPhase.corner || ComebackPhase.defend => _question(),
              ComebackPhase.outcome => _outcome(),
              ComebackPhase.fullTime => _fullTime(),
            },
          ),
        ),
      );

  Widget _back() => Align(
        alignment: Alignment.centerLeft,
        child: IconButton(
          icon: const Icon(Icons.close_rounded, color: Palette.muted),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      );

  Widget _scoreboard({bool big = false}) => Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        padding: EdgeInsets.symmetric(vertical: big ? 14 : 8, horizontal: 16),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(18)),
        child: Row(children: [
          Expanded(child: Text('YOU', style: AppText.label(15, color: Palette.text))),
          Text('${m.us} – ${m.them}', style: AppText.headline(big ? 52 : 34, color: Palette.yellow)),
          Expanded(child: Text('OPP', textAlign: TextAlign.right, style: AppText.label(15, color: Palette.text))),
        ]),
      );

  Widget _clockLine() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Icon(Icons.timer_outlined, color: m.late ? Palette.danger : Palette.yellow, size: 22),
          const SizedBox(width: 6),
          Text(m.clock, style: AppText.headline(28, color: m.late ? Palette.danger : Palette.yellow)),
          const Spacer(),
          if (m.late || m.injury > baseInjury) Text("+${m.injury}' INJURY TIME", style: AppText.label(14, color: Palette.gold)),
        ]),
      );

  /// The day's two rules worth knowing, always in view while you answer.
  Widget _tip() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Text('⏱ Quick answers save time\n⭐ Rare/top answers add more injury time',
            textAlign: TextAlign.center, style: AppText.label(13, color: Palette.text)),
      );

  /// The daily match is for everyone: questions from 2000 onwards only
  /// (the party game has its own era choice).
  static final _eras = Era.maskOf(const [Era.noughties, Era.tens, Era.twenties]);

  Widget _intro() {
    final r = _record;
    final season = (r['season'] as Map?) ?? const {};
    // The rules in four short lines, so Kick off is on screen without scrolling.
    return Column(children: [
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 12), children: [
          _back(),
          Text('THE COMEBACK', textAlign: TextAlign.center, style: AppText.headline(46, color: Palette.yellow)),
          Text(widget.practice ? 'PRACTICE MATCH · WON’T COUNT' : 'MATCH #${m.day + 1} · A NEW ONE EVERY DAY',
              textAlign: TextAlign.center, style: AppText.label(14)),
          const SizedBox(height: 18),
          _Card(
            child: Column(children: [
              Text(m.scenario.name, style: AppText.headline(30, color: Palette.gold)),
              const SizedBox(height: 6),
              Text("${m.scenario.minute}'", style: AppText.headline(26)),
              Text('YOU ${m.scenario.us} – ${m.scenario.them} OPP', style: AppText.headline(44, color: Palette.yellow)),
              const SizedBox(height: 6),
              if (m.scenario.tenMen)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('🟥 DOWN TO TEN MEN', style: AppText.label(14, color: Palette.danger)),
                ),
              Text(m.scenario.tagline, textAlign: TextAlign.center, style: AppText.label(15, color: Palette.text)),
            ]),
          ),
          const SizedBox(height: 16),
          // One line that says what the game is, then three numbered rules.
          Text.rich(
            TextSpan(children: [
              const TextSpan(text: 'Can you complete '),
              const TextSpan(text: 'the comeback', style: TextStyle(color: Palette.yellow)),
              const TextSpan(text: ' before the '),
              const TextSpan(text: 'final whistle?', style: TextStyle(color: Palette.yellow)),
            ]),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Palette.text, fontSize: 21, fontWeight: FontWeight.w800, height: 1.3),
          ),
          const SizedBox(height: 14),
          _Card(
            child: Column(children: [
              for (final (i, rule) in const [
                'Pick easy, medium or hard questions.',
                'Get one wrong and they counter.',
                'The clock runs while you answer. Be quick.',
              ].indexed)
                Padding(
                  padding: EdgeInsets.only(bottom: i < 2 ? 12 : 0),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                      width: 28,
                      height: 28,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(color: Palette.yellow, shape: BoxShape.circle),
                      child: Text('${i + 1}', style: AppText.headline(16, color: Palette.pitchDeep)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(rule, style: const TextStyle(color: Palette.text, fontSize: 16, height: 1.3))),
                  ]),
                ),
            ]),
          ),
          const SizedBox(height: 16),
          if (_playedToday)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('Today’s result: ${r['score']} · this one’s for practice - it won’t count',
                  textAlign: TextAlign.center, style: AppText.label(14, color: Palette.gold)),
            ),
          BigButton(
            label: widget.practice ? 'Kick off (practice)' : (_playedToday ? 'Play again' : 'Kick off'),
            icon: Icons.sports_soccer,
            onPressed: _kickOff,
          ),
          if (_playedToday || widget.practice)
            TextButton.icon(
              // Another day's set of questions and scenario - for practice.
              onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
                builder: (_) => ComebackScreen(
                  practice: true,
                  match: ComebackMatch(day: 1000 + Random().nextInt(100000)),
                ),
              )),
              icon: const Icon(Icons.shuffle_rounded, color: Palette.gold, size: 18),
              label: Text('PRACTICE: A DIFFERENT MATCH', style: AppText.label(14, color: Palette.gold)),
            ),
          if ((season['p'] as num?) != null) ...[
            const SizedBox(height: 14),
            _seasonLine(season),
          ],
        ]),
      ),
    ]);
  }

  Widget _seasonLine(Map season) {
    int n(String k) => (season[k] as num?)?.toInt() ?? 0;
    final pts = n('w') * 3 + n('d');
    return Text(
      'YOUR SEASON · P${n('p')} W${n('w')} D${n('d')} L${n('l')} · GD ${n('gf') - n('ga') >= 0 ? '+' : ''}${n('gf') - n('ga')} · $pts PTS',
      textAlign: TextAlign.center,
      style: AppText.label(14, color: Palette.text),
    );
  }

  /// Between attacks: the clock big (red in the last ten) and the routes.
  Widget _choose() {
    final clockColour = m.late ? Palette.danger : Palette.yellow;
    return ListView(padding: const EdgeInsets.only(bottom: 20), children: [
      _back(),
      Container(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(18)),
        child: Column(children: [
          Text('YOU ${m.us} – ${m.them} OPP', style: AppText.headline(30, color: Palette.text)),
          _Pulse(
            on: m.late,
            child: Text(m.clock, style: AppText.headline(72, color: clockColour)),
          ),
          if (m.injuryLeft > 0)
            Text('${_mmss(m.injuryLeft)} OF INJURY TIME LEFT', style: AppText.label(14, color: Palette.gold))
          else if (m.late || m.injury > baseInjury)
            Text("+${m.injury}' INJURY TIME", style: AppText.label(14, color: Palette.gold)),
        ]),
      ),
      const SizedBox(height: 14),
      Text('PICK YOUR ATTACK', textAlign: TextAlign.center, style: AppText.headline(26, color: Palette.gold)),
      // The first pick: the one thing worth knowing before you choose.
      if (m.attackNo == 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
          child: Text('Easy questions alone won’t complete the comeback - you’ll need medium and hard ones too.',
              textAlign: TextAlign.center, style: AppText.label(13, color: Palette.text)),
        ),
      const SizedBox(height: 6),
      // Injury time and not winning: one last throw of the dice.
      // Injury time and not winning: Keeper Up takes Route One's place - the
      // big risk is now the only way to a one-question goal.
      for (final r in AttackRoute.normal)
        if (r == AttackRoute.routeOne && m.keeperUpOffered)
          _routeCard(AttackRoute.keeperUp, Palette.gold, filled: true)
        else
          _routeCard(r, r == AttackRoute.routeOne ? Palette.danger : Palette.yellow),
      const SizedBox(height: 6),
      _tip(),
    ]);
  }

  Widget _routeCard(AttackRoute r, Color edge, {bool filled = false}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _loading ? null : () => _attack(r),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: filled ? edge : Palette.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: edge, width: 2),
            ),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(r.label, style: AppText.headline(22, color: filled ? Palette.pitchDeep : Palette.text)),
                  Text(r.blurb, style: AppText.label(12, color: filled ? Palette.pitchDeep : Palette.muted)),
                ]),
              ),
              if (_loading) const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            ]),
          ),
        ),
      );

  /// The question: score and clock in one slim bar, then the instruction
  /// big and the question itself. It opens with ANSWER (so you can read it
  /// first); while typing it folds down so the names sit above the keyboard.
  Widget _question() => ValueListenableBuilder<bool>(
        valueListenable: answerTyping,
        builder: (context, typing, _) => _questionView(typing),
      );

  Widget _questionView(bool typing) {
    final q = _q;
    final save = _save;
    final corner = _corner;
    // A save or a corner is its own quick Club Connections question.
    final pair = switch (m.phase) {
      ComebackPhase.defend => save,
      ComebackPhase.corner => corner,
      _ => null,
    };
    if (q == null && pair == null) return const SizedBox.shrink();
    final (label, ask, scoring) = switch (m.phase) {
      ComebackPhase.corner => ('🎯 PENALTY', 'NAME A PLAYER WHO PLAYED FOR BOTH CLUBS', 'A CORRECT ANSWER = GOAL'),
      ComebackPhase.defend => (
          m.scenario.tenMen && m.attackNo == 0
              ? '🟥 TEN MEN · SURVIVE THE STORM · ${m.scenario.saves - m.savesLeft} OF ${m.scenario.saves}'
              : '🧤 MAKE THE SAVE',
          'NAME A PLAYER WHO PLAYED FOR BOTH CLUBS',
          'MISS IT AND THEY SCORE',
        ),
      _ when m.route == AttackRoute.keeperUp =>
        ('🧤 KEEPER UP · LAST CHANCE', q!.ask, 'ANY RIGHT NAME = GOAL · MISS = EMPTY NET'),
      _ => (
          // Just the attack: the question says what to do ("Missing Man" means nothing to players).
          m.route?.label ?? '',
          q!.ask,
          '${switch (m.route) {
            AttackRoute.buildUp => 'PASS ${m.passes + 1} OF $passesForGoal',
            AttackRoute.routeOne => 'CORRECT = GOAL',
            _ => 'CORRECT = PENALTY',
          }} · ${q.scoring}',
        ),
    };
    final attack = m.phase == ComebackPhase.attack;
    return Column(children: [
      _bar(),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(0, 4, 0, 16), children: [
          Collapse(
            hidden: typing,
            child: Text(label, textAlign: TextAlign.center, style: AppText.label(13, color: Palette.gold)),
          ),
          if (m.phase == ComebackPhase.attack && m.route == AttackRoute.buildUp)
            Collapse(hidden: typing, child: _PassTrack(m.passes)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(ask, textAlign: TextAlign.center, style: AppText.headline(typing ? 20 : 30)),
          ),
          Collapse(
            hidden: typing,
            child: Text(scoring, textAlign: TextAlign.center, style: AppText.label(12, color: Palette.muted)),
          ),
          const SizedBox(height: 6),
          if (pair != null)
            ClubsCard(a: pair.clubA.name, b: pair.clubB.name, compact: typing)
          else if (q != null && q.kind == AttackKind.career)
            _ticking(() => q.view(m.answerSeconds, typing)) // a club every 3 seconds
          else if (q != null)
            q.view(m.answerSeconds, typing),
          // No countdown bar on an attack - the match clock is the cost. Only
          // near the end: they're about to win it back.
          _ticking(() => !attack || m.lastKick
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: TimerBar(
                    fraction: m.secondsLeft / (m.lastKick ? ComebackMatch.keeperSeconds : ComebackMatch.quickSeconds),
                    seconds: m.secondsLeft,
                  ),
                )
              : m.secondsLeft <= 10
                  ? Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('THEY’LL WIN IT BACK IN ${m.secondsLeft.ceil()}',
                          textAlign: TextAlign.center, style: AppText.label(14, color: Palette.danger)),
                    )
                  : const SizedBox.shrink()),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: PlayerPicker(
              key: ValueKey('cb-${m.phase.name}-${m.attackNo}-${q.hashCode}-${pair.hashCode}'),
              gateFor: (m.phase, m.attackNo, q, pair), // read it first; ANSWER to type or speak
              autofocus: false,
              index: pair != null || q == null ? s.repo.players : q.index,
              voice: s.voice,
              onPick: _answered,
            ),
          ),
          if (attack && !m.subUsed && !typing)
            Center(
              child: TextButton.icon(
                onPressed: _superSub,
                icon: const Icon(Icons.swap_vert_rounded, color: Palette.gold, size: 18),
                label: Text('SUPER SUB · SWAP THIS QUESTION', style: AppText.label(13, color: Palette.gold)),
              ),
            ),
        ]),
      ),
    ]);
  }

  /// Score and clock in one slim line, for while a question's open.
  Widget _bar() => Container(
        margin: const EdgeInsets.fromLTRB(16, 6, 16, 2),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          Text('YOU ${m.us}–${m.them} OPP', style: AppText.headline(22, color: Palette.yellow)),
          const Spacer(),
          if (m.late || m.injury > baseInjury) Text("+${m.injury}'  ", style: AppText.label(14, color: Palette.gold)),
          _ticking(() => Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.timer_outlined, color: m.late ? Palette.danger : Palette.yellow, size: 22),
                const SizedBox(width: 4),
                _Pulse(
                  on: m.late,
                  child: Text(m.clock,
                      style: AppText.headline(30, color: m.late ? Palette.danger : Palette.yellow)
                          .copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                ),
              ])),
        ]),
      );

  Widget _outcome() {
    final o = m.lastOutcome;
    final colour = switch (o) {
      Outcome.goal => Palette.yellow,
      Outcome.bigChance => Palette.gold,
      Outcome.counter => Palette.danger,
      _ => Palette.text,
    };
    final concede = m.headline == 'THEY’VE SCORED';
    return ListView(padding: const EdgeInsets.fromLTRB(0, 0, 0, 20), children: [
      _scoreboard(big: true),
      _clockLine(),
      const SizedBox(height: 24),
      Text(m.headline, textAlign: TextAlign.center, style: AppText.headline(48, color: concede ? Palette.danger : colour)),
      // Build-up: where the move's got to (all three done = the goal).
      if (m.route == AttackRoute.buildUp && (m.midMove || o == Outcome.goal))
        _PassTrack(m.midMove ? m.passes : passesForGoal, scored: o == Outcome.goal),
      // A goal or a good pass says it all - no extra commentary under it.
      if (_line.isNotEmpty && o != Outcome.goal && !m.midMove && !m.nextIsCorner)
        Text(_line, textAlign: TextAlign.center, style: AppText.headline(22)),
      const SizedBox(height: 12),
      for (final r in m.reasons)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 3),
          child: Text(r, textAlign: TextAlign.center, style: AppText.label(15, color: Palette.text)),
        ),
      if (_reveal case (final title, final names) when names.isNotEmpty) ...[
        const SizedBox(height: 14),
        Text(title, textAlign: TextAlign.center, style: AppText.label(13, color: Palette.gold)),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(alignment: WrapAlignment.center, spacing: 6, runSpacing: 6, children: [
            for (final n in names.take(10)) Chip(label: Text(n), backgroundColor: Palette.card),
            if (names.length > 10) Chip(label: Text('+${names.length - 10} more'), backgroundColor: Colors.transparent),
          ]),
        ),
      ],
      const SizedBox(height: 24),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: BigButton(
          label: switch ((o, m.headline)) {
            _ when m.nextIsCorner => 'Take the penalty',
            _ when m.midMove => 'Next pass',
            _ when m.nextIsSave => 'Make the save',
            _ => m.over ? 'Full time' : 'Next attack',
          },
          onPressed: _carryOn,
        ),
      ),
    ]);
  }

  Widget _fullTime() {
    final word = switch (m.result) { 'W' => 'WON', 'D' => 'DREW', _ => 'LOST' };
    final season = (_record['season'] as Map?) ?? const {};
    return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
      _back(),
      Text('FULL TIME', textAlign: TextAlign.center, style: AppText.label(16, color: Palette.gold)),
      Text('$word ${m.us}–${m.them}', textAlign: TextAlign.center, style: AppText.headline(52, color: Palette.yellow)),
      Text(_line, textAlign: TextAlign.center, style: AppText.headline(22)),
      const SizedBox(height: 12),
      _Card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${m.scenario.name} · ${widget.practice ? 'PRACTICE' : 'MATCH #${m.day + 1}'}',
              style: AppText.label(13, color: Palette.gold)),
          const SizedBox(height: 6),
          for (final mo in m.moments)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text("${ComebackMatch.minuteLabel(mo.minute)}  ${mo.icon}  ${mo.text}${mo.score != null ? '  ${mo.score}' : ''}",
                  style: const TextStyle(color: Palette.text, fontSize: 15, fontFamilyFallback: AppText.symbols)),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      BigButton(
        label: 'Share result',
        icon: Icons.ios_share_rounded,
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: m.shareText()));
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied - paste it in the group chat')));
          }
        },
      ),
      const SizedBox(height: 10),
      if (season.isNotEmpty) _seasonLine(season),
      const SizedBox(height: 18),
      _Card(
        child: Column(children: [
          Text('Think you’ve got better ball knowledge than your mates?',
              textAlign: TextAlign.center, style: AppText.headline(22)),
          const SizedBox(height: 4),
          Text('Settle it properly: 10 games, 2+ teams, everyone on their own phone. One person pays £2.99 - the whole group plays.',
              textAlign: TextAlign.center, style: AppText.label(14, color: Palette.text)),
          const SizedBox(height: 10),
          BigButton(
            label: 'Play with your mates',
            icon: Icons.groups_rounded,
            onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const SetupScreen())),
          ),
        ]),
      ),
      const SizedBox(height: 10),
      Text('A new match tomorrow.', textAlign: TextAlign.center, style: AppText.label(14)),
    ]);
  }
}

/// Build-up play as a little run at goal: three passes, then the goal.
/// Done passes light up, the next one is ringed.
class _PassTrack extends StatelessWidget {
  const _PassTrack(this.done, {this.scored = false});
  final int done;
  final bool scored;

  @override
  Widget build(BuildContext context) {
    Widget node(int i) {
      final isGoal = i == passesForGoal;
      final lit = isGoal ? scored : i < done;
      final next = !scored && i == done;
      return Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: isGoal ? 40 : 32,
          height: isGoal ? 40 : 32,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: lit ? Palette.yellow : Palette.card,
            border: Border.all(color: next ? Palette.yellow : Palette.line, width: next ? 3 : 1.5),
          ),
          child: Center(
            child: isGoal
                ? Icon(Icons.sports_soccer, size: 22, color: lit ? Palette.pitchDeep : Palette.muted)
                : lit
                    ? const Icon(Icons.check_rounded, size: 20, color: Palette.pitchDeep)
                    : Text('${i + 1}', style: AppText.headline(16, color: next ? Palette.yellow : Palette.muted)),
          ),
        ),
        const SizedBox(height: 4),
        Text(isGoal ? 'GOAL' : 'PASS ${i + 1}', style: AppText.label(11, color: lit || next ? Palette.text : Palette.muted)),
      ]);
    }

    Widget link(int i) => Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Container(height: 4, color: i < done || scored ? Palette.yellow : Palette.line),
          ),
        );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        for (var i = 0; i < passesForGoal; i++) ...[node(i), link(i)],
        node(passesForGoal),
      ]),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Palette.line),
        ),
        child: child,
      );
}

/// A starting XI with some names missing: name one of them. Drawn as the
/// XI Bomb pitch - attack at the top.
class _MissingXi extends StatelessWidget {
  const _MissingXi({required this.match, required this.hidden, this.compact = false});
  final HistoricMatch match;
  final Set<String> hidden;
  final bool compact;

  @override
  Widget build(BuildContext context) => _Card(
        child: Column(children: [
          if (!compact) ...[
            // The scoreline is the hook ("Germany 1-5 England"), then whose XI it is.
            Text('${match.home} ${match.score} ${match.away}'.toUpperCase(),
                textAlign: TextAlign.center, style: AppText.headline(24, color: Palette.gold)),
            Text('${match.targetTeam.toUpperCase()} XI · ${match.date.split('-').first}',
                textAlign: TextAlign.center, style: AppText.label(12, color: Palette.muted)),
            const SizedBox(height: 6),
          ],
          SizedBox(
            height: compact ? 104 : 250,
            child: XiFormation(
              lineup: match.lineup,
              named: {for (final l in match.lineup) if (!hidden.contains(l.playerId)) l.playerId: 0},
              revealAll: false,
              colours: const [],
              compact: compact,
            ),
          ),
        ]),
      );
}

/// Throbs gently - the clock in its last ten minutes.
class _Pulse extends StatefulWidget {
  const _Pulse({required this.on, required this.child});
  final bool on;
  final Widget child;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 700));

  @override
  void initState() {
    super.initState();
    if (widget.on) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_Pulse old) {
    super.didUpdateWidget(old);
    if (widget.on && !_c.isAnimating) _c.repeat(reverse: true);
    if (!widget.on && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.on
      ? ScaleTransition(scale: Tween(begin: 1.0, end: 1.08).animate(_c), child: widget.child)
      : widget.child;
}
