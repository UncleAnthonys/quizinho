import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../domain/player_index.dart';
import '../domain/tournament.dart';
import '../games/buzz_race_controller.dart';
import '../games/teaser/teaser_controller.dart';
import '../ui/widgets/player_picker.dart';
import 'room.dart';

/// Runs a buzzer game (Club Connections, Career Path) across the room's phones,
/// from the host phone: puts the question on every phone, takes buzzes from
/// them — the earliest by the database's clock wins — and feeds the buzzing
/// phone's answer into the game. Everyone on a team can buzz; in a face-off
/// only the two named players' phones can.
class BuzzBridge extends ChangeNotifier {
  BuzzBridge({
    required this.room,
    required this.controller,
    required this.tournament,
    required this.players,
    required this.title,
    required this.prompt,
    required this.question,
    required this.answerIds,
    required this.reveal,
    required this.faceOff,
    required this.paused,
    this.multiplier = 1,
    this.wrap,
  });

  /// What the phones are shown instead of the question, or null for the
  /// question itself (the teaser between games: the table, with it tucked in).
  final Map<String, Object?>? Function(Map<String, Object?> view)? wrap;

  /// [wrap] has changed its mind: send the phones what it says now.
  void republish() {
    _lastShape = null;
    _publish();
  }

  /// 2 on a wildcard round: points shown on the phones match the host.
  final int multiplier;

  /// The face-off intro is up: the clock's stopped and nobody can buzz yet.
  final bool Function() paused;

  final HostRoom room;
  final BuzzTarget controller;
  final Tournament tournament;
  final PlayerIndex players;
  final String title;
  final String prompt;

  /// What the question shows right now, for the phones to draw with the same
  /// widgets as the host: {"clubs": [a, b]} or {"spells": [...], "shown",
  /// "highlight", "worth"}.
  final Map<String, Object?> Function() question;

  /// Right answers, so the answering phone can judge speech like the host does.
  final Set<String> Function() answerIds;

  /// Shown when the question ends ("It was Tim Cahill", the full answer list).
  final List<String> Function() reveal;
  final FaceOff? Function() faceOff;

  /// The phone answering now (null = nobody, or answering on the host phone).
  RoomMember? remote;

  /// Buzzes that came in within a moment of each other: the earliest wins.
  final List<RemoteBuzz> _pending = [];
  Timer? _window;
  static const _fairnessWindow = Duration(milliseconds: 200);
  final List<StreamSubscription<Object?>> _subs = [];

  String get questionKey => '${tournament.rounds.length}-${controller.tag}';

  void start() {
    _lastPhase = controller.phase;
    _subs.add(room.buzzes.listen(_onBuzz));
    _subs.add(room.answers.listen(_onAnswer));
    controller.addListener(_onChange);
    _publish();
  }

  void _onBuzz(RemoteBuzz b) {
    if (b.tap != null) _noteDelay(b.device, b.received - b.tap!);
    if (b.question != questionKey || paused()) return;
    // The main phone's own buzz counted at once; this one was tapped first.
    if (_hostTap != null && b.tappedAt < _hostTap! && _takeOver(b)) return;
    if (controller.phase != BuzzPhase.open) return;
    _pending.add(b);
    _window ??= Timer(_fairnessWindow, _decide);
  }

  // ---- fair against the main phone's own buzzers -------------------------
  // A buzz on the main phone counts the moment it's pressed; one from a
  // joined phone takes ~0.2-0.6 s to arrive. Every buzz carries when it was
  // tapped on the shared clock (ServerClock), so for a short while after the
  // main phone's buzz, a phone buzz that was really tapped earlier takes
  // the answer over. How long: the slowest joined phone's recent delay.

  /// When the main phone's buzz was pressed (shared clock), while a phone's
  /// earlier tap could still turn up; null otherwise.
  int? _hostTap;
  Timer? _hostWindow;

  /// Recent delays (tap to the main phone hearing it), per phone.
  final Map<String, List<int>> _delays = {};

  void _noteDelay(String device, int ms) {
    if (ms < 0 || ms > 5000) return;
    final d = _delays.putIfAbsent(device, () => []);
    d.add(ms);
    if (d.length > 5) d.removeAt(0);
  }

