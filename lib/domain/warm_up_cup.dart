import 'game_mode.dart';

/// The free Warm-Up Cup: one short tournament, the same hand-picked
/// challenges for everyone (so a second phone doesn't get a new free game),
/// then the full game is a one-off unlock.
abstract final class WarmUpCup {
  /// Rounds in order.
  static const games = [GameModeId.clubConnections, GameModeId.careerPath, GameModeId.biddingWar];

  /// Easy, then medium, then the hardest: gettable, but a race to think of one.
  static const connections = [
    'Q8701|Q9616', // Chelsea + Atlético Madrid: Torres, Courtois, Diego Costa, Morata…
    'Q1130849|Q19593', // Liverpool + Celtic: Dalglish, Van Dijk, Robbie Keane, Bellamy…
    'Q5794|Q7156', // Everton + Barcelona: Lineker, Eto'o, Digne, Gordon…
  ];

  /// Careers to guess, one club at a time.
  /// Easy (Zlatan), then medium (Kanté), then hardest (Bruno Fernandes).
  static const careers = ['zlatan-ibrahimovic', 'ngolo-kante', 'bruno-fernandes'];

  /// 28 answers: Henry, Vieira, Pires, Giroud, Saliba…
  static const bidding = 'nat:Q9617:FRA';

  /// The Half-Time Teaser (after round 1): one famous answer, a proper
  /// kick-yourself moment — Michael Owen (Liverpool, Real Madrid, Man United).
  static const teaser = 'Has been a club teammate of Steven Gerrard, Zinedine Zidane AND Wayne Rooney';
}
