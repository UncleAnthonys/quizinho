import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../data/models.dart';
import '../../domain/game_mode.dart';
import '../../domain/tournament.dart';
import '../../domain/warm_up_cup.dart';
import '../../multiplayer/buzz_bridge.dart';
import '../../demo/demo_pick.dart';
import '../buzz_game_view.dart';
import '../game_screen_support.dart';
import 'club_connections_controller.dart';

class ClubConnectionsScreen extends StatefulWidget {
  const ClubConnectionsScreen({super.key, required this.round});
  final RoundContext round;

  @override
  State<ClubConnectionsScreen> createState() => _ClubConnectionsScreenState();
}

class _ClubConnectionsScreenState extends State<ClubConnectionsScreen>
    with TickerProviderStateMixin<ClubConnectionsScreen>, GameScreenSupport<ClubConnectionsScreen> {
  static const _mode = GameModeId.clubConnections;
  ClubConnectionsController? _c;
  late final FaceOffTracker _faces = FaceOffTracker(widget.round);
  bool _empty = false;
  bool _showAll = false;

  @override
  void initState() {
    super.initState();
    allowTableMode();
    _load();
  }

  Future<void> _load() async {
    final t = widget.round.tournament;
    final source = services.challenges;
    final qs = <ClubConnection>[];
    for (var i = 0; i < t.config.questionsPerRound; i++) {
      final q = demoPick != null
          ? (i == 0 ? await source.fixedConnection(demoPick!) : null)
          : t.config.warmUp
          ? (i < WarmUpCup.of(t.teamCount).connections.length
              ? await source.fixedConnection(WarmUpCup.of(t.teamCount).connections[i])
              : null)
          // Steering clear of players and clubs that have already come up.
          : await source.leastRepeating<ClubConnection>(
              'conn',
              (skip) => source.clubConnection(t.config.difficulty, {...t.usedIds(_mode), ...skip},
                  eras: t.config.eraMask, genders: t.config.genderMask, record: false),
              (c) => c.id,
              (c) => t.repeats(players: _stars(c), clubs: [c.clubA.id, c.clubB.id]));
      if (q == null) break;
      t.markUsed(_mode, q.id);
      // Its best-known answers are the ones everyone says (and the reveal shows).
      t.noteSeen(players: _stars(q), clubs: [q.clubA.id, q.clubB.id]);
      qs.add(q);
    }
    if (!mounted) return;
    if (qs.isEmpty) {
      setState(() => _empty = true);
      return;
    }
    final c = ClubConnectionsController(teamCount: t.teamCount, questions: qs, answerSeconds: t.config.answerSeconds);
    _faces.sync(c);
    c.addListener(() {
      _faces.sync(c);
      handleEvent(c.eventSerial, c.lastEvent,
          miss: c.lastMiss,
          moment: punditMoment(c, faceOff: _faces.current != null),
          clock: c.secondsLeft,
          matchStart: t.rounds.isEmpty,
          buzzColour: c.answeringTeam == null ? null : t.config.teams[c.answeringTeam!].colorIndex);
      if (c.questionIndex != _lastQuestion) {
        _lastQuestion = c.questionIndex;
        _showAll = false;
      }
      if (mounted) setState(() {});
    });
    final room = roomFor(t);
    if (room != null) {
      final players = services.repo.players;
      _bridge = BuzzBridge(
        room: room,
        controller: c,
        tournament: t,
        players: players,
        title: 'CLUB CONNECTIONS',
        prompt: 'Name a player who has played for both',
        question: () => {
          'clubs': [c.current.clubA.name, c.current.clubB.name],
          'clock': c.lockedOut.isEmpty ? 'BUZZ IN' : 'STEAL IT',
        },
        answerIds: () => c.current.answerIds,
        reveal: () => ([for (final id in c.current.answerIds) if (players.byId(id) case final p?) p]
              ..sort((a, b) => b.fame.compareTo(a.fame)))
            .map((p) => p.name)
            .toList(),
        faceOff: () => _faces.current,
        paused: () => _faces.awaitingReady,
        multiplier: widget.round.multiplier,
      )
        ..addListener(() {
          if (mounted) setState(() {});
        })
        ..start();
    }
    setState(() => _c = c);
    startClock((dt) {
      if (!_faces.awaitingReady) c.advance(dt);
    });
  }

  /// A pair's best-known answers (up to three): the ones people will say.
  List<String> _stars(ClubConnection c) {
    final players = services.repo.players;
    final ranked = [for (final id in c.answerIds) if (players.byId(id) case final p?) p]
      ..sort((a, b) => b.fame.compareTo(a.fame));
    return [for (final p in ranked.take(3)) p.id];
  }

  /// Plays the question on the room's phones, when there is a room.
  BuzzBridge? _bridge;

  int _lastQuestion = 0;

  @override
  void dispose() {
    disposeGameSupport();
    _bridge?.dispose();
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_empty) {
      return OutOfChallenges(
        mode: _mode,
        onContinue: () => widget.round.onComplete(RoundResult.empty(_mode, widget.round.tournament.teamCount)),
      );
    }
    final c = _c;
    if (c == null) return const LoadingRound();
    final q = c.current;
    final players = services.repo.players;
    final answers = [for (final id in q.answerIds) players.byId(id)?.name ?? id]..sort();

    return BuzzGameView(
      round: widget.round,
      controller: c,
      commentary: commentaryText,
      timerLabel: c.lockedOut.isEmpty ? 'BUZZ IN' : 'STEAL IT',
      allowDispute: true,
      onFinished: () => widget.round.onComplete(c.result()),
      faceOff: _faces.current,
      remoteAnswerer: _bridge?.remote?.name,
      phoneTeams: _bridge?.phoneTeams() ?? const {},
      awaitingFaceOff: _faces.awaitingReady,
      onFaceOffReady: () => setState(_faces.ready),
      question: (compact) => ClubsCard(a: q.clubA.name, b: q.clubB.name, compact: compact),
      resolvedDetail: Column(children: [
        Text(
          answers.length == 1 ? 'THE ONLY ANSWER IN OUR DATABASE' : '${answers.length} ANSWERS IN OUR DATABASE',
          style: AppText.label(13),
        ),
        const SizedBox(height: 8),
        if (_showAll || answers.length <= 6)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            runSpacing: 6,
            children: [for (final a in answers) Chip(label: Text(a), backgroundColor: Palette.card)],
          )
        else
          TextButton(
            onPressed: () => setState(() => _showAll = true),
            child: Text('SHOW ALL ANSWERS', style: AppText.label(15, color: Palette.yellow)),
          ),
      ]),
    );
  }

}

class ClubsCard extends StatelessWidget {
  const ClubsCard({required this.a, required this.b, this.compact = false});
  final String a;
  final String b;

  /// Table mode: both clubs on one line.
  final bool compact;

  @override
  Widget build(BuildContext context) => compact
      ? Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Palette.line),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(a.toUpperCase(), style: AppText.headline(40)),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: Icon(Icons.swap_horiz_rounded, color: Palette.yellow, size: 36),
                ),
                Text(b.toUpperCase(), style: AppText.headline(40)),
              ]),
            ),
          ),
        )
      : Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Palette.line),
          ),
          child: Column(children: [
            FittedBox(fit: BoxFit.scaleDown, child: Text(a.toUpperCase(), style: AppText.headline(46))),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Icon(Icons.swap_vert_rounded, color: Palette.yellow, size: 34),
            ),
            FittedBox(fit: BoxFit.scaleDown, child: Text(b.toUpperCase(), style: AppText.headline(46))),
          ]),
        ),
      );
}
