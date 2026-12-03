import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../data/models.dart';

/// THE COMEBACK - the free daily game. A match against the computer from a
/// set position (3-0 down at 60'); every attack is a quick question in the
/// style of a Quizinho game. The match clock runs while you think, and how
/// good the answer is decides what happens on the pitch.

/// How you go forward. Every question also takes a set amount of play off
/// the clock (on top of your thinking time) - so easy goals cost the most
/// time, and you can never come back on easy questions alone (see
/// test/comeback_test.dart's balance table).
enum AttackRoute {
  buildUp('BUILD-UP PLAY', 'Easy questions. Three correct in a row = GOAL. Safe, but the clock flies.', Difficulty.easy, 2.5, 1.5),
  // Medium and hard run the clock a quarter slower than they used to (easy's
  // unchanged, so easy alone still can't do it): more attacks for real players.
  quick('QUICK ATTACK', 'Medium questions. Two correct in a row = GOAL. Miss and they counter.', Difficulty.medium, 1.5, 0.75),
  routeOne('ROUTE ONE', 'Hard questions. A correct answer = GOAL. Miss and you face a save.', Difficulty.hard, 1.5, 0.5),

  /// The last throw of the dice, after 90 when you're not winning.
  keeperUp('KEEPER UP FOR THE CORNER',
      'Match clock pauses. 20 seconds to answer one hard question. Get it right: GOAL. Get it wrong: they score.',
      Difficulty.hard, 1, 1.0);

  /// The three you choose from every attack (Keeper Up is offered on its own).
  static const normal = [buildUp, quick, routeOne];

  const AttackRoute(this.label, this.blurb, this.difficulty, this.playMinutes, this.clockRate);
  final String label;
  final String blurb;
  final Difficulty difficulty;

  /// Match minutes each question's passage of play takes - the clock races
  /// through them as the question opens - on top of the thinking time.
  final double playMinutes;

  /// How fast the clock ticks while you think (x the normal rate): easy
  /// questions burn more of it.
  final double clockRate;
}

/// Build-up play: passes in a row for a goal.
const passesForGoal = 3;

/// Play minutes for a penalty and for a save.
const cornerMinutes = 0.75;
const saveMinutes = 0.75;

/// Injury time every match has (rare answers add more).
const baseInjury = 2;

