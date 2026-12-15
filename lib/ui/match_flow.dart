import 'package:flutter/material.dart';

import '../core/analytics.dart';
import '../core/app_services.dart';
import '../core/theme.dart';
import '../data/teasers.dart';
import '../domain/game_mode.dart';
import '../domain/tournament.dart';
import '../domain/warm_up_cup.dart';
import '../games/bidding_war/bidding_war_screen.dart';
import '../games/career_path/career_path_screen.dart';
import '../games/checkout_501/checkout_screen.dart';
import '../games/club_connections/club_connections_screen.dart';
import '../games/game_screen_support.dart';
import '../games/penalties/shootout_screen.dart';
import '../games/hat_trick/hat_trick_screen.dart';
import '../games/heads_up/heads_up_screen.dart';
import '../games/pointless/pointless_screen.dart';
import '../games/starting_xi/starting_xi_screen.dart';
import '../games/tic_tac_toe/tic_tac_toe_screen.dart';
import '../games/top10/top10_screen.dart';
import '../multiplayer/room.dart';
import 'screens/free_kick_screen.dart';
import 'screens/round_intro_screen.dart';
import 'screens/round_summary_screen.dart';
import 'screens/winner_screen.dart';
import 'teaser/teaser_screens.dart';
import 'widgets/match_table.dart';
import 'widgets/player_picker.dart';

