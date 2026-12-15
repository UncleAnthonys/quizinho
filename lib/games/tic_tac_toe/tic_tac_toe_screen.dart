import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../core/sound_service.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../domain/game_mode.dart';
import '../../domain/text_normaliser.dart';
import '../../domain/warm_up_cup.dart';
import '../../domain/tournament.dart';
import '../../multiplayer/turn_bridge.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/player_picker.dart';
import '../buzz_game_view.dart' show LoadingRound, OutOfChallenges;
import '../buzz_race_controller.dart' show GameEvent;
import '../game_screen_support.dart';
import 'tic_tac_toe_controller.dart';

class TicTacToeScreen extends StatefulWidget {
  const TicTacToeScreen({super.key, required this.round});
  final RoundContext round;

  @override
  State<TicTacToeScreen> createState() => _TicTacToeScreenState();
}

class _TicTacToeScreenState extends State<TicTacToeScreen>
    with TickerProviderStateMixin<TicTacToeScreen>, GameScreenSupport<TicTacToeScreen> {
  static const _mode = GameModeId.ticTacToe;
  TicTacToeController? _c;
  bool _empty = false;
  String? _turnPlayer;
  int _turnFor = -1;
  int _pickerKey = 0;

  /// After the game: answer counts on the squares, tap one to see them.
  bool _showMissed = false;
  int _lastSecond = -1;

  Tournament get _t => widget.round.tournament;

  /// (club fame floor, hardest club-pair level, well-known answers per square)
  static (int, int, int) _settings(Difficulty d) => switch (d) {
        Difficulty.easy => (5, 1, 3),
        Difficulty.medium => (4, 2, 2),
        Difficulty.hard => (4, 3, 1),
        Difficulty.expert => (2, 4, 0),
      };

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// A hand-picked grid from its headers (club ids or grid categories);
  /// null if any square has no answers in the data.
  static TicTacToeGrid? _fixedGrid(List<ClubConnection> all, List<String> rows, List<String> cols) {
    ClubConnection? square(String a, String b) {
      for (final c in all) {
        if ((c.clubA.id == a && c.clubB.id == b) || (c.clubA.id == b && c.clubB.id == a)) return c;
      }
      return null;
    }

    Club? header(String id) {
      for (final c in all) {
        if (c.clubA.id == id) return c.clubA;
        if (c.clubB.id == id) return c.clubB;
      }
      return null;
    }

    final r = [for (final id in rows) header(id)];
    final k = [for (final id in cols) header(id)];
    final answers = [
      for (final a in rows)
        for (final b in cols) square(a, b)?.answerIds,
    ];
    if (r.contains(null) || k.contains(null) || answers.any((a) => a == null || a.isEmpty)) return null;
    return TicTacToeGrid(rows: [for (final c in r) c!], cols: [for (final c in k) c!], answers: [for (final a in answers) {...a!}]);
  }

  Future<void> _load() async {
    final repo = services.repo;
    final used = _t.usedIds(_mode);
    final rnd = Random();
    final (minFame, maxLevel, known) = _settings(_t.config.difficulty);
    int fame(String id) => repo.players.byId(id)?.fame ?? 0;
    final genders = _t.config.genderMask;
    final inEras = [
      ...await repo.allClubConnections(eras: _t.config.eraMask, genders: genders),
      ...await repo.categoryClubPairs(eras: _t.config.eraMask, genders: genders),
    ];
    // The free taster: its hand-picked grid.
    final spec = _t.config.warmUp ? WarmUpCup.of(_t.teamCount).grid : null;
    final fixed = spec == null
        ? null
        : _fixedGrid([
            ...await repo.allClubConnections(genders: genders),
            ...await repo.categoryClubPairs(genders: genders),
          ], spec.rows, spec.cols);
    // Grids this phone has played before come last.
    final history = services.challenges.history;
    final unseen = {...used, ...history.seen('ttt')};
    TicTacToeGrid? make(List<ClubConnection> conns, {bool strict = true, bool fresh = true}) =>
        generateTicTacToeGrid(conns,
            random: rnd,
            minFame: minFame,
            maxLevel: maxLevel, // never harder pairs than the chosen difficulty
            minKnownAnswers: strict ? known : 0,
            answerFame: fame,
            avoid: fresh ? unseen : used,
            distinct: strict, // varied squares, unless nothing else fits
            trophies: trophiesFor(_t.config.difficulty),
            usedCategories: used);
    // The best-known answer to each square: what people will say.
    List<String> stars(TicTacToeGrid g) => [
          for (final a in g.answers)
            if (a.isNotEmpty) (a.toList()..sort((x, y) => fame(y).compareTo(fame(x)))).first,
        ];
    double repeats(TicTacToeGrid g) =>
        _t.repeats(players: stars(g), clubs: [for (final c in [...g.rows, ...g.cols]) if (!isGridCategory(c)) c.id]);
    // Of a few grids, the one sharing least with what this match has had.
    TicTacToeGrid? best;
    for (var i = 0; fixed == null && i < 5; i++) {
      final g = make(inEras);
      if (g == null) break;
      if (best == null || repeats(g) < repeats(best)) best = g;
      if (repeats(best) == 0) break;
    }
    // Not enough in the chosen eras at this difficulty — widen rather than stall.
    var grid = fixed ?? best;
    if (grid == null) {
      final all = [
        ...await repo.allClubConnections(genders: genders),
        ...await repo.categoryClubPairs(genders: genders),
      ];
      grid = make(all) ??
          make(inEras, fresh: false) ??
          make(all, fresh: false) ??
          make(inEras, strict: false) ??
          make(all, strict: false, fresh: false);
    }
    if (!mounted) return;
    if (grid == null) {
      setState(() => _empty = true);
      return;
    }
    _t.markUsed(_mode, grid.id);
    _t.noteSeen(players: stars(grid), clubs: [for (final c in [...grid.rows, ...grid.cols]) if (!isGridCategory(c)) c.id]);
    // Its categories too, so a later grid this match doesn't repeat one.
    for (final c in [...grid.rows, ...grid.cols]) {
      if (isGridCategory(c)) _t.markUsed(_mode, c.id);
    }
    history.add('ttt', grid.id);
    final c = TicTacToeController(
      grid: grid,
      teamCount: _t.teamCount,
      startTeam: _t.standings.last,
      answerSeconds: max(20, _t.config.answerSeconds),
    );
    c.addListener(() => _onChange(c));
    if (roomFor(_t) case final room?) _phones = TurnBridge(room, _t)..start();
    setState(() => _c = c);
    _onChange(c);
    startClock(c.advance);
  }

  /// Each player's turn on their own phone, when they've joined.
  TurnBridge? _phones;

  void _syncPhones(TicTacToeController c) {
    final p = _phones;
    if (p == null) return;
    final extra = [for (var i = 0; i < _t.teamCount; i++) _scoreLine(c, i)];
    if (c.phase == TttPhase.finished) {
      p.idle(c.winner != null ? '${_t.teamName(c.winner!)} get three in a row!' : 'Squares decide it',
          game: 'ttt', board: _view(c), extra: extra);
      return;
    }
    final answering = c.phase == TttPhase.answering;
    final sq = c.selected;
    p.show(
      key: '${_t.rounds.length}-ttt-${c.turnSerial}${answering ? '-$_pickerKey' : ''}',
      team: c.currentTeam,
      name: _turnPlayer,
      stage: answering ? TurnStage.answer : TurnStage.choose,
      title: 'NOUGHTS & CROSSES',
      headline: answering && sq != null
          ? '${c.stealing ? 'STEAL: ' : ''}${c.grid.rows[sq ~/ 3].name.toUpperCase()}  +  ${c.grid.cols[sq % 3].name.toUpperCase()}'
          : '',
      game: 'ttt',
      board: _view(c),
      extra: extra,
      left: c.clockRunning ? c.secondsLeft : null,
      total: c.clockRunning ? c.phaseSeconds.toDouble() : null,
      index: services.repo.players,
      answers: sq == null ? const {} : c.grid.answers[sq],
      showFlags: sq == null || !_nationSquare(c, sq),
      onPick: (pl) => _submit(c, pl),
      onPass: c.pass,
      onChoose: c.choose,
    );
  }

  /// The square's row or column is a country.
  bool _nationSquare(TicTacToeController c, int sq) =>
      c.grid.rows[sq ~/ 3].id.startsWith('nat:') || c.grid.cols[sq % 3].id.startsWith('nat:');

  void _onChange(TicTacToeController c) {
    if (c.turnSerial != _turnFor) {
      _turnFor = c.turnSerial;
      _turnPlayer = phoneTurnPlayer(_t, c.currentTeam);
    }
    _syncPhones(c);
    handleEvent(c.eventSerial, c.lastEvent,
        clock: c.secondsLeft,
        matchStart: widget.round.tournament.rounds.isEmpty,
        // A square taken off the other side: a steal line.
        correctLine: c.lastEvent == GameEvent.correct && c.lastWasSteal ? services.commentary.lineFor(GameEvent.steal) : null);
    if (c.clockRunning) {
      final sec = c.secondsLeft.ceil();
      if (sec != _lastSecond) {
        _lastSecond = sec;
        if (sec <= 5 && sec > 0) services.sound.play(Sfx.tickFast);
      }
    } else {
      _lastSecond = -1;
    }
    if (mounted) setState(() {});
  }

  void _submit(TicTacToeController c, Player p) {
    final team = c.currentTeam;
    final who = _turnPlayer;
    final r = c.submit(p);
    if (r == TttSubmit.alreadyUsed) {
      nudgeAnswer('${p.name} has already been used on this grid - someone else!');
    } else if (r == TttSubmit.claimed && who != null) {
      _t.creditPlayer(team, who, widget.round.multiplier);
    }
    _pickerKey++;
    _syncPhones(c);
  }

  @override
  void dispose() {
    disposeGameSupport();
    _phones?.dispose();
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_empty) {
      return OutOfChallenges(
        mode: _mode,
        onContinue: () => widget.round.onComplete(RoundResult.empty(_mode, _t.teamCount)),
      );
    }
    final c = _c;
    if (c == null) return const LoadingRound();
    return ValueListenableBuilder<bool>(
      valueListenable: answerTyping,
      // The board stays folded until the keyboard's fully gone (KeyboardSettle).
      builder: (context, typing, _) => KeyboardSettle(
        active: typing && c.phase == TttPhase.answering,
        builder: (context, folded) => _scaffold(c, folded),
      ),
    );
  }

  /// [typing]: keyboard is up — hide the board, keep the two clubs + answer box.
  Widget _scaffold(TicTacToeController c, bool typing) {
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: PitchBackground(
        child: SafeArea(
          child: Column(children: [
            Collapse(
              hidden: typing,
              child: Scoreboard(
                tournament: _t,
                highlightTeam: c.phase == TttPhase.finished ? null : c.currentTeam,
                extra: (i) => _scoreLine(c, i),
              ),
            ),
            Expanded(
              child: TttLayout(
                data: _view(c),
                multiplier: widget.round.multiplier,
                typing: typing,
                commentary: commentaryText,
                // A joined phone has this turn: it picks the square, not the host.
                onTap: _phones?.remote == null
                    ? (sq) {
                        primeKeyboardIfTyping(services.voice);
                        c.choose(sq);
                      }
                    : null,
                onReveal: (i) => _answers(c, i),
                bottom: _bottom(c),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  /// Under each team's score: squares and lives ("3 ▢  ♥♥").
  String _scoreLine(TicTacToeController c, int team) =>
      '${c.squaresOf(team)} ▢  ${c.livesLeft[team] > 0 ? '♥' * c.livesLeft[team] : 'OUT'}';

  /// Everything both the host and joined phones draw.
  Map<String, Object?> _view(TicTacToeController c) => {
        ...TttBoard.snapshot(c, _t),
        'who': _turnPlayer ?? _t.teamName(c.currentTeam),
        if (_showMissed && c.phase == TttPhase.finished) 'counts': [for (final a in c.grid.answers) a.length],
        // Joined phones can open any square's answers themselves at the end.
        if (c.phase == TttPhase.finished) ...{
          'missed': [for (var i = 0; i < 9; i++) _names(c, i)],
          'totals': [for (final a in c.grid.answers) a.length],
        },
      };

  /// A square's answers, best-known first (at most 60, for the phones).
  List<String> _names(TicTacToeController c, int i) {
    final players = services.repo.players;
    final ps = [for (final id in c.grid.answers[i]) if (players.byId(id) case final p?) p]
      ..sort((a, b) => b.fame != a.fame ? b.fame.compareTo(a.fame) : a.name.compareTo(b.name));
    return [for (final p in ps.take(60)) p.name];
  }

  Widget _bottom(TicTacToeController c) {
    if (_phones?.remote case final m?) {
      return OnTheirPhone(
        name: m.name,
        what: c.phase == TttPhase.choosing ? 'is picking a square' : 'is answering',
      );
    }
    if (c.phase == TttPhase.choosing) {
      return Column(children: [
        if (c.clockRunning) ...[
          TimerBar(fraction: c.fractionLeft, seconds: c.secondsLeft),
          const SizedBox(height: 8),
        ],
        // (How to play is in the rules; mid-game only what matters now.)
        if (List.generate(9, c.canSteal).contains(true)) ...[
          Text('1 STEAL LEFT - TAP ONE OF THEIR SQUARES AND NAME A DIFFERENT PLAYER',
              textAlign: TextAlign.center, style: AppText.label(13, color: Palette.yellow)),
        ],
        // Lives are on the scoreboard; the last one gets a warning.
        if (c.livesLeft[c.currentTeam] == 1) ...[
          const SizedBox(height: 8),
          Text(_t.teamCount == 1 ? 'LAST LIFE' : '${_t.teamName(c.currentTeam).toUpperCase()} - LAST LIFE',
              textAlign: TextAlign.center, style: AppText.label(14, color: Palette.gold)),
        ],
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: c.pass,
          icon: const Icon(Icons.skip_next_rounded),
          label: Text("DON'T KNOW ANY - PASS", style: AppText.label(15, color: Palette.text)),
          style: OutlinedButton.styleFrom(
            foregroundColor: Palette.text,
            side: const BorderSide(color: Palette.line),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          ),
        ),
      ]);
    }
    if (c.phase == TttPhase.answering) {
      final sq = c.selected!;
      final colour = _t.config.teams[c.currentTeam].colorIndex;
      return Column(children: [
        if (c.stealing)
          Text('STEAL - NAME A DIFFERENT PLAYER (NOT ${(c.claimedWith[sq] ?? '').toUpperCase()})',
              textAlign: TextAlign.center, style: AppText.label(13, color: Palette.yellow)),
        Text(
          '${c.grid.rows[sq ~/ 3].name.toUpperCase()}  +  ${c.grid.cols[sq % 3].name.toUpperCase()}',
          textAlign: TextAlign.center,
          style: AppText.headline(20, color: Palette.yellow),
        ),
        const SizedBox(height: 6),
        TimerBar(fraction: c.fractionLeft, seconds: c.secondsLeft),
        const SizedBox(height: 8),
        PlayerPicker(
          key: ValueKey('ttt-$_pickerKey-${c.turnSerial}'),
          index: services.repo.players,
          voice: services.voice,
          accent: Palette.team(colour),
          onPick: (p) => _submit(c, p),
          isAnswer: (p) => c.selected != null && c.grid.answers[c.selected!].contains(p.id),
          // A country header ("Brazil + Barcelona"): every right answer would
          // carry its flag.
          showFlags: !_nationSquare(c, sq),
          onPass: c.pass,
          onDisputed: (_, allowed) => c.submitDisputed(allowed: allowed),
        ),
      ]);
    }
    // finished
    final missed = _showMissed
        ? Text('TAP A SQUARE TO SEE ITS ANSWERS', textAlign: TextAlign.center, style: AppText.label(13, color: Palette.yellow))
        : Center(
            child: OutlinedButton.icon(
              onPressed: () => setState(() => _showMissed = true),
              icon: const Icon(Icons.visibility_rounded, size: 20),
              label: Text('SEE WHAT YOU MISSED', style: AppText.label(15, color: Palette.yellow)),
              style: OutlinedButton.styleFrom(
                foregroundColor: Palette.yellow,
                side: const BorderSide(color: Palette.yellow),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              ),
            ),
          );
    if (_t.teamCount == 1) {
      return Column(children: [
        SoloScore(score: c.result().solo ?? 0),
        missed,
        const SizedBox(height: 8),
        BigButton(label: 'Finish round', icon: Icons.flag, onPressed: () => widget.round.onComplete(c.result())),
      ]);
    }
    // The standings are part of the layout (joined phones show them too).
    return Column(children: [
      missed,
      const SizedBox(height: 8),
      BigButton(label: 'Finish round', icon: Icons.flag, onPressed: () => widget.round.onComplete(c.result())),
    ]);
  }

  /// Every answer for square [i], best-known first; the one named is marked.
  void _answers(TicTacToeController c, int i) => showSquareAnswers(
        context,
        title: '${c.grid.rows[i ~/ 3].name}  +  ${c.grid.cols[i % 3].name}',
        names: _names(c, i),
        total: c.grid.answers[i].length,
        named: c.claimedWith[i],
      );
}

/// One square's answers after the game (main phone and joined phones).
void showSquareAnswers(BuildContext context,
    {required String title, required List<String> names, required int total, String? named}) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Palette.pitchDeep,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
          child: ListView(padding: const EdgeInsets.fromLTRB(20, 18, 20, 20), shrinkWrap: true, children: [
            Text(title.toUpperCase(), textAlign: TextAlign.center, style: AppText.headline(22, color: Palette.yellow)),
            const SizedBox(height: 4),
            Text(total == 1 ? 'THE ONLY ANSWER IN OUR DATABASE' : '$total ANSWERS IN OUR DATABASE',
                textAlign: TextAlign.center, style: AppText.label(13)),
            const SizedBox(height: 12),
            Wrap(alignment: WrapAlignment.center, spacing: 6, runSpacing: 6, children: [
              for (final n in names)
                Chip(
                  label: Text(n),
                  backgroundColor: n == named ? Palette.yellow : Palette.card,
                  labelStyle: TextStyle(color: n == named ? Palette.pitchDeep : Palette.text),
                ),
            ]),
          ]),
        ),
      ),
    );
}

/// The whole Tic-Tac-Toe screen under the scores — title, whose turn, the
/// grid — with the host's or the phone's own [bottom] (answer box, buttons).
class TttLayout extends StatefulWidget {
  const TttLayout({
    super.key,
    required this.data,
    required this.bottom,
    this.multiplier = 1,
    this.typing = false,
    this.onTap,
    this.onReveal,
    this.commentary,
  });
  final Map<String, Object?> data;

  /// The pundit's line, shown in place of the title ([CommentaryBanner]).
  final String? commentary;
  final Widget bottom;
  final int multiplier;
  final void Function(int square)? onReveal;

  /// Keyboard up: the board gives way to the answer box.
  final bool typing;
  final void Function(int square)? onTap;

  @override
  State<TttLayout> createState() => _TttLayoutState();
}

/// How many squares the solo player has packed.
int _soloSquares(Map<String, Object?> data) {
  final squares = data['squares'];
  return squares is List && squares.isNotEmpty ? (squares.first as num).toInt() : 0;
}

class _TttLayoutState extends State<TttLayout> {
  // One scroll view for good: re-creating it (it used to be keyed on typing)
  // rebuilt the answer box as the keyboard opened, so it lost focus and the
  // keyboard closed again - nobody could type.
  final _scroll = ScrollController();

  // The board's size with no keyboard up. While the keyboard comes and goes
  // (and for a moment after - Safari closes it slowly) the screen looks short,
  // so the board keeps this size rather than shrinking and growing back.
  double? _boardWidth;
  DateTime _keyboardAt = DateTime(0);

  Map<String, Object?> get data => widget.data;
  bool get typing => widget.typing;

  @override
  void didUpdateWidget(TttLayout old) {
    super.didUpdateWidget(old);
    // The keyboard opening or closing starts the page at the top, so the
    // heading never sits half under the title.
    if (old.typing != widget.typing) {
      _keyboardAt = DateTime.now();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    final onReveal = widget.onReveal;
    final multiplier = widget.multiplier;
    final bottom = widget.bottom;
    final phase = '${data['phase']}';
    final colours = [for (final c in (data['colours'] as List?) ?? const []) (c as num).toInt()];
    final team = (data['team'] as num?)?.toInt() ?? 0;
    final banner = phase == 'finished'
        ? Center(
            child: Text(
              data['solo'] == true
                  // Pack the Box (solo) is about filling the box, not lines.
                  ? (_soloSquares(data) == 9 ? 'BOX PACKED - ALL 9 SQUARES!' : '${_soloSquares(data)} OF 9 SQUARES PACKED')
                  : data['winner'] != null
                      ? '${'${data['winner']}'.toUpperCase()} GET THREE IN A ROW!'
                      : 'NO LINE - SQUARES DECIDE IT',
              textAlign: TextAlign.center,
              style: AppText.headline(26, color: Palette.yellow),
            ),
          )
        : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            TeamChip(name: '${data['who'] ?? ''}', colorIndex: team < colours.length ? colours[team] : 0, size: 20),
            const SizedBox(width: 10),
            Text(phase == 'choosing' ? 'PICK A SQUARE' : 'NAME A PLAYER', style: AppText.headline(22)),
          ]);
    return Column(children: [
      CommentaryBanner(
        text: typing ? null : widget.commentary,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Row(children: [
            Text(data['solo'] == true ? 'PACK THE BOX' : 'NOUGHTS & CROSSES', style: AppText.label(15, color: Palette.yellow)),
            const Spacer(),
            if (multiplier > 1) Text('x$multiplier POINTS', style: AppText.label(15, color: Palette.gold)),
          ]),
        ),
      ),
      Expanded(
        // The board leaves room for the answer box under it: on a short
        // screen (a phone browser, with its toolbars) it's drawn smaller
        // rather than pushing the answer box off the bottom.
        child: LayoutBuilder(
          builder: (context, box) => ListView(controller: _scroll, padding: const EdgeInsets.fromLTRB(12, 4, 12, 16), children: [
          Collapse(
            hidden: typing,
            child: Column(children: [
              banner,
              const SizedBox(height: 8),
              Center(
                child: SizedBox(
                  width: _sizeBoard(box),
                  // While folded the board doesn't hear about a miss: the red
                  // shake plays once it's back in view.
                  child: TttBoard(data: typing ? ({...data}..remove('miss')) : data, onTap: onTap, onReveal: onReveal),
                ),
              ),
              const SizedBox(height: 12),
            ]),
          ),
          if (phase == 'finished' && data['solo'] != true) ...[_standings(colours), const SizedBox(height: 6)],
          bottom,
        ]),
        ),
      ),
    ]);
  }

  double _sizeBoard(BoxConstraints box) {
    // Room kept under the board: the turn line above it (~40), then the clock,
    // "your go" and Pass (~150). It was 260, which left a small phone's grid
    // well short of the screen's width.
    final fits = min(box.maxWidth - 24, max(240.0, box.maxHeight - 200));
    final settling = typing ||
        MediaQuery.viewInsetsOf(context).bottom > 0 ||
        DateTime.now().difference(_keyboardAt) < const Duration(milliseconds: 1500);
    final kept = _boardWidth;
    if (settling && kept != null) return min(box.maxWidth - 24, max(fits, kept));
    return _boardWidth = fits;
  }

  /// Who got how many squares, most first (main phone and joined phones alike).
  Widget _standings(List<int> colours) {
    final names = [for (final n in (data['teams'] as List?) ?? const []) '$n'];
    final squares = [for (final n in (data['squares'] as List?) ?? const []) (n as num).toInt()];
    if (names.isEmpty || names.length != squares.length) return const SizedBox.shrink();
    final winner = (data['winnerTeam'] as num?)?.toInt();
    final order = List.generate(names.length, (i) => i)..sort((a, b) => squares[b].compareTo(squares[a]));
    return Column(children: [
      for (final t in order)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            TeamChip(name: names[t], colorIndex: t < colours.length ? colours[t] : 0, size: 16),
            const Spacer(),
            Text('${squares[t]} squares${winner == t ? ' + ${TicTacToeController.lineBonus} line bonus' : ''}',
                style: AppText.headline(20)),
          ]),
        ),
    ]);
  }
}