  /// How long to wait for an earlier phone tap: the slowest phone that
  /// could buzz, plus a margin. Before any are measured, most of a second -
  /// a phone's buzz can take that long to cross (the database is in the US),
  /// and a window that closes before it lands hands the main phone a buzz it
  /// didn't win.
  Duration _waitForPhones() {
    final ds = [
      for (final m in room.members.values)
        if (room.online(m.device) && controller.couldBuzz(m.team)) ...?_delays[m.device],
    ];
    final ms = ds.isEmpty ? 900 : ds.reduce(max) + 250;
    return Duration(milliseconds: ms.clamp(400, 1500));
  }

  /// Joined phones that could still buzz this question.
  bool _phonesInPlay() =>
      room.serverClock.synced &&
      room.members.values.any((m) => room.online(m.device) && controller.couldBuzz(m.team));

  /// The main phone buzzed (a team answering there, no phone answering).
  void _hostBuzzed() {
    if (!_phonesInPlay()) return;
    _hostTap = room.serverClock.now;
    _hostWindow?.cancel();
    _hostWindow = Timer(_waitForPhones(), () => _hostTap = null);
    // Phone buzzes already in hand but not yet judged (the 0.2 s window).
    final waiting = [..._pending]..sort((a, b) => a.tappedAt.compareTo(b.tappedAt));
    _pending.clear();
    _window?.cancel();
    _window = null;
    for (final b in waiting) {
      if (b.tappedAt < _hostTap! && _takeOver(b)) return;
    }
  }

  /// [b]'s phone answers instead of the main phone, if it may.
  bool _takeOver(RemoteBuzz b) {
    final m = room.members[b.device];
    if (m == null || controller.phase != BuzzPhase.answering || remote != null) return false;
    final f = faceOff();
    if (f != null && f.nameFor(m.team) != m.name) return false;
    if (!controller.overturn(m.team)) return false;
    _hostTap = null;
    _hostWindow?.cancel();
    remote = m;
    notifyListeners();
    _publish(); // the phones: it's their turn now
    return true;
  }

  void _decide() {
    _window = null;
    final buzzes = [..._pending]..sort((a, b) => a.tappedAt.compareTo(b.tappedAt));
    _pending.clear();
    if (controller.phase != BuzzPhase.open) return;
    final f = faceOff();
    for (final b in buzzes) {
      final m = room.members[b.device];
      if (m == null || !controller.canBuzz(m.team)) continue;
      if (f != null && f.nameFor(m.team) != m.name) continue;
      remote = m;
      controller.buzz(m.team);
      notifyListeners();
      return;
    }
  }

  void _onAnswer(RemoteAnswer a) {
    final r = remote;
    if (r == null || a.device != r.device || a.question != questionKey) return;
    if (controller.phase != BuzzPhase.answering || controller.answeringTeam != r.team) return;
    if (a.pass) {
      controller.pass();
      return;
    }
    final p = a.playerId == null ? null : players.byId(a.playerId!);
    if (p != null) {
      final c = controller;
      final right = c is BuzzRaceController ? c.isRightAnswer(p) : answerIds().contains(p.id);
      if (right) PlayerPicker.onNamed?.call(p); // remembered for the match (right answers only)
      c.submit(p);
    }
  }

  /// Teams that buzz only on their own phones, so the host screen hides their
  /// buzzer: in a face-off, the named player's phone has joined; otherwise
  /// every player on the team has one (anyone without still needs the host).
  Set<int> phoneTeams() {
    final f = faceOff();
    return {
      for (var t = 0; t < tournament.teamCount; t++)
        if (f != null
            ? f.players[t] != null && room.memberFor(t, f.players[t]!) != null
            : _allOnPhones(t))
          t,
    };
  }

  /// Every named player on [t] has joined on a phone - or the team was set
  /// up with no player names (just "Gav") and someone joined for it.
  bool _allOnPhones(int t) {
    final names = tournament.config.teams[t].players;
    if (names.isEmpty) return room.members.values.any((m) => m.team == t);
    return names.every((n) => room.memberFor(t, n) != null);
  }

