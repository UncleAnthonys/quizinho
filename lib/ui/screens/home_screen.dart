import 'package:flutter/material.dart';

import '../../core/app_services.dart';
import '../../core/theme.dart';
import '../../domain/tournament.dart';
import '../../games/comeback/comeback_screen.dart';
import '../../multiplayer/guest_screen.dart';
import '../../multiplayer/rooms_config.dart';
import '../match_access.dart';
import '../match_flow.dart';
import '../widgets/common.dart';
import '../widgets/logo.dart';
import 'paywall_screen.dart';
import 'settings_screen.dart';
import 'setup_screen.dart';
import 'solo_screen.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    // Rebuilt when the free cup is played or the full game is bought.
    return ListenableBuilder(
      listenable: Listenable.merge([services.settings, services.purchases]),
      builder: (context, _) => _home(context, services),
    );
  }

  Widget _home(BuildContext context, AppServices services) {
    // Free cup played and not bought: the party game and solo show a lock and
    // open the paywall straight away (before setting up the teams).
    final warmUp = MatchAccess.warmUpNext(services);
    final locked = !services.fullGame;
    final demo = services.repo.dataStatus == 'demo_unverified';
    return Scaffold(
      body: PitchBackground(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            child: Column(children: [
              Align(
                alignment: Alignment.topRight,
                child: IconButton(
                  icon: const Icon(Icons.settings_rounded, color: Palette.muted, size: 28),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
                ),
              ),
              const Spacer(flex: 1),
              // Logo block shrinks to fit short screens rather than overflowing.
              Flexible(
                flex: 12,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox(
                    width: 360,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const QuizinhoBadge(size: 140),
                      const SizedBox(height: 18),
                      const QuizinhoWordmark(),
                      const SizedBox(height: 6),
                      Text('THE FOOTBALL PARTY GAME', style: AppText.label(18, color: Palette.yellow)),
                      const SizedBox(height: 18),
                      const Text(
                        'Settle who’s got the best football knowledge.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Palette.muted, fontSize: 16, height: 1.4),
                      ),
                    ]),
                  ),
                ),
              ),
              const Spacer(flex: 2),
              const _ResumeMatch(),
              BigButton(
                // Before the full game: the free Warm-Up Cup (only once the
                // in-app purchase is switched on).
                label: warmUp ? 'Play free Warm-Up Cup' : 'Start tournament',
                icon: locked && !warmUp ? Icons.lock_rounded : Icons.groups_rounded,
                height: 72,
                onPressed: () async {
                  if (locked && !warmUp && !await PaywallScreen.show(context)) return;
                  if (!context.mounted) return;
                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SetupScreen()));
                },
              ),
              const SizedBox(height: 6),
              Text(warmUp ? '3 rounds · 2 players or up to 6 teams' : '2 players or up to 6 teams',
                  style: AppText.label(15, color: Palette.text)),
              const SizedBox(height: 12),
              // The free daily game: today's match, against the computer.
              comebackButton(context),
              const SizedBox(height: 10),
              // Solo is the side door: smaller and outlined, so the party game leads.
              SizedBox(
                height: 46,
                width: 240,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Palette.line, width: 1.5),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  icon: Icon(locked ? Icons.lock_rounded : Icons.person_rounded, color: Palette.yellow, size: 20),
                  label: Text('PLAY SOLO', style: AppText.headline(18)),
                  onPressed: () async {
                    if (locked && !await PaywallScreen.show(context)) return;
                    if (!context.mounted) return;
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SoloScreen()));
                  },
                ),
              ),
              const SizedBox(height: 6),
              // For someone with the app joining a friend's game by code (most
              // join by scanning the QR) — a quiet link, not a button.
              if (roomsEnabled)
                TextButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const JoinScreen())),
                  icon: const Icon(Icons.login_rounded, color: Palette.text, size: 18),
                  label: Text('JOIN A FRIEND’S GAME', style: AppText.label(15, color: Palette.text)),
                ),
              if (demo)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Football data: early demo set - not yet fact-checked.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Palette.muted, fontSize: 12),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Mock-up only: which look the Comeback button takes (screenshots).
int comebackLook = 0;

Widget comebackButton(BuildContext context) {
  void go() => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ComebackScreen()));
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
  final label = 'THE COMEBACK · TODAY’S MATCH';
  Widget filled(Color bg, Color fg) => FilledButton.icon(
        style: FilledButton.styleFrom(backgroundColor: bg, foregroundColor: fg, shape: shape),
        icon: const Icon(Icons.sports_soccer, size: 22),
        label: Text(label, style: AppText.headline(18, color: fg)),
        onPressed: go,
      );
  Widget outlined(Color line, Color fg, Color bg) => OutlinedButton.icon(
        style: OutlinedButton.styleFrom(backgroundColor: bg, side: BorderSide(color: line, width: 2), shape: shape),
        icon: Icon(Icons.sports_soccer, size: 22, color: fg),
        label: Text(label, style: AppText.headline(18, color: fg)),
        onPressed: go,
      );
  final button = switch (comebackLook) {
    1 => outlined(Palette.gold, Palette.gold, Palette.pitchDeep.withValues(alpha: 0.6)),
    2 => filled(Palette.text, Palette.pitchDeep),
    3 => filled(Palette.blue, Palette.text),
    4 => filled(Palette.danger, Palette.text),
    5 => outlined(Palette.line, Palette.text, Palette.cardHigh),
    _ => filled(Palette.gold, Palette.pitchDeep),
  };
  return SizedBox(height: 52, width: 300, child: button);
}

/// A match that was going when the app closed: carry on, or bin it.
class _ResumeMatch extends StatefulWidget {
  const _ResumeMatch();

  @override
  State<_ResumeMatch> createState() => _ResumeMatchState();
}

class _ResumeMatchState extends State<_ResumeMatch> {
  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    return ListenableBuilder(listenable: s.settings, builder: (context, _) => _card(context, s));
  }

  Widget _card(BuildContext context, AppServices s) {
    final saved = s.settings.savedMatch;
    final t = saved == null ? null : asTournament(saved);
    if (saved == null || t == null) return const SizedBox.shrink();
    final score = [for (var i = 0; i < t.teamCount; i++) '${t.teamName(i)} ${t.scores[i]}'].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Palette.yellow, width: 2),
        ),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('MATCH IN PROGRESS', style: AppText.label(13, color: Palette.yellow)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(score.toUpperCase(), style: AppText.headline(20)),
              ),
              Text('Round ${t.roundNumber.clamp(1, t.totalRounds)} of ${t.totalRounds}', style: AppText.label(13)),
            ]),
          ),
          FilledButton(
            onPressed: () async {
              MatchFlow.resume(context, saved);
              if (mounted) setState(() {});
            },
            child: const Text('RESUME'),
          ),
          IconButton(
            tooltip: 'Discard',
            icon: const Icon(Icons.close_rounded, color: Palette.muted),
            onPressed: () {
              s.settings.clearMatch();
              setState(() {});
            },
          ),
        ]),
      ),
    );
  }
}

Tournament? asTournament(Map<String, Object?> saved) =>
    saved['t'] is Map ? Tournament.fromJson(Map<String, Object?>.from(saved['t']! as Map)) : null;
