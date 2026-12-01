import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../data/models.dart';

/// THE COMEBACK - the free daily game. A match against the computer from a
/// set position (3-0 down at 60'); every attack is a quick question in the
/// style of a Quizinho game. The match clock runs while you think, and how
/// good the answer is decides what happens on the pitch.

/// How you go forward. Riskier routes mean harder questions, but less of the
/// clock - and a failed one leaves you open to a counter-attack.
enum AttackRoute {
  buildUp('BUILD-UP PLAY', 'Easier questions. The clock runs faster. No counter if it breaks down.', Difficulty.easy, 1.5),
  quick('QUICK ATTACK', 'Balanced questions. Lose it and they break - make the save.', Difficulty.medium, 1.0),
  routeOne('ROUTE ONE', 'Hard questions. The clock runs slow. Lose it and you’re wide open.', Difficulty.hard, 0.7),

  /// The last throw of the dice: only when you're not winning, from 85'.
  keeperUp('KEEPER UP FOR THE CORNER', 'One last, very hard question. Get it: GOAL. Miss: they score in the empty net. Then full time.',
      Difficulty.expert, 1.0);

  /// The three you choose from every attack (Keeper Up is offered on its own).
  static const normal = [buildUp, quick, routeOne];

  const AttackRoute(this.label, this.blurb, this.difficulty, this.clockRate);
  final String label;
  final String blurb;
  final Difficulty difficulty;

  /// How fast the match clock runs while you answer (x the normal rate).
  final double clockRate;
}

/// The kind of question an attack is - shown before you pick your route.
enum AttackKind {
  hatTrick('HAT-TRICK'),
  connections('CLUB CONNECTIONS'),
  top10('TOP 10'),
  career('CAREER PATH'),
  xi('MISSING MAN');

  const AttackKind(this.label);
  final String label;
}

/// What an answer does on the pitch, best first.
enum Outcome { goal, bigChance, possession, counter }

/// Where the match starts. One a day, the same for everyone.
class Scenario {
  const Scenario(this.name, this.tagline, this.minute, this.us, this.them);
  final String name;
  final String tagline;
  final int minute;
  final int us;
  final int them;

  static const all = [
    Scenario('THE MIRACLE', '3-0 down. Thirty minutes. Four goals to win it.', 60, 0, 3),
    Scenario('THE GREAT ESCAPE', 'A goal down with ten minutes left.', 80, 0, 1),
    Scenario('THE CUP FINAL', 'Level going into the last fifteen. Find a winner.', 75, 2, 2),
    Scenario('THE IMPOSSIBLE JOB', '4-0 down after 55. Nobody’s ever done it.', 55, 0, 4),
    Scenario('THE LAST STAND', '2-1 up. Hold on - or put it out of reach.', 75, 2, 1),
    Scenario('THE DERBY', '3-3 with ten to go. Bragging rights on the line.', 80, 3, 3),
  ];

  /// Today's (UK date): "THE MIRACLE" most often - it's the headline.
  static Scenario forDay(int day) {
    final r = Random(day * 7919);
    return r.nextInt(3) == 0 ? all[0] : all[r.nextInt(all.length)];
  }
}

/// A line in the match story (and the share card).
class MatchMoment {
  const MatchMoment(this.minute, this.icon, this.text, {this.score});
  final int minute;
  final String icon;
  final String text;

  /// The score after it, if it changed or is worth showing.
  final String? score;
}

/// Days since 2026-01-01, UK time: the match number, and the day's seed.
int comebackDay(DateTime now) {
  final uk = now.toUtc(); // (GMT in winter; close enough for a daily reset)
  return DateTime.utc(uk.year, uk.month, uk.day).difference(DateTime.utc(2026, 1, 1)).inDays;
}

enum ComebackPhase { intro, choose, attack, outcome, corner, defend, fullTime }

/// The match: score, clock, phase, and the rules. Questions themselves are
/// the screen's; it tells the match how each one went.
class ComebackMatch extends ChangeNotifier {
  ComebackMatch({required this.day, Scenario? scenario}) : scenario = scenario ?? Scenario.forDay(day) {
    minute = this.scenario.minute.toDouble();
    us = this.scenario.us;
    them = this.scenario.them;
    final r = Random(day * 104729);
    // The attacks' kinds, in order: the same sequence for everyone today.
    kinds = [for (var i = 0; i < 30; i++) AttackKind.values[r.nextInt(AttackKind.values.length)]];
    moments.add(MatchMoment(this.scenario.minute, '⏱', 'Kick-off', score: '$us–$them'));
  }

  final int day;
  final Scenario scenario;
  late final List<AttackKind> kinds;
  int _attack = 0;

  /// Match minutes go by this fast per real second, at the normal rate:
  /// 30 match minutes is about two minutes of thinking. The match clock is
  /// the real cost of a slow answer - take longer hunting a rarer name and
  /// you'll get fewer attacks.
  static const matchSecondsPerSecond = 15.0;

