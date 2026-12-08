import 'package:flutter/material.dart';

import '../core/app_services.dart';
import '../core/commentary.dart' show PunditMoment;
import '../core/theme.dart';
import '../data/models.dart' show Player;
import '../domain/game_mode.dart';
import '../domain/player_index.dart';
import '../domain/tournament.dart';
import '../ui/widgets/buzzer_pad.dart';
import '../ui/widgets/common.dart';
import '../ui/widgets/player_picker.dart';
import '../ui/widgets/tablet_layout.dart';
import 'buzz_race_controller.dart';
import 'game_screen_support.dart';

/// Layout shared by buzzer games (Club Connections, Career Path).
///
/// Portrait: scoreboard → question → timer → buzzers / answer box / result.
/// Landscape ("table mode"): phone flat between two players — each team's
/// buzzer runs down a short end facing its player, the question sits in the
/// middle. Switches automatically when the phone is turned.
class BuzzGameView extends StatelessWidget {
  const BuzzGameView({
    super.key,
    required this.round,
    required this.controller,
    required this.question,
    required this.resolvedDetail,
    required this.timerLabel,
    required this.commentary,
    required this.onFinished,
    this.allowDispute = false,
    this.faceOff,
    this.awaitingFaceOff = false,
    this.onFaceOffReady,
    this.remoteAnswerer,
    this.phoneTeams = const {},
    this.resolvedHeader,
    this.lockedLabel = 'LOCKED OUT',
    this.canPick,
    this.answerIndex,
  });

  /// Names the answer box searches, if not the main list (Hat-Trick: plus
  /// everyone at the set's clubs).
  final PlayerIndex? answerIndex;

  /// See [PlayerPicker.canPick].
  final bool Function(Player)? canPick;

  /// On the buzzer of a team that's had its go.
  final String lockedLabel;

  /// In place of "+2 Thierry Henry" / "NOBODY GOT IT" when the question ends
  /// (Hat-Trick: every team answered, and scored something).
  final Widget? resolvedHeader;

  /// Teams whose players buzz on their own phones (in a face-off: the named
  /// player's phone has joined) — their buzzer isn't on this screen.
  final Set<int> phoneTeams;

  /// Someone answering on their own phone: this screen waits instead of
  /// opening its own answer box.
  final String? remoteAnswerer;

  final RoundContext round;
  final BuzzRaceController controller;
  /// The question, drawn [compact] in table mode where height is tight.
  final Widget Function(bool compact) question;
  final Widget resolvedDetail;
  final String timerLabel;
  final String? commentary;
  final VoidCallback onFinished;
  final bool allowDispute;

  /// Set when this question is a head-to-head between named players.
  final FaceOff? faceOff;

  /// Show the face-off intro instead of the question until [onFaceOffReady].
  final bool awaitingFaceOff;
  final VoidCallback? onFaceOffReady;

  @override
  Widget build(BuildContext context) {
    final view = ListenableBuilder(
      listenable: Listenable.merge([round.tournament, answerTyping]),
      builder: (context, _) => _build(context),
    );
    // A tablet on its side: teams get the whole screen (buzzers down each
    // side). Solo stays the upright layout in the middle.
    return round.tournament.teamCount > 1 ? WideOnTablet(child: view) : view;
  }