/// The grid, drawn from a plain snapshot ([snapshot]) so joined phones draw
/// exactly what the host does.
class TttBoard extends StatelessWidget {
  const TttBoard({super.key, required this.data, this.onTap, this.onReveal});

  /// From [snapshot]: rows, cols (club names), owner/claimed per square,
  /// selected, line (winning squares), colours (per team), choosing.
  final Map<String, Object?> data;
  final void Function(int square)? onTap;

  /// After the game, with the answers out ('counts' in [data]): the host taps
  /// a square to see who'd have counted.
  final void Function(int square)? onReveal;

  static Map<String, Object?> snapshot(TicTacToeController c, Tournament t) => {
        'rows': [for (final r in c.grid.rows) r.name],
        'cols': [for (final k in c.grid.cols) k.name],
        // No nulls: the rooms database drops them from lists, and an empty
        // grid would reach joined phones as no grid at all. -1 / '' = empty.
        'owner': [for (final o in c.owner) o ?? -1],
        'claimed': [for (final n in c.claimedWith) n ?? ''],
        if (c.selected != null) 'selected': c.selected,
        if (c.winningLine != null) 'line': c.winningLine,
        'colours': [for (final team in t.config.teams) team.colorIndex],
        'choosing': c.phase == TttPhase.choosing,
        'stealable': [for (var i = 0; i < 9; i++) if (c.canSteal(i)) i],
        'locked': [for (var i = 0; i < 9; i++) if (c.locked[i]) i],
        if (c.stealing) 'stealing': true,
        'phase': c.phase.name,
        'team': c.currentTeam,
        if (t.teamCount == 1) 'solo': true,
        if (c.winner != null) 'winner': t.teamName(c.winner!),
        if (c.winner != null) 'winnerTeam': c.winner,
        'teams': [for (var i = 0; i < t.teamCount; i++) t.teamName(i)],
        'squares': [for (var i = 0; i < t.teamCount; i++) c.squaresOf(i)],
        if (c.missName != null && c.missSquare != null)
          'miss': {'n': Object.hash(c, c.missSerial), 'name': c.missName, 'sq': c.missSquare},
      };