  /// The most an attack can last before they win the ball back (as long as
  /// a Hat-Trick in the party game), then a corner or a save.
  static const attackSeconds = 45.0;
  static const quickSeconds = 20.0;

  /// An answer in this many seconds or fewer counts as quick (shown).
  static const quickAnswer = 5.0;

  ComebackPhase phase = ComebackPhase.intro;
  late double minute;
  late int us;
  late int them;
  AttackRoute? route;

  /// A perfect or rare answer: the next attack's clock runs at half speed.
  bool momentum = false;
  bool _momentumNow = false;

  /// This attack's clock is running at half speed.
  bool get momentumNow => _momentumNow;

  /// One substitution a match: swap the question for another.
  bool subUsed = false;

  /// Seconds left on the open question, and how long it's been open.
  double secondsLeft = 0;
  double answerSeconds = 0;
  double _limit = attackSeconds;

  /// What just happened, for the outcome screen.
  Outcome? lastOutcome;
  String headline = '';
  List<String> reasons = [];

  final List<MatchMoment> moments = [];

  AttackKind get nextKind => kinds[_attack % kinds.length];

  /// Which attack this is (0 first): with the day, it seeds the questions,
  /// so everyone who plays today gets the same ones.
  int get attackNo => _attack;

  /// Keeper Up is offered: not winning, 85' or later.
  bool get keeperUpOffered => us <= them && minute >= 85 && !over;

  /// Match minutes each attack has taken (corners and saves included).
  final List<double> _spent = [];
  double _attackStart = 0;

  /// Roughly how many more attacks at this pace - null until there's a pace.
  int? get attacksLeft {
    if (_spent.isEmpty) return null;
    final pace = _spent.reduce((a, b) => a + b) / _spent.length;
    return max(1, ((90 - minute) / max(pace, 0.5)).ceil());
  }

  /// Keeper Up's been played: whatever happens, that's full time.
  bool _lastKick = false;
  bool get lastKick => _lastKick;
  bool get over => minute >= 90;

  /// "72'", or "90+2'" in added time.
  String get clock {
    return minuteLabel(minute.floor());
  }

  int get _minute => minute.floor();

  /// The clock's in its last ten minutes: it turns red.
  bool get late => minute >= 80;

  /// "only 1 min used" - or under a minute.
  String _used(double seconds) {
    final mins = (seconds * matchSecondsPerSecond * (route?.clockRate ?? 1) / 60).floor();
    return mins < 1 ? 'under a minute used' : 'only $mins min used';
  }

  /// 67' - or 90+3' in stoppage time.
  static String minuteLabel(int m) => m <= 90 ? "$m'" : "90+${m - 90}'";

  void kickOff() {
    phase = ComebackPhase.choose;
    notifyListeners();
  }

  /// The route's picked: the question opens and the clock starts.
  void attackWith(AttackRoute r) {
    route = r;
    _attackStart = minute;
    _lastKick = r == AttackRoute.keeperUp;
    _momentumNow = momentum;
    momentum = false;
    _open(ComebackPhase.attack, attackSeconds);
  }

  void _open(ComebackPhase p, double limit) {
    phase = p;
    _limit = limit;
    secondsLeft = limit;
    answerSeconds = 0;
    notifyListeners();
  }

  /// The question's been swapped (Super Sub): a fresh timer, nothing else.
  void substitute() {
    if (subUsed || phase != ComebackPhase.attack) return;
    subUsed = true;
    secondsLeft = _limit;
    answerSeconds = 0;
    notifyListeners();
  }

  /// Real time passing. Returns true when the question's timer has run out.
  bool tick(double seconds) {
    if (phase != ComebackPhase.attack && phase != ComebackPhase.corner && phase != ComebackPhase.defend) return false;
    final rate = (route?.clockRate ?? 1) * (_momentumNow ? 0.5 : 1);
    minute += seconds * matchSecondsPerSecond * rate / 60;
    answerSeconds += seconds;
    secondsLeft = max(0, secondsLeft - seconds);
    notifyListeners();
    return secondsLeft == 0;
  }