/// Moves a match through: wheel → intro → game → summary → … → winner.
/// Each step replaces the previous route so "back" never lands mid-game.
abstract final class MatchFlow {
  static Route<void> _route(Widget page) => PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 350),
        pageBuilder: (context, animation, secondary) => page,
        transitionsBuilder: (context, animation, secondary, child) =>
            FadeTransition(opacity: animation, child: child),
      );

  /// Joined phones show the rules card for [mode], as the main phone does.
  static void _rules(BuildContext context, Tournament t, GameModeId mode, int multiplier) =>
      AppScope.read(context).room?.showRules(t,
          title: mode.title,
          tagline: mode.tagline,
          rules: mode.rules,
          whoPlays: mode.whoPlays,
          color: mode.color.toARGB32(),
          doublePoints: multiplier > 1);

  /// Joined phones show "eyes on the main screen" with the scores.
  static void _phones(BuildContext context, Tournament t, String what) =>
      AppScope.read(context).room?.showMainScreen(t, what);

  /// Saves the match so it survives the app closing; [pending] = the round
  /// that's about to be (or being) played, replayed from its intro on resume.
  static void _save(AppServices s, Tournament t, {GameModeId? pending, int multiplier = 1}) => s.settings.saveMatch({
        't': t.toJson(),
        if (pending != null) 'pending': {'mode': pending.name, 'multiplier': multiplier},
        if (s.room != null) 'room': s.room!.code,
      });

  /// Carries on a match saved before the app closed (from the home screen).
  static void resume(BuildContext context, Map<String, Object?> saved) {
    final s = AppScope.read(context);
    final t = Tournament.fromJson(Map<String, Object?>.from(saved['t']! as Map));
    if (t == null) {
      s.settings.clearMatch();
      return;
    }
    final code = saved['room'] as String?;
    final link = s.roomLink;
    if (code != null && link != null && s.room?.code != code) s.room = HostRoom.reattach(link, code, history: s.settings.history);
    final pending = saved['pending'] is Map ? saved['pending']! as Map : null;
    final mode = pending == null ? null : GameModeId.fromName('${pending['mode']}');
    final nav = Navigator.of(context);
    if (mode != null) {
      final multiplier = (pending!['multiplier'] as num?)?.toInt() ?? 1;
      _rules(context, t, mode, multiplier);
      nav.push(_route(_Guard(child: RoundIntroScreen(tournament: t, mode: mode, multiplier: multiplier))));
    } else if (t.isFinished) {
      nav.push(_route(WinnerScreen(tournament: t)));
    } else {
      // (The free kick shows itself on joined phones.)
      nav.push(_route(_Guard(child: FreeKickScreen(tournament: t))));
    }
  }

  /// Saves the match as it stands (after the teaser changes hands).
  static void save(BuildContext context, Tournament t) => _save(AppScope.read(context), t);

  /// Kick-off: picks this match's Half-Time Teaser. Its answers are kept out
  /// of Career Path, so no earlier game gives it away.
  static Future<void> _pickTeaser(AppServices s, Tournament t) async {
    if (t.teaser != null || !t.wantsTeaser) return;
    try {
      final bank = await s.teasers;
      final Teaser? pick;
      if (t.config.warmUp) {
        // The same teaser for everyone; seen, so the full game doesn't repeat it.
        pick = bank.byId(WarmUpCup.teaser);
        if (pick != null) s.settings.history.add(TeaserPicker.kind, pick.id);
      } else {
        pick = TeaserPicker(bank: bank, history: s.settings.history, players: s.repo.players)
            .pick(difficulty: t.config.difficulty, eras: t.config.eraMask);
      }
      if (pick == null || t.teaser != null) return;
      t.teaser = TeaserState(pick.id);
      for (final id in pick.answerIds) {
        t.markUsed(GameModeId.careerPath, id);
      }
      // Every game steers clear of its answers, so none gives it away.
      t.noteSeen(players: pick.answerIds);
      _save(s, t);
    } catch (e) {
      debugPrint('No teaser this match: $e');
    }
  }

  /// Where the match is, for the stats when it's abandoned.
  static String _stage = '';

  static Map<String, Object?> _match(Tournament t) =>
      {'free': t.config.warmUp, 'round': t.roundNumber, 'of': t.totalRounds};

  static void toWheel(BuildContext context, Tournament t) {
    final services = AppScope.read(context);
    if (t.rounds.isEmpty) {
      _pickTeaser(services, t);
      Analytics.log('match_start', {
        'free': t.config.warmUp,
        'teams': t.teamCount,
        'rounds': t.totalRounds,
        'level': t.config.difficulty.name,
        'phones': services.room != null,
        'voice': services.settings.voiceOn,
      });
    }
    _stage = 'free kick';
    _save(services, t);
    // (The free kick shows itself on joined phones.)
    Navigator.of(context).pushReplacement(_route(_Guard(child: FreeKickScreen(tournament: t))));
  }

  static void toIntro(BuildContext context, Tournament t, GameModeId mode, int multiplier) {
    _save(AppScope.read(context), t, pending: mode, multiplier: multiplier);
    _rules(context, t, mode, multiplier);
    Navigator.of(context).pushReplacement(
        _route(_Guard(child: RoundIntroScreen(tournament: t, mode: mode, multiplier: multiplier))));
  }

  static void toGame(BuildContext context, Tournament t, GameModeId mode, int multiplier) {
    final nav = Navigator.of(context);
    final services = AppScope.read(context);
    final room = services.room;
    Analytics.log('game_start', {..._match(t), 'mode': mode.name});
    _stage = mode.name;
    final round = RoundContext(
      tournament: t,
      multiplier: multiplier,
      onComplete: (result) {
        Analytics.log('game_end', {..._match(t), 'mode': mode.name});
        _stage = 'after ${mode.name}';
        t.recordRound(result, multiplier: multiplier);
        _save(services, t);
        room?.showTable(MatchTable.round(t));
        nav.pushReplacement(_route(_Guard(child: RoundSummaryScreen(tournament: t))));
      },
    );
    // Buzzer games put the question on the phones themselves.
    if (mode != GameModeId.clubConnections && mode != GameModeId.careerPath) _phones(context, t, mode.title);
    nav.pushReplacement(_route(_Guard(child: gameFor(mode, round))));
  }

  /// Half-time: the teaser, full screen.
  static void toHalfTime(BuildContext context, Tournament t) {
    t.teaser?.halfTimeDone = true;
    _stage = 'half time';
    _save(AppScope.read(context), t);
    Navigator.of(context).pushReplacement(_route(_Guard(child: TeaserHalfTimeScreen(tournament: t))));
  }

  /// Full time, level at the top: penalties, or leave it as a draw.
  static void toPenalties(BuildContext context, Tournament t) {
    final nav = Navigator.of(context);
    _stage = 'penalties';
    nav.pushReplacement(_route(_Guard(
      child: Builder(builder: (context) => ShootoutScreen(tournament: t, onDone: () => toWinner(context, t))),
    )));
  }

  static void toWinner(BuildContext context, Tournament t) {
    Analytics.log('match_end', {'free': t.config.warmUp, 'rounds': t.rounds.length, 'teams': t.teamCount});
    _stage = '';
    AppScope.read(context).settings.clearMatch();
    AppScope.read(context).room?.showTable(MatchTable.fullTime(t));
    Navigator.of(context).pushReplacement(_route(WinnerScreen(tournament: t)));
  }

  /// The game screen for [mode] (also used by solo play). Every right answer
  /// given in it is remembered for the rest of the match.
  static Widget gameFor(GameModeId mode, RoundContext round) {
    PlayerPicker.onNamed = (p) => round.tournament.noteSeen(players: [p.id]);
    return _screenFor(mode, round);
  }

  static Widget _screenFor(GameModeId mode, RoundContext round) => switch (mode) {
        GameModeId.clubConnections => ClubConnectionsScreen(round: round),
        GameModeId.careerPath => CareerPathScreen(round: round),
        GameModeId.startingXi => StartingXiScreen(round: round),
        GameModeId.headsUp => HeadsUpScreen(round: round),
        GameModeId.ticTacToe => TicTacToeScreen(round: round),
        GameModeId.biddingWar => BiddingWarScreen(round: round),
        GameModeId.pointless => PointlessScreen(round: round),
        GameModeId.checkout501 => CheckoutScreen(round: round),
        GameModeId.top10 => Top10Screen(round: round),
        GameModeId.hatTrick => HatTrickScreen(round: round),
        _ => throw ArgumentError('${mode.title} is not playable yet'),
      };
}