  /// Answering on a sideways tablet: the upright layout, centred, not
  /// stretched across the whole screen.
  Widget _centred(BuildContext context, Widget child) => TabletLayout.sidewaysTablet(context)
      ? Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 620), child: child))
      : child;

  /// The question card shakes on a wrong answer ([MissShake]).
  Widget _shaking(Widget q) => MissShake(
        trigger: controller.wrongSerial == 0 ? null : Object.hash(controller, controller.wrongSerial),
        child: q,
      );

  Widget _build(BuildContext context) {
    final c = controller;
    final t = round.tournament;
    final services = AppScope.of(context);
    final size = MediaQuery.sizeOf(context);
    final deviceSideways = size.width > size.height;
    // Answering: the clock, the answer box and the question — always upright.
    // In table mode the answer box must not be drawn sideways: phone browsers
    // can't type into a rotated box (keyboard glitches), so the answering
    // player gets an upright screen, then it flips back to table mode.
    // Depends on the phase only — switching layout when the keyboard opens
    // rebuilt the answer box, which closed the keyboard again (typing loop bug).
    // Solo: no buzzer — the answer box is open for the whole clock.
    final solo = t.teamCount == 1;
    final answeringUpright = c.phase == BuzzPhase.answering || (solo && c.phase == BuzzPhase.open && c.soloAnswering);
    if (answeringUpright && remoteAnswerer != null) {
      return Scaffold(
        body: PitchBackground(
          child: SafeArea(
            child: _centred(context, Column(children: [
              Scoreboard(tournament: t, highlightTeam: c.answeringTeam),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: TimerBar(fraction: c.secondsLeft / c.phaseSeconds, seconds: c.secondsLeft, height: 10),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(children: [
                  const Icon(Icons.phone_iphone_rounded, color: Palette.yellow, size: 40),
                  Text('${remoteAnswerer!.toUpperCase()} IS ANSWERING', textAlign: TextAlign.center,
                      style: AppText.headline(30)),
                  Text('on their phone', style: AppText.label(15)),
                ]),
              ),
              Expanded(child: SingleChildScrollView(child: _shaking(question(false)))),
            ])),
          ),
        ),
      );
    }
    if (answeringUpright) {
      return Scaffold(
        resizeToAvoidBottomInset: true,
        body: PitchBackground(
          child: SafeArea(
            // The question (its one-line form) on top, then the clock and the
            // answer box with its drop-down, all above where the keyboard comes
            // up. The question stays put while typing (never swapped in and
            // out), so the answer box is never rebuilt and the keyboard stays up.
            child: _centred(context, Column(children: [
              ConstrainedBox(
                // Typing: smaller still, so the names under the answer box
                // aren't hidden by the keyboard (phone browsers don't make
                // room for it).
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * (answerTyping.value ? 0.2 : 0.3)),
                child: SingleChildScrollView(child: _shaking(question(true))),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: TimerBar(fraction: c.secondsLeft / c.phaseSeconds, seconds: c.secondsLeft, height: 10),
              ),
              Flexible(fit: FlexFit.loose, child: _bottom(context, services)),
            ])),
          ),
        ),
      );
    }
    if (deviceSideways || t.tableMode) {
      // Phone turned sideways: draw as-is. Table mode chosen on an upright
      // phone (rotation lock, browser tab): draw it turned for them.
      return Scaffold(
        resizeToAvoidBottomInset: true,
        body: PitchBackground(
          child: SafeArea(
            child: RotatedBox(
              quarterTurns: deviceSideways ? 0 : 1,
              child: _tableMode(context, services, canExit: !deviceSideways),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: PitchBackground(
        child: SafeArea(
          child: Column(children: [
            Scoreboard(tournament: t, highlightTeam: c.answeringTeam),
            CommentaryBanner(
              text: commentary,
              child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 0),
              child: Row(children: [
                Text(c.mode.title.toUpperCase(), style: AppText.label(16, color: Palette.yellow)),
                const SizedBox(width: 10),
                Text('Q ${c.questionIndex + 1}/${c.questions.length}', style: AppText.label(16)),
                const Spacer(),
                if (t.teamCount > 1)
                TextButton.icon(
                  onPressed: () => t.tableMode = true,
                  icon: const Icon(Icons.table_restaurant_rounded, color: Palette.yellow, size: 20),
                  label: Text('TABLE MODE', style: AppText.label(13, color: Palette.yellow)),
                ),
                if (round.multiplier > 1)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                    decoration: BoxDecoration(color: Palette.gold, borderRadius: BorderRadius.circular(8)),
                    child: Text('x${round.multiplier} POINTS', style: AppText.headline(16, color: Palette.pitchDeep)),
                  ),
              ]),
            ),
            ),
            if (awaitingFaceOff && faceOff != null)
              Expanded(
                child: FaceOffIntro(
                  players: [
                    for (final team in faceOff!.players.keys.toList()..sort())
                      (faceOff!.nameFor(team), t.config.teams[team].colorIndex, t.teamName(team)),
                  ],
                  questionNumber: c.questionIndex + 1,
                  onReady: onFaceOffReady,
                ),
              )
            else ...[
            if (faceOff != null && (c.phase == BuzzPhase.open || c.phase == BuzzPhase.answering))
              _FaceOffBanner(faceOff: faceOff!, tournament: t),
            _shaking(question(false)),
            if (c.phase == BuzzPhase.open || c.phase == BuzzPhase.answering)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(c.phase == BuzzPhase.answering ? 'ANSWER CLOCK' : timerLabel, style: AppText.label(15)),
                  const SizedBox(height: 4),
                  TimerBar(fraction: c.secondsLeft / c.phaseSeconds, seconds: c.secondsLeft),
                ]),
              ),
            Expanded(child: _bottom(context, services)),
            ],
          ]),
        ),
      ),
    );
  }

  /// Landscape: buzzers down both short ends, everything else in the middle.
  Widget _tableMode(BuildContext context, AppServices services, {required bool canExit}) {
    final c = controller;
    final t = round.tournament;
    // Teams buzzing on their own phones get no buzzer on this screen.
    final here = [for (var i = 0; i < t.teamCount; i++) if (!phoneTeams.contains(i)) i];
    final left = [for (var i = 0; i < here.length; i += 2) here[i]];
    final right = [for (var i = 1; i < here.length; i += 2) here[i]];
    // A tablet on a stand or flat on the table, everyone looking at it from
    // the front: buzzers upright and wide, the question full size.
    final big = TabletLayout.sidewaysTablet(context);

    Widget pad(int team, int quarterTurns) => Padding(
                  padding: const EdgeInsets.all(5),
                  child: TeamBuzzer(
                    name: faceOff == null
                        ? t.teamName(team)
                        : '${faceOff!.nameFor(team)} · ${t.teamName(team)}',
                    colorIndex: t.config.teams[team].colorIndex,
                    enabled: c.canBuzz(team) && !awaitingFaceOff && !phoneTeams.contains(team),
                    locked: c.lockedOut.contains(team),
                    lockedLabel: lockedLabel,
                    onPhone: phoneTeams.contains(team),
                    onBuzz: () {
                      primeKeyboardIfTyping(services.voice);
                      c.buzz(team);
                    },
                    quarterTurns: big ? 0 : quarterTurns,
                  ),
                );

    Widget side(List<int> teams, int quarterTurns) => SizedBox(
          width: big ? MediaQuery.sizeOf(context).width * 0.22 : 118,
          child: Column(children: [
            for (final team in teams) Expanded(child: pad(team, quarterTurns)),
          ]),
        );

    Widget centre() {
      if (awaitingFaceOff && faceOff != null) {
        return _TableFaceOffIntro(
          faceOff: faceOff!,
          tournament: t,
          left: [for (var i = 0; i < t.teamCount; i += 2) i],
          right: [for (var i = 1; i < t.teamCount; i += 2) i],
          questionNumber: c.questionIndex + 1,
          onReady: onFaceOffReady,
        );
      }
      return Column(children: [
        // compact score line
        CommentaryBanner(
          text: commentary,
          child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 2),
          child: Row(children: [
            Text(c.mode.title.toUpperCase(), style: AppText.label(13, color: Palette.yellow)),
            const SizedBox(width: 8),
            Text('Q ${c.questionIndex + 1}/${c.questions.length}', style: AppText.label(13)),
            if (canExit)
              IconButton(
                tooltip: 'Leave table mode',
                visualDensity: VisualDensity.compact,
                onPressed: () => t.tableMode = false,
                icon: const Icon(Icons.stay_current_portrait_rounded, color: Palette.muted, size: 20),
              ),
            if (round.multiplier > 1) ...[
              const SizedBox(width: 8),
              Text('x${round.multiplier}', style: AppText.label(13, color: Palette.gold)),
            ],
            const Spacer(),
            for (var i = 0; i < t.teamCount; i++)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: TeamChip(name: '${t.teamName(i)} ${t.scores[i]}', colorIndex: t.config.teams[i].colorIndex, size: 13),
              ),
          ]),
        ),
        ),
        if (faceOff != null && (c.phase == BuzzPhase.open || c.phase == BuzzPhase.answering))
          _FaceOffBanner(faceOff: faceOff!, tournament: t),
        Expanded(
          child: c.phase == BuzzPhase.open
              ? SingleChildScrollView(
                  child: Column(children: [
                    _shaking(question(!big)),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
                      child: TimerBar(fraction: c.secondsLeft / c.phaseSeconds, seconds: c.secondsLeft, height: 10),
                    ),
                    TextButton(onPressed: c.giveUp, child: Text('NOBODY KNOWS - SKIP', style: AppText.label(13))),
                  ]),
                )
              : Column(children: [
                  if (c.phase == BuzzPhase.answering)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
                      child: TimerBar(fraction: c.secondsLeft / c.phaseSeconds, seconds: c.secondsLeft, height: 10),
                    ),
                  Expanded(child: _bottom(context, services)),
                ]),
        ),
      ]);
    }

    // A big sideways tablet: the buzzers in a row along the bottom edge,
    // edge to edge (nearest everyone, no hands over the question), the
    // question across the full width above.
    // Face-off intro: just the two names (left and right, where their
    // buzzers will be) and the Ready button - no buzzers yet.
    if (big && awaitingFaceOff && faceOff != null) return centre();
    if (big && here.isNotEmpty) {
      return Column(children: [
        Expanded(child: centre()),
        SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.3,
          child: Row(children: [for (final team in here) Expanded(child: pad(team, 0))]),
        ),
      ]);
    }
    return Row(children: [
      if (left.isNotEmpty) side(left, 1),
      Expanded(child: centre()),
      if (right.isNotEmpty) side(right, 3),
    ]);
  }

  Widget _bottom(BuildContext context, AppServices services) {
    final c = controller;
    final t = round.tournament;
    if (c.phase == BuzzPhase.open && t.teamCount == 1 && !c.soloAnswering) {
      // Solo: one big Answer button under the full-size question, like the
      // buzzers in a match. The clock's already running.
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
        child: Column(children: [
          Expanded(
            child: TeamBuzzer(
              name: 'ANSWER',
              colorIndex: t.config.teams.first.colorIndex,
              enabled: true,
              locked: false,
              onBuzz: () {
                primeKeyboardIfTyping(services.voice);
                c.startSoloAnswer();
              },
            ),
          ),
          TextButton(
            onPressed: c.giveUp,
            child: Text('NO IDEA - SKIP', style: AppText.label(13)),
          ),
        ]),
      );
    }
    if (c.phase == BuzzPhase.open && t.teamCount == 1) {
        // Solo, after tapping Answer: the answer box (keyboard or mic).
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          child: PlayerPicker(
            key: ValueKey('solo-${c.questionIndex}'),
            index: answerIndex ?? services.repo.players,
            voice: services.voice,
            onPick: c.submitSolo,
            isAnswer: c.isRightAnswer,
            canPick: canPick,
            onPass: c.giveUp,
          ),
        );
    }
    if (c.phase == BuzzPhase.open) {
        // Everyone who can buzz has it on their own phone: no buzzers here.
        final inPlay = faceOff?.players.keys.toSet() ?? {for (var i = 0; i < t.teamCount; i++) i};
        if (phoneTeams.isNotEmpty && inPlay.every(phoneTeams.contains)) {
          return Column(children: [
            Expanded(
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.phone_iphone_rounded, color: Palette.yellow, size: 56),
                  const SizedBox(height: 8),
                  Text(
                    faceOff == null
                        ? 'BUZZ ON YOUR PHONES'
                        : 'BUZZ ON YOUR PHONES:\n${faceOff!.players.values.join(' v ')}',
                    textAlign: TextAlign.center,
                    style: AppText.headline(30),
                  ),
                ]),
              ),
            ),
            TextButton(onPressed: c.giveUp, child: Text('NOBODY KNOWS - SKIP', style: AppText.label(14))),
          ]);
        }
        return Column(children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: BuzzerPad(
                tournament: t,
                canBuzz: c.canBuzz,
                onBuzz: (team) {
                  primeKeyboardIfTyping(services.voice);
                  c.buzz(team);
                },
                lockedOut: c.lockedOut,
                lockedLabel: lockedLabel,
                faceOff: faceOff,
                onPhone: phoneTeams,
              ),
            ),
          ),
          TextButton(onPressed: c.giveUp, child: Text('NOBODY KNOWS - SKIP', style: AppText.label(14))),
        ]);
    }
    if (c.phase == BuzzPhase.answering) {
        final team = c.answeringTeam!;
        final colour = t.config.teams[team].colorIndex;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          child: Column(children: [
            Row(children: [
              TeamChip(
                name: faceOff == null ? t.teamName(team) : faceOff!.nameFor(team),
                colorIndex: colour,
                size: 20,
              ),
              const SizedBox(width: 10),
              Text('YOUR ANSWER', style: AppText.headline(22)),
            ]),
            const SizedBox(height: 10),
            PlayerPicker(
              key: ValueKey('pick-${c.questionIndex}-$team-${c.lockedOut.length}'),
              index: answerIndex ?? services.repo.players,
              voice: services.voice,
              accent: Palette.team(colour),
              onPick: c.submit,
              isAnswer: c.isRightAnswer,
              canPick: canPick,
              onPass: c.pass,
              onDisputed: allowDispute ? (_, allowed) => c.submitDisputed(allowed: allowed) : null,
            ),
          ]),
        );
    }
    {
        final o = c.outcome;
        // The answers scroll; Next stays pinned at the bottom, so nothing that
        // appears above it (commentary, "show all") can shift it under a tap.
        return Column(children: [
          Expanded(
            child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(children: [
            if (resolvedHeader case final header?)
              header
            else if (o != null && o.scored) ...[
              TeamChip(
                name: faceOff == null ? t.teamName(o.team!) : '${faceOff!.nameFor(o.team!)} · ${t.teamName(o.team!)}',
                colorIndex: t.config.teams[o.team!].colorIndex,
                size: 22,
              ),
              const SizedBox(height: 8),
              // Solo: this question's points out of 20 (for a score out of 100).
              Text(t.teamCount == 1 ? '+${c.lastSolo}' : '+${o.points * round.multiplier}',
                  style: AppText.headline(64, color: Palette.yellow)),
              Text(
                o.disputed ? 'Room-approved answer' : o.player!.name,
                textAlign: TextAlign.center,
                style: AppText.headline(30),
              ),
              if (o.bonus) Text('RARE PICK BONUS', style: AppText.label(15, color: Palette.gold)),
            ] else
              Text('NOBODY GOT IT', style: AppText.headline(40, color: Palette.danger)),
            const SizedBox(height: 12),
            resolvedDetail,
          ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: BigButton(
              label: c.isLastQuestion ? 'Finish round' : 'Next question',
              icon: c.isLastQuestion ? Icons.flag : Icons.arrow_forward,
              onPressed: () {
                if (c.isLastQuestion) {
                  c.next();
                  onFinished();
                } else {
                  c.next();
                }
              },
            ),
          ),
        ]);
    }
  }
}

