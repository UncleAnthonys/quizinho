import 'game_mode.dart';

/// A fixed, hand-picked free set: the same questions for everyone (so a
/// second phone doesn't get a new free game).
class FreeCup {
  const FreeCup({required this.games, required this.connections, required this.careers, this.bidding, this.grid});

  /// Rounds in order.
  final List<GameModeId> games;

  /// Club Connections pairs ('Qa|Qb'), easiest first.
  final List<String> connections;

  /// Career Path player ids, easiest first.
  final List<String> careers;

  /// The Bidding War category, if it has that round.
  final String? bidding;

  /// The Pack the Box grid, if it has that round: three row headers, then
  /// three column headers (club ids or grid categories).
  final ({List<String> rows, List<String> cols})? grid;
}

/// The free mini tournament: one short tournament of hand-picked questions,
/// then the full game is a one-off unlock. Groups get [group]; someone on
/// their own gets the free solo taster ([solo]) - different questions, so
/// playing solo first doesn't spoil the group one.
abstract final class WarmUpCup {
  static const group = FreeCup(
    games: [GameModeId.clubConnections, GameModeId.careerPath, GameModeId.biddingWar],
    // Easy, then medium, then the hardest: gettable, but a race to think of one.
    connections: [
      'Q8701|Q9616', // Chelsea + Atlético Madrid: Torres, Courtois, Diego Costa, Morata…
      'Q1130849|Q19593', // Liverpool + Celtic: Dalglish, Van Dijk, Robbie Keane, Bellamy…
      'Q5794|Q7156', // Everton + Barcelona: Lineker, Eto'o, Digne, Gordon…
    ],
    // Easy (Zlatan), then medium (Kanté), then hardest (Bruno Fernandes).
    careers: ['zlatan-ibrahimovic', 'ngolo-kante', 'bruno-fernandes'],
    // 28 answers: Henry, Vieira, Pires, Giroud, Saliba…
    bidding: 'nat:Q9617:FRA',
  );

  /// The free solo taster: replayable, always the same three rounds.
  static const solo = FreeCup(
    games: [GameModeId.clubConnections, GameModeId.careerPath, GameModeId.ticTacToe],
    connections: [
      'Q1130849|Q7156', // Liverpool + Barcelona: Suárez, Coutinho, Mascherano, Reina…
      'Q50602|Q8682', // Man City + Real Madrid: Bernardo Silva, Kovačić, Robinho…
      'Q2714|Q5794', // Watford + Everton: Richarlison, Ashley Young, Deulofeu…
    ],
    careers: ['mohamed-salah', 'kevin-de-bruyne', 'edinson-cavani'],
    // Everton, Newcastle, Spurs x PSG, Managed by Ferguson, Lampard's teammates.
    grid: (
      rows: ['Q5794', 'Q18716', 'Q18741'],
      cols: ['Q483020', 'mgr:sir-alex-ferguson', 'with:frank-lampard'],
    ),
  );

  /// The free set for this many teams: one is the solo taster.
  static FreeCup of(int teams) => teams == 1 ? solo : group;

  /// The Half-Time Teaser (after round 1 of the group one): one famous
  /// answer, a proper kick-yourself moment — Michael Owen.
  static const teaser = 'Has been a club teammate of Steven Gerrard, Zinedine Zidane AND Wayne Rooney';
}