/// A rare right answer adds this much injury time.
const injuryPerRare = 2;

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
  const Scenario(this.name, this.tagline, this.minute, this.us, this.them, {this.saves = 0, this.siegeMinutes = 2.5});
  final String name;
  final String tagline;
  final int minute;
  final int us;
  final int them;

  /// Down to ten men: saves to make before your first attack.
  final int saves;
  bool get tenMen => saves > 0;

  /// Match minutes each of those opening attacks takes - fixed, however fast
  /// you answer (the clock's stopped while you do), so the siege can't be
  /// rushed and the balance holds.
  final double siegeMinutes;

  /// Always behind - or level and down to ten. Never comfortable.
  static const all = [
    // Kick-off times are balanced: all easy loses, easy and medium draws at
    // best, all medium (every one right) just wins.
    Scenario('THE MIRACLE', '3-0 down. Thirty minutes. Four goals to win it.', 60, 0, 3),
    Scenario('THE GREAT ESCAPE', 'A goal down with twelve minutes left.', 78, 0, 1),
    Scenario('THE IMPOSSIBLE JOB', '4-0 down after 55. Nobody’s ever done it.', 55, 0, 4),
    Scenario('THE HAMMERING', '5-1 down after 55. Even a draw would be a miracle.', 55, 1, 5),
    Scenario('TEN MEN', 'Down to ten at 1-1. Survive their next two attacks, then go and win it.', 78, 1, 1, saves: 2),
    // Ten men under the cosh: five attacks to survive (3.6' each) before you
    // get the ball at 78 - then the same balance as any one-down finish.
    Scenario('THE RED CARD', '2-1 down and a man sent off. They’re all over you - survive the storm, then find a way back.', 60, 1, 2,
        saves: 5, siegeMinutes: 3.6),
    Scenario('THE CUP FINAL', 'Behind in the final with twelve minutes to go.', 78, 1, 2),
    Scenario('THE DERBY', 'Losing the derby with twelve to go. Not an option.', 78, 2, 3),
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
  static const quickSeconds = 15.0; // a penalty or a save
  static const keeperSeconds = 20.0; // Keeper Up: the clock's stopped

  /// An answer in this many seconds or fewer counts as quick (shown).
  static const quickAnswer = 5.0;

  ComebackPhase phase = ComebackPhase.intro;
  late double minute;
  late int us;
  late int them;
  AttackRoute? route;

  /// Injury time added by rare answers: full time is 90 + this.
  int injury = baseInjury;

  /// Injury time still to play, in match minutes (0 before 90 or after).
  double get injuryLeft => minute < 90 ? 0 : max(0, 90 + injury - minute);

  /// Keeper Up is offered: in injury time and not winning.
  /// Keeper Up: injury time, not winning, and 5 minutes or less to go (with
  /// plenty of stoppage time left, Route One's still the play).
  bool get keeperUpOffered => minute >= 90 && !over && us <= them && 90 + injury - minute <= 5;

  /// Build-up play: passes completed in this move.
  int passes = 0;

  /// Play minutes the clock still has to race through as a question opens.
  double _spin = 0;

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
  bool get over => minute >= 90 + injury;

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

  /// One of the ten men's opening saves: a set time off the clock.
  bool _siege = false;

  /// Opening saves still to make (ten men).
  int get savesLeft => _savesLeft;

  void kickOff() {
    _savesLeft = scenario.saves;
    if (_savesLeft > 0) {
      _savesLeft--;
      _siege = true;
      _open(ComebackPhase.defend, quickSeconds, scenario.siegeMinutes);
      return;
    }
    phase = ComebackPhase.choose;
    notifyListeners();
  }

  /// What [carryOn] opens next is a save (the screen needs a question ready).
  bool get nextIsSave {
    if (_lastKick || phase != ComebackPhase.outcome) return false;
    if (_penalty) return false;
    if (lastOutcome == Outcome.counter && route != AttackRoute.buildUp && headline == 'COUNTER-ATTACK!') return true;
    return _savesLeft > 0;
  }

  /// A penalty's next (the screen needs its question ready).
  bool get nextIsCorner => !_lastKick && phase == ComebackPhase.outcome && _penalty;
  bool _penalty = false;

  /// A build-up move is under way: the next pass comes next.
  bool get midMove => route == AttackRoute.buildUp && passes > 0 && phase == ComebackPhase.outcome && !over;

  /// The route's picked: the question opens and the clock starts.
  void attackWith(AttackRoute r) {
    route = r;
    _lastKick = r == AttackRoute.keeperUp;
    if (r != AttackRoute.buildUp) passes = 0;
    // Keeper Up: the ref waits for the corner - the clock stops, 20 seconds.
    _open(ComebackPhase.attack, _lastKick ? keeperSeconds : attackSeconds, r.playMinutes);
  }

  void _open(ComebackPhase p, double limit, double play) {
    phase = p;
    _spin = play;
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
    final rate = _lastKick || (_siege && phase == ComebackPhase.defend)
        ? 0.0
        : (phase == ComebackPhase.attack ? (route?.clockRate ?? 1) : 1);
    // The passage of play races by first (4 match minutes a second), then
    // the clock ticks at the route's speed while you think.
    final race = min(_spin, seconds * 4);
    _spin -= race;
    minute += race + (seconds - race / 4) * matchSecondsPerSecond * rate / 60;
    answerSeconds += seconds;
    secondsLeft = max(0, secondsLeft - seconds);
    time.value = minute;
    if (over && !_lastKick) {
      _blow();
      return false;
    }
    return secondsLeft == 0;
  }

  /// Time's up mid-question: the answer doesn't count.
  void _blow() {
    _spin = 0;
    passes = 0;
    _penalty = false;
    _savesLeft = 0;
    lastOutcome = Outcome.possession;
    headline = 'THE REF’S BLOWN UP';
    reasons = ['Out of time - ${injury > 0 ? '$injury minutes of injury time' : 'no injury time'} and it’s gone.'];
    phase = ComebackPhase.outcome;
    notifyListeners();
  }

  /// Any play minutes not yet raced through count when the question's done.
  void _settle() {
    minute += _spin;
    _spin = 0;
    time.value = minute;
  }

  void _goal(String? answer, String line) {
    us++;
    lastOutcome = Outcome.goal;
    headline = line;
    moments.add(MatchMoment(_minute, '⚽', answer ?? 'Goal', score: '$us–$them'));
  }

  /// The attack's answer, judged by the screen: [o] says whether it was right
  /// (goal/bigChance), half right (possession: one Hat-Trick club) or wrong
  /// (counter). [rare] / [perfect]: a rare right answer, or the best there is
  /// - it adds injury time. The route decides what a right answer is worth.
  void attackResult(Outcome o, {bool rare = false, bool perfect = false, String? answer, String star = 'Top answer'}) {
    _settle();
    if (_lastKick) return _keeperUpResult(o == Outcome.goal || o == Outcome.bigChance, answer);
    final right = o == Outcome.goal || o == Outcome.bigChance;
    final special = right && (rare || perfect);
    reasons = [];
    if (special) {
      injury += injuryPerRare;
      reasons.add('⭐ $star: +$injuryPerRare minutes injury time');
    }
    if (right && answerSeconds <= quickAnswer) reasons.add('⚡ Quick answer: ${_used(answerSeconds)}');
    _attack++;
    final r = route ?? AttackRoute.quick;
    if (r == AttackRoute.buildUp) {
      if (right) {
        passes++;
        if (passes >= passesForGoal) {
          passes = 0;
          _goal(answer, 'GOAL!');
        } else {
          // The pass track on screen shows how close to goal you are.
          lastOutcome = Outcome.possession;
          headline = 'CORRECT!';
          final left = passesForGoal - passes;
          reasons.insert(0, '$left more correct = GOAL');
        }
      } else {
        passes = 0;
        lastOutcome = Outcome.counter;
        headline = 'MOVE BROKEN DOWN';
        reasons.insert(0, 'Wrong answer - the move’s over and your passes are lost. No danger, though.');
      }
    } else if (right && r == AttackRoute.routeOne) {
      _goal(answer, 'GOAL!');
    } else if (right) {
      lastOutcome = Outcome.bigChance;
      _penalty = true;
      headline = 'CORRECT!';
      moments.add(MatchMoment(_minute, '🎯', 'Penalty'));
      reasons.insert(0, 'You’ve won a penalty! One more right answer and it’s a goal.');
    } else if (o == Outcome.possession) {
      lastOutcome = Outcome.possession;
      headline = 'KEPT THE BALL';
      reasons.insert(0, 'Half right - not enough for a shot, but no danger.');
    } else {
      lastOutcome = Outcome.counter;
      headline = 'COUNTER-ATTACK!';
      reasons.insert(0, r == AttackRoute.routeOne
          ? 'Wrong answer - you’re wide open. Make a hard save to stop them scoring.'
          : 'Wrong answer - make the save to stop them scoring.');
    }
    phase = ComebackPhase.outcome;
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
      // Played on if there's injury time left - otherwise that's full time.
      _lastKick = false;
      return _next();
    }
    final o = lastOutcome;
    if (_penalty && phase == ComebackPhase.outcome) {
      _penalty = false;
      _open(ComebackPhase.corner, quickSeconds, cornerMinutes);
      return;
    }
    if (o == Outcome.counter && route != AttackRoute.buildUp && headline == 'COUNTER-ATTACK!') {
      _open(ComebackPhase.defend, quickSeconds, saveMinutes);
      return;
    }
    if (_savesLeft > 0 && !over) {
      _savesLeft--;
      _siege = true;
      _open(ComebackPhase.defend, quickSeconds, scenario.siegeMinutes);
      return;
    }
    _siege = false;
    passes = 0; // a move still going at full time is over
    _next();
  }

  void cornerResult(bool scored, {String? answer}) {
    _settle();
    reasons = [];
    if (scored) {
      us++;
      headline = 'PENALTY SCORED!';
      moments.add(MatchMoment(_minute, '⚽', answer == null ? 'Penalty' : '$answer (pen)', score: '$us–$them'));
    } else {
      headline = 'PENALTY SAVED';
      moments.add(MatchMoment(_minute, '❌', 'Penalty saved'));
    }
    lastOutcome = scored ? Outcome.goal : Outcome.possession;
    phase = ComebackPhase.outcome;
    notifyListeners();
  }

  void defendResult(bool saved) {
    _settle();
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
    if (over) return _whistle();
    phase = ComebackPhase.choose;
    notifyListeners();
  }

  void _whistle() {
    phase = ComebackPhase.fullTime;
    moments.add(MatchMoment(max(90, _minute), '🏁', 'Full time', score: '$us–$them'));
    notifyListeners();
  }

  /// W, D or L.
  String get result => us > them ? 'W' : (us == them ? 'D' : 'L');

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