/// "FACE-OFF: SAM v JORDAN — only you two".
class _FaceOffBanner extends StatelessWidget {
  const _FaceOffBanner({required this.faceOff, required this.tournament});
  final FaceOff faceOff;
  final Tournament tournament;

  @override
  Widget build(BuildContext context) {
    final teams = faceOff.players.keys.toList()..sort();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 2),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Palette.danger.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(children: [
        Text('FACE-OFF', style: AppText.label(16, color: Colors.white)),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final (i, team) in teams.indexed) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text('v', style: AppText.headline(20, color: Colors.white)),
                ),
              TeamChip(name: faceOff.nameFor(team), colorIndex: tournament.config.teams[team].colorIndex, size: 26),
            ],
          ]),
        ),
        Text('Only these players can answer', style: AppText.label(15, color: Colors.white)),
      ]),
    );
  }
}

/// Full-screen warning before a face-off question, so the two named players
/// can step up before anything is revealed. Joined phones show it too, with
/// no button (the host phone starts the question).
class FaceOffIntro extends StatelessWidget {
  const FaceOffIntro({
    super.key,
    required this.players,
    required this.questionNumber,
    this.onReady,
    this.showButton = true,
    this.message = 'Step up to the phone.\nEveryone else - hands off, no helping!',
  });