  /// A team buzzed on the host phone: they answer there, not on a phone.
  void localBuzz() {
    remote = null;
    notifyListeners();
  }

  BuzzPhase? _lastPhase;

  void _onChange() {
    final phase = controller.phase;
    if (phase == BuzzPhase.answering && _lastPhase == BuzzPhase.open && remote == null) _hostBuzzed();
    if (phase != BuzzPhase.answering) _hostTap = null;
    _lastPhase = phase;
    if (phase != BuzzPhase.answering && remote != null) {
      remote = null;
      notifyListeners();
    }
    _publish();
  }

  Map<String, Object?> _view() {
    final c = controller;
    final f = faceOff();
    final answering = c.answeringTeam;
    final resolved = c.phase == BuzzPhase.resolved || c.phase == BuzzPhase.finished;
    final o = c.outcome;
    return {
      'kind': 'buzz',
      'mode': c.modeName,
      'title': title,
      'q': questionKey,
      'n': c.progress,
      'prompt': prompt,
      // Nothing until the host's face-off intro is dismissed — no head start.
      'question': paused() ? const <String, Object?>{} : question(),
      'round': '${tournament.roundNumber.clamp(1, tournament.totalRounds)}/${tournament.totalRounds}',
      'phase': paused() && c.phase == BuzzPhase.open ? 'ready' : c.phase.name,
      'teams': teamsView(tournament),
      'canBuzz': [for (var i = 0; i < tournament.teamCount; i++) if (c.canBuzz(i)) i],
      if (f != null) 'faceOff': {for (final e in f.players.entries) '${e.key}': e.value},
      if (answering != null)
        'answering': {
          'team': answering,
          'name': remote?.name ?? f?.nameFor(answering) ?? tournament.teamName(answering),
          if (remote != null) 'device': remote!.device,
        },
      if (c.phase == BuzzPhase.answering && remote != null) 'answers': answerIds().toList(),
      // A wrong answer just now: every phone shakes its question card.
      // The teaser shakes on any miss, running out of time too (negative,
      // so it never matches a buzz game's number).
      if (c is TeaserController && c.missShake > 0)
        'miss': {'n': -c.missShake, if (c.lastMiss != null) 'name': c.lastMiss}
      else if (c is BuzzRaceController && c.wrongSerial > 0)
        'miss': {'n': Object.hash(c, c.wrongSerial), if (c.lastMiss != null) 'name': c.lastMiss},
      if (resolved)
        'result': {
          'scored': o?.scored ?? false,
          if (o != null && o.scored) 'team': o.team,
          if (o?.player != null) 'player': o!.player!.name,
          'points': (o?.points ?? 0) * multiplier,
          'reveal': reveal().take(30).toList(),
        },
    };
  }

  String? _lastShape;

  /// The clock as last sent, and how long ago: phones count down from it.
  double? _sentLeft;
  final Stopwatch _sinceSent = Stopwatch();
  static const _resync = Duration(seconds: 3);

  void _publish() {
    final v = _view();
    final ticking = controller.phase == BuzzPhase.open || controller.phase == BuzzPhase.answering;
    // The clock isn't sent every frame — with each change, then every few
    // seconds or whenever it's drifted from the phones' countdown (a reset,
    // a pause), so a phone can never get stuck on a stale clock.
    final shape = jsonEncode(v);
    final sent = _sentLeft;
    final drifted = ticking &&
        !paused() &&
        (sent == null ||
            _sinceSent.elapsed >= _resync ||
            (sent - _sinceSent.elapsedMilliseconds / 1000 - controller.secondsLeft).abs() > 0.5);
    if (shape == _lastShape && !drifted) return;
    _lastShape = shape;
    if (ticking) {
      v['left'] = (controller.secondsLeft * 10).round() / 10;
      v['total'] = (controller.phaseSeconds * 10).round() / 10;
      _sentLeft = controller.secondsLeft;
      _sinceSent
        ..reset()
        ..start();
    } else {
      _sentLeft = null;
    }
    room.show(wrap?.call(v) ?? v);
  }

  @override
  void dispose() {
    _window?.cancel();
    _hostWindow?.cancel();
    controller.removeListener(_onChange);
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}
