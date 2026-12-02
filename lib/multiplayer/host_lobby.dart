import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/theme.dart';
import '../domain/tournament.dart';
import '../ui/widgets/common.dart';
import 'room.dart';
import 'rooms_config.dart';

/// The link a phone's camera opens to join [code] (the web game, no download).
String joinLink(String code) => '$joinPageUrl?join=$code';

/// QR code, room code and who's joined — shown from the team sheet.
Future<void> showRoomSheet(BuildContext context, HostRoom room, List<TeamSetup> teams) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Palette.pitch,
      builder: (_) => SafeArea(child: RoomSheet(room: room, teams: teams)),
    );

class RoomSheet extends StatelessWidget {
  const RoomSheet({required this.room, required this.teams});
  final HostRoom room;
  final List<TeamSetup> teams;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: room,
        builder: (context, _) => ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(20, 20, 20, 12), children: [
          Text('SCAN FOR YOUR OWN BUZZER',
              textAlign: TextAlign.center, style: AppText.headline(28, color: Palette.yellow)),
          const SizedBox(height: 14),
          Center(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
              child: QrImageView(data: joinLink(room.code), size: 230, backgroundColor: Colors.white),
            ),
          ),
          const SizedBox(height: 8),
          Text('Got the app? Join a friend’s game · ${room.code}',
              textAlign: TextAlign.center, style: AppText.label(13)),
          const SizedBox(height: 16),
          // Who's in: a tick per player whose phone has joined; a phone icon
          // for whoever's on this one. Tap your name to play on this phone.
          Text('PLAYING ON THIS PHONE? TAP YOUR NAME', textAlign: TextAlign.center, style: AppText.label(13)),
          const SizedBox(height: 8),
          Wrap(alignment: WrapAlignment.center, spacing: 6, runSpacing: 6, children: [
            for (final (i, t) in teams.indexed)
              for (final n in t.players)
                _NameChip(room: room, team: i, name: n, colour: Palette.team(t.colorIndex)),
          ]),
          if (room.thisPhone case (_, final name)) ...[
            const SizedBox(height: 10),
            Text('THIS PHONE: ${name.toUpperCase()}',
                textAlign: TextAlign.center, style: AppText.headline(20, color: Palette.yellow)),
          ],
          const SizedBox(height: 16),
          BigButton(label: 'Done', icon: Icons.check_rounded, onPressed: () => Navigator.of(context).pop()),
        ]),
      );
}

class _NameChip extends StatelessWidget {
  const _NameChip({required this.room, required this.team, required this.name, required this.colour});
  final HostRoom room;
  final int team;
  final String name;
  final Color colour;

  @override
  Widget build(BuildContext context) {
    final joined = room.memberFor(team, name) != null;
    final mine = room.thisPhone == (team, name);
    return InputChip(
      avatar: Icon(
        joined ? Icons.check_circle_rounded : (mine ? Icons.smartphone_rounded : Icons.circle_outlined),
        size: 18,
        color: joined ? Palette.green : (mine ? Palette.yellow : Palette.muted),
      ),
      label: Text(name),
      backgroundColor: colour.withValues(alpha: mine ? 0.55 : 0.25),
      side: BorderSide(color: mine ? Palette.yellow : colour, width: mine ? 2 : 1),
      // A name a phone has joined as isn't free; tapping yours again frees it.
      onPressed: joined ? null : () => room.setMe(room.me == (team, name) ? null : (team, name)),
    );
  }
}