  /// (player name, team colour, team name) for each side.
  final List<(String, int, String)> players;
  final int questionNumber;
  final VoidCallback? onReady;
  final bool showButton;
  final String message;

  @override
  Widget build(BuildContext context) {
    // Only the headline block scales to fit, using all the height there is;
    // the instructions and button keep their fixed size below it.
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Column(children: [
        Expanded(
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.6, end: 1),
                  duration: const Duration(milliseconds: 600),
                  curve: Curves.elasticOut,
                  builder: (context, v, child) => Transform.scale(scale: v, child: child),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.flash_on_rounded, color: Palette.danger, size: 80),
                    Text('FACE-OFF', style: AppText.headline(96, color: Palette.danger).copyWith(height: 1.0)),
                  ]),
                ),
                Text('QUESTION $questionNumber', style: AppText.label(22)),
                const SizedBox(height: 16),
                for (final (i, (name, colour, team)) in players.indexed) ...[
                  if (i > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text('V', style: AppText.headline(52, color: Palette.muted).copyWith(height: 1.0)),
                    ),
                  TeamChip(name: name, colorIndex: colour, size: 88),
                  const SizedBox(height: 2),
                  Text(team.toUpperCase(), style: AppText.label(26)),
                ],
              ]),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, height: 1.35, color: Palette.text, fontWeight: FontWeight.w600),
        ),
        if (showButton) ...[
          const SizedBox(height: 16),
          BigButton(label: 'Ready - show question', icon: Icons.visibility_rounded, onPressed: onReady),
        ],
      ]),
    );
  }
}