  static List<T?> _list<T>(Object? v) => v is List ? [for (final x in v) x is T ? x : null] : const [];

  @override
  Widget build(BuildContext context) {
    final rows = [for (final r in _list<String>(data['rows'])) r ?? ''];
    final cols = [for (final k in _list<String>(data['cols'])) k ?? ''];
    final owner = [for (final o in _list<num>(data['owner'])) (o == null || o < 0) ? null : o.toInt()];
    final claimed = [for (final n in _list<String>(data['claimed'])) (n == null || n.isEmpty) ? null : n];
    final colours = [for (final c in _list<num>(data['colours'])) c?.toInt() ?? 0];
    final line = [for (final i in _list<num>(data['line'])) i?.toInt()];
    final selectedSq = (data['selected'] as num?)?.toInt();
    final choosing = data['choosing'] == true;
    final stealable = {for (final i in _list<num>(data['stealable'])) i?.toInt()};
    final locked = {for (final i in _list<num>(data['locked'])) i?.toInt()};
    final counts = data['counts'] == null ? null : [for (final n in _list<num>(data['counts'])) n?.toInt() ?? 0];
    bool canChoose(int i) => choosing && i < owner.length && (owner[i] == null || stealable.contains(i));

    Widget clubLabel(String name) => Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Palette.line),
          ),
          // One word per line for multi-word names, then the whole label shrinks
          // to fit — words are never split ("MANCHESTE / R UNITED").
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              name.toUpperCase().split(' ').join('\n'),
              textAlign: TextAlign.center,
              style: AppText.headline(17, weight: FontWeight.w800).copyWith(height: 1.05),
            ),
          ),
        );

    final miss = data['miss'] is Map ? Map<String, Object?>.from(data['miss']! as Map) : const <String, Object?>{};
    final missSq = (miss['sq'] as num?)?.toInt();

    Widget squareBody(int i) {
      final ownerTeam = i < owner.length ? owner[i] : null;
      final selected = selectedSq == i;
      final winning = line.contains(i);
      final colour = ownerTeam == null || ownerTeam >= colours.length ? null : colours[ownerTeam];
      final tap = onTap;
      final count = counts != null && i < counts.length ? counts[i] : null;
      final reveal = onReveal;
      return GestureDetector(
        onTap: canChoose(i) && tap != null
            ? () => tap(i)
            : (count != null && reveal != null ? () => reveal(i) : null),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: colour != null ? Palette.team(colour) : Palette.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: winning ? Palette.yellow : (selected ? Palette.yellow : Palette.line),
              width: winning || selected ? 4 : 1,
            ),
          ),
          child: colour == null
              ? (count != null
                  // Missed: how many would have counted.
                  ? Column(mainAxisSize: MainAxisSize.min, children: [
                      Text('$count', style: AppText.headline(30, color: Palette.yellow)),
                      Text(count == 1 ? 'ANSWER' : 'ANSWERS', style: AppText.label(11, color: Palette.yellow)),
                    ])
                  // The square being answered: just its yellow outline.
                  : selected
                      ? const SizedBox.shrink()
                      : Icon(Icons.add_rounded,
                          color: canChoose(i) && tap != null ? Palette.yellow : Palette.muted, size: 30))
              : Stack(children: [
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      // Centred as ever; with a STEAL tag or lock in the corner it
                      // moves down only as far as it takes to clear it. (The "+2"
                      // count is small enough to sit beside the name as it is.)
                      child: CustomSingleChildLayout(
                        delegate: _BelowTag(stealable.contains(i) || locked.contains(i) ? 12 : 0),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _ClaimName(i < claimed.length ? claimed[i] ?? '' : '', color: Palette.onTeam(colour)),
                        ),
                      ),
                    ),
                  ),
                  // The other answers that would have counted.
                  if (count != null && count > 1)
                    Positioned(
                      top: 0,
                      left: 2,
                      child: Text('+${count - 1}', style: AppText.label(12, color: Palette.onTeam(colour))),
                    ),
                  // Theirs and up for stealing, or stolen and locked.
                  if (stealable.contains(i) || locked.contains(i))
                    Positioned(
                      top: 0,
                      right: 0,
                      // "STEAL" in words (arrows read as a transfer); a lock once stolen.
                      child: locked.contains(i)
                          ? Icon(Icons.lock_rounded, size: 18, color: Palette.onTeam(colour))
                          : Container(
                              margin: const EdgeInsets.all(3),
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(color: Palette.yellow, borderRadius: BorderRadius.circular(5)),
                              child: Text('STEAL', style: AppText.label(10, color: Palette.pitchDeep)),
                            ),
                    ),
                ]),
        ),
      );
    }

    Widget square(int i) => MissShake(
          trigger: missSq == i ? (miss['n'] as num?)?.toInt() : null,
          // Once the board's back in view: in a browser it waits for the
          // keyboard (KeyboardSettle), so just after; in the app, as before.
          delay: Duration(milliseconds: kIsWeb ? 150 : 350),
          child: squareBody(i),
        );

    Widget cell(Widget child) => Expanded(child: AspectRatio(aspectRatio: 1, child: Padding(padding: const EdgeInsets.all(3), child: child)));

    return Column(children: [
      Row(children: [
        cell(const SizedBox()),
        for (final club in cols) cell(clubLabel(club)),
      ]),
      for (var r = 0; r < rows.length; r++)
        Row(children: [
          cell(clubLabel(rows[r])),
          for (var col = 0; col < cols.length; col++) cell(square(r * cols.length + col)),
        ]),
    ]);
  }
}

/// A claimed square's player: first name small, full surname big — so
/// "Mac Allister" and "Di María" aren't cut to "ALLISTER" and "MARÍA".
class _ClaimName extends StatelessWidget {
  const _ClaimName(this.name, {required this.color});
  final String name;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final (first, surname) = splitName(name);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (first.isNotEmpty) Text(first.toUpperCase(), style: AppText.label(11, color: color)),
      Text(surname.toUpperCase(), style: AppText.headline(18, color: color)),
    ]);
  }
}

/// Centres a square's name, but never higher than [clear] from the top (under
/// the corner tag): it moves down just enough, and shrinks only if it must.
class _BelowTag extends SingleChildLayoutDelegate {
  const _BelowTag(this.clear);
  final double clear;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(Size(constraints.maxWidth, max(0, constraints.maxHeight - clear)));

  @override
  Offset getPositionForChild(Size size, Size child) =>
      Offset((size.width - child.width) / 2, max(clear, (size.height - child.height) / 2));

  @override
  bool shouldRelayout(_BelowTag old) => old.clear != clear;
}
