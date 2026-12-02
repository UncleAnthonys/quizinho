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

  /// The last throw of the dice, after 90 when you're not winning.
  keeperUp('KEEPER UP FOR THE CORNER', 'One very hard question. Get it: GOAL. Miss: they score in the empty net.',
      Difficulty.hard, 1.0);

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
  const Scenario(this.name, this.tagline, this.minute, this.us, this.them, {this.saves = 0});
  final String name;
  final String tagline;
  final int minute;
  final int us;
  final int them;

  /// Down to ten men: saves to make before your first attack.
  final int saves;
  bool get tenMen => saves > 0;

  /// Always behind - or level and down to ten. Never comfortable.
  static const all = [
    Scenario('THE MIRACLE', '3-0 down. Thirty minutes. Four goals to win it.', 60, 0, 3),
    Scenario('THE GREAT ESCAPE', 'A goal down with ten minutes left.', 80, 0, 1),
    Scenario('THE IMPOSSIBLE JOB', '4-0 down after 55. Nobody’s ever done it.', 55, 0, 4),
    Scenario('THE HAMMERING', '5-1 down at half-time. Even a draw would be a miracle.', 45, 1, 5),
    Scenario('TEN MEN', 'Down to ten at 1-1. Survive their next two attacks, then go and win it.', 70, 1, 1, saves: 2),
    Scenario('THE RED CARD', 'A goal down and a man sent off. Weather the storm first.', 65, 0, 1, saves: 2),
    Scenario('THE CUP FINAL', 'Behind in the final with fifteen to go.', 75, 1, 2),
    Scenario('THE DERBY', 'Losing the derby with ten to go. Not an option.', 80, 2, 3),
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

/// [lastChance]: past 90 and not winning - take the result, or send the
/// keeper up for one last question.
enum ComebackPhase { intro, choose, attack, outcome, corner, defend, lastChance, fullTime }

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

  /// Keeper Up's been played: whatever happens, that's full time.
  bool _lastKick = false;
  bool get lastKick => _lastKick;
  bool get over => minute >= 90;

  /// "72'", or "90+2'" in added time.
  /// The match clock, ticking: 61:23.
  String get clock {
    final s = (minute * 60).floor();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  /// The clock as it ticks - listen to this, not the match, for the clock
  /// (the match itself only notifies when something happens).
  final ValueNotifier<double> time = ValueNotifier(0);

  @override
  void dispose() {
    time.dispose();
    super.dispose();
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

  /// Ten men: saves still to make before you get the ball.
  int _savesLeft = 0;

  void kickOff() {
    _savesLeft = scenario.saves;
    if (_savesLeft > 0) {
      _savesLeft--;
      _open(ComebackPhase.defend, quickSeconds);
      return;
    }
    phase = ComebackPhase.choose;
    notifyListeners();
  }

  /// What [carryOn] opens next is a save (the screen needs a question ready).
  bool get nextIsSave {
    if (_lastKick || phase != ComebackPhase.outcome) return false;
    if (lastOutcome == Outcome.bigChance && headline.contains('CORNER')) return false;
    if (lastOutcome == Outcome.counter && route != AttackRoute.buildUp && headline == 'COUNTER-ATTACK!') return true;
    return _savesLeft > 0;
  }

  /// The route's picked: the question opens and the clock starts.
  void attackWith(AttackRoute r) {
    route = r;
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
    time.value = minute;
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
    if (_savesLeft > 0 && !over) {
      _savesLeft--;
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
    route = null;
    if (over && us <= them && !_lastKick) {
      phase = ComebackPhase.lastChance; // the ref's looking at his watch
    } else if (over) {
      _whistle();
      return;
    } else {
      phase = ComebackPhase.choose;
    }
    notifyListeners();
  }

  /// Past 90, not winning, and you'll take it: full time.
  void takeResult() {
    if (phase == ComebackPhase.lastChance) _whistle();
  }

  void _whistle() {
    phase = ComebackPhase.fullTime;
    moments.add(MatchMoment(max(90, _minute), '🏁', 'Full time', score: '$us–$them'));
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