/// Table-mode face-off: each named player's name sits big on their own
/// team's side (next to their buzzer), same way up as everything else so the
/// group can read it; FACE-OFF and Ready fill the middle.
class _TableFaceOffIntro extends StatelessWidget {
  const _TableFaceOffIntro({
    required this.faceOff,
    required this.tournament,
    required this.left,
    required this.right,
    required this.questionNumber,
    required this.onReady,
  });
  final FaceOff faceOff;
  final Tournament tournament;
  final List<int> left;
  final List<int> right;
  final int questionNumber;
  final VoidCallback? onReady;

  Widget _names(List<int> teams) => Expanded(
        flex: 2,
        child: Column(children: [
          for (final team in teams)
            if (faceOff.players.containsKey(team))
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        TeamChip(
                          name: faceOff.nameFor(team),
                          colorIndex: tournament.config.teams[team].colorIndex,
                          size: 56,
                        ),
                        const SizedBox(height: 4),
                        Text(tournament.teamName(team).toUpperCase(), style: AppText.label(18)),
                      ]),
                    ),
                  ),
                ),
              ),
        ]),
      );

  @override
  Widget build(BuildContext context) => Row(children: [
        _names(left),
        Expanded(
          flex: 3,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.flash_on_rounded, color: Palette.danger, size: 64),
                    Text('FACE-OFF', style: AppText.headline(96, color: Palette.danger)),
                    Text('QUESTION $questionNumber', style: AppText.label(22)),
                    const SizedBox(height: 10),
                    Text('Everyone else - hands off!', style: AppText.headline(30, weight: FontWeight.w700)),
                  ]),
                ),
              ),
              const SizedBox(height: 10),
              BigButton(label: 'Ready - show question', icon: Icons.visibility_rounded, onPressed: onReady, height: 72),
            ]),
          ),
        ),
        if (right.isNotEmpty) _names(right),
      ]);
}