  /// The attack's answer, judged by the screen. [rare]: a rarer right answer
  /// - it goes up a level and builds momentum. [perfect]: the best there is
  /// (a hat-trick, a first-clue career, a top-3 name) - momentum too.
  void attackResult(Outcome o, {bool rare = false, bool perfect = false, String? answer}) {
    if (_lastKick) return _keeperUpResult(o == Outcome.goal || o == Outcome.bigChance || (rare && o == Outcome.possession), answer);
    final quick = answerSeconds <= quickAnswer;
    var outcome = o;
    reasons = [];
    if (rare && o != Outcome.counter && o != Outcome.goal) {
      outcome = Outcome.values[o.index - 1];
      reasons.add('💎 Rare answer: upgraded to ${_name(outcome)}');
    }
    if (quick && o != Outcome.counter) reasons.add('⚡ Quick answer: ${_used(answerSeconds)}');
    if ((rare || perfect) && outcome != Outcome.counter) {
      momentum = true;
      reasons.add('🔥 Momentum: the clock slows for your next attack');
    }
    _attack++;
    lastOutcome = outcome;
    switch (outcome) {
      case Outcome.goal:
        us++;
        headline = 'GOAL!';
        moments.add(MatchMoment(_minute, '⚽', answer ?? 'Goal', score: '$us–$them'));
        phase = ComebackPhase.outcome;
      case Outcome.bigChance:
        headline = 'WHAT A SAVE! CORNER';
        moments.add(MatchMoment(_minute, '🚩', 'Corner'));
        phase = ComebackPhase.outcome;
      case Outcome.possession:
        headline = 'KEPT THE BALL';
        reasons.insert(0, 'No shot - but no danger. The clock’s still running.');
        phase = ComebackPhase.outcome;
      case Outcome.counter:
        if (route == AttackRoute.buildUp) {
          headline = 'BALL LOST';
          reasons.insert(0, 'Build-up play: they couldn’t hurt you on the break.');
        } else {
          headline = 'COUNTER-ATTACK!';
          reasons.insert(0, 'Make the save to stop them scoring.');
        }
        phase = ComebackPhase.outcome;
    }
    notifyListeners();
  }

  void _keeperUpResult(bool scored, String? answer) {
    _attack++;
    reasons = [];
    if (scored) {
      us++;
      lastOutcome = Outcome.goal;
      headline = 'THE KEEPER’S UP - GOAL!';
      moments.add(MatchMoment(_minute, '⚽', answer ?? 'Last-gasp goal', score: '$us–$them'));
    } else {
      them++;
      lastOutcome = Outcome.counter;
      headline = 'EMPTY NET';
      reasons.add('Cleared, and they’ve run it into the empty net.');
      moments.add(MatchMoment(_minute, '❌', 'Empty net', score: '$us–$them'));
    }
    phase = ComebackPhase.outcome;
    notifyListeners();
  }

  /// After the outcome screen: a corner, a save to make, or the next attack.
  void carryOn() {
    if (_lastKick) {
      minute = max(minute, 90);
      return _next();
    }
    final o = lastOutcome;
    if (o == Outcome.bigChance && phase == ComebackPhase.outcome && headline.contains('CORNER')) {
      _open(ComebackPhase.corner, quickSeconds);
      return;
    }
    if (o == Outcome.counter && route != AttackRoute.buildUp && headline == 'COUNTER-ATTACK!') {
      _open(ComebackPhase.defend, quickSeconds);
      return;
    }
    _next();
  }

  void cornerResult(bool scored, {String? answer}) {
    reasons = [];
    if (scored) {
      us++;
      headline = 'GOAL FROM THE CORNER!';
      moments.add(MatchMoment(_minute, '⚽', answer ?? 'Goal from a corner', score: '$us–$them'));
    } else {
      headline = 'CLEARED';
      moments.add(MatchMoment(_minute, '❌', 'Corner cleared'));
    }
    lastOutcome = scored ? Outcome.goal : Outcome.possession;
    phase = ComebackPhase.outcome;
    notifyListeners();
  }

  void defendResult(bool saved) {
    reasons = [];
    if (saved) {
      headline = 'SAVED!';
      moments.add(MatchMoment(_minute, '🧤', 'Save'));
    } else {
      them++;
      headline = 'THEY’VE SCORED';
      moments.add(MatchMoment(_minute, '❌', 'Conceded', score: '$us–$them'));
    }
    lastOutcome = saved ? Outcome.possession : Outcome.counter;
    phase = ComebackPhase.outcome;
    notifyListeners();
  }

  void _next() {
    if (route != null) _spent.add(minute - _attackStart);
    route = null;
    if (over) {
      phase = ComebackPhase.fullTime;
      moments.add(MatchMoment(max(90, _minute), '🏁', 'Full time', score: '$us–$them'));
    } else {
      phase = ComebackPhase.choose;
    }
    notifyListeners();
  }

  /// W, D or L.
  String get result => us > them ? 'W' : (us == them ? 'D' : 'L');

  static String _name(Outcome o) => switch (o) {
        Outcome.goal => 'a GOAL',
        Outcome.bigChance => 'a BIG CHANCE',
        Outcome.possession => 'possession',
        Outcome.counter => 'a counter',
      };

  /// The share card: the match as it happened.
  String shareText() {
    final b = StringBuffer('⚽ Quizinho: The Comeback #${day + 1}\n${scenario.name}\n');
    for (final m in moments) {
      if (m.icon == '⏱') {
        b.writeln("${minuteLabel(m.minute)} — ${m.score}");
      } else if (m.icon == '🏁') {
        continue;
      } else {
        b.writeln("${minuteLabel(m.minute)} ${m.icon} ${m.score ?? m.text.toUpperCase()}");
      }
    }
    final word = switch (result) { 'W' => 'WON', 'D' => 'DREW', _ => 'LOST' };
    b.writeln('FULL TIME: $word $us–$them');
    b.write('Can you turn it around? quizinho.app');
    return b.toString();
  }
}