/// Stops an accidental back-swipe from wiping a match.
class _Guard extends StatelessWidget {
  const _Guard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final nav = Navigator.of(context);
          final quit = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: Palette.pitch,
              title: Text('ABANDON MATCH?', style: AppText.headline(26)),
              content: const Text('Scores will be lost.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep playing')),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Abandon', style: TextStyle(color: Palette.danger)),
                ),
              ],
            ),
          );
          if (quit == true) {
            Analytics.log('match_abandon', {'at': MatchFlow._stage});
            if (context.mounted) AppScope.read(context).settings.clearMatch();
            nav.popUntil((r) => r.isFirst);
          }
        },
        child: child,
      );
}

/// Colour + icon for each game, used on the wheel and intro cards.
extension GameModeStyle on GameModeId {
  Color get color => switch (this) {
        GameModeId.clubConnections => Palette.yellow,
        GameModeId.careerPath => Palette.blueBright,
        GameModeId.startingXi => const Color(0xFFFF4B6E),
        GameModeId.wildcard => Colors.white,
        GameModeId.ticTacToe => const Color(0xFFB57CFF), // purple
        GameModeId.biddingWar => const Color(0xFFFF8A3D), // orange
        GameModeId.pointless => const Color(0xFF29C5FF), // studio blue
        GameModeId.checkout501 => const Color(0xFF2EE6C9), // oche teal
        GameModeId.headsUp => const Color(0xFF3DFFB0), // mint
        GameModeId.top10 => const Color(0xFFFFD34D), // gold
        GameModeId.hatTrick => const Color(0xFFFF6FD8), // pink
      };

  IconData get icon => switch (this) {
        GameModeId.clubConnections => Icons.compare_arrows_rounded,
        GameModeId.careerPath => Icons.timeline_rounded,
        GameModeId.startingXi => Icons.groups_rounded,
        GameModeId.wildcard => Icons.auto_awesome_rounded,
        GameModeId.ticTacToe => Icons.grid_3x3_rounded,
        GameModeId.biddingWar => Icons.gavel_rounded,
        GameModeId.pointless => Icons.trending_down_rounded,
        GameModeId.checkout501 => Icons.adjust_rounded,
        GameModeId.headsUp => Icons.screen_rotation_rounded,
        GameModeId.top10 => Icons.format_list_numbered_rounded,
        GameModeId.hatTrick => Icons.looks_3_rounded,
      };

  /// Short label that fits on a wheel segment.
  String get wheelLabel => switch (this) {
        GameModeId.clubConnections => 'CONNECTIONS',
        GameModeId.careerPath => 'CAREER PATH',
        GameModeId.startingXi => 'XI BOMB',
        GameModeId.wildcard => 'WILDCARD',
        GameModeId.ticTacToe => 'NOUGHTS & CROSSES',
        GameModeId.biddingWar => 'BIDDING WAR',
        GameModeId.pointless => 'UNDER THE RADAR',
        GameModeId.checkout501 => '501',
        GameModeId.headsUp => 'ON YOUR HEAD',
        GameModeId.top10 => 'TOP 10',
        GameModeId.hatTrick => 'HAT-TRICK',
      };
}