/// Per-question face-off state for buzzer games: rolls a face-off when a new
/// question starts and credits the named player who scores.
class FaceOffTracker {
  FaceOffTracker(this.round);
  final RoundContext round;
  FaceOff? current;
  int _question = -1;
  int _credited = -1;

  /// True while the face-off intro is showing: question hidden, clock frozen.
  bool awaitingReady = false;

  void ready() => awaitingReady = false;

  /// Call once after creating the controller, then on every change.
  void sync(BuzzRaceController c) {
    if (c.questionIndex != _question) {
      _question = c.questionIndex;
      current = round.tournament.maybeFaceOff();
      awaitingReady = current != null;
    }
    final o = c.outcome;
    final f = current;
    if (f != null && o != null && o.scored && c.eventSerial != _credited) {
      _credited = c.eventSerial;
      round.tournament.creditPlayer(o.team!, f.nameFor(o.team!), o.points * round.multiplier);
    }
  }
}

/// A pundit line for what just happened in a buzzer question, if it earns one:
/// an obvious answer missed (face-off pair → Carragher; a team tried and failed
/// → "the game's gone"; nobody even buzzed → Neville), or a team's second
/// wrong answer in a row (McCarthy).
PunditMoment? punditMoment(BuzzRaceController c, {required bool faceOff}) {
  final e = c.lastEvent;
  final missedIt = c.phase == BuzzPhase.resolved && !(c.outcome?.scored ?? false) &&
      (e == GameEvent.nobodyGotIt || e == GameEvent.timeUp);
  if (missedIt && c.currentIsObvious) {
    if (faceOff) return PunditMoment.faceOffMiss;
    return c.lockedOut.isNotEmpty ? PunditMoment.triedAndMissed : PunditMoment.nobodyTried;
  }
  final wrongNow = e == GameEvent.wrong || (e == GameEvent.timeUp && c.phase != BuzzPhase.resolved) || missedIt;
  if (wrongNow && c.lastWrongStreak == 2) return PunditMoment.wrongAgain;
  return null;
}

/// Shown when the database has run out of fresh challenges for this mode.
class OutOfChallenges extends StatelessWidget {
  const OutOfChallenges({super.key, required this.mode, required this.onContinue});
  final GameModeId mode;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: PitchBackground(
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text('OUT OF FRESH ${mode.title.toUpperCase()}', textAlign: TextAlign.center, style: AppText.headline(34)),
                const SizedBox(height: 12),
                const Text(
                  'You’ve played every challenge we have for this game in this match. More are coming with the full database.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Palette.muted),
                ),
                const SizedBox(height: 24),
                BigButton(label: 'Spin again', onPressed: onContinue),
              ]),
            ),
          ),
        ),
      );
}

class LoadingRound extends StatelessWidget {
  const LoadingRound({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold(
        body: PitchBackground(child: Center(child: CircularProgressIndicator(color: Palette.yellow))),
      );
}
