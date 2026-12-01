import 'package:flutter_test/flutter_test.dart';
import 'package:quizinho/games/comeback/comeback_match.dart';

void main() {
  ComebackMatch match() => ComebackMatch(day: 1, scenario: Scenario.all.first)..kickOff();

  test('the clock runs while you think - and a slower route runs it slower', () {
    final m = match()..attackWith(AttackRoute.quick);
    m.tick(4); // 4 s at 15 match-seconds a second = 1 minute
    expect(m.minute, closeTo(61, 0.01));
    final slow = match()..attackWith(AttackRoute.routeOne);
    slow.tick(4);
    expect(slow.minute, lessThan(61));
  });

  test('a rare answer goes up a level and builds momentum, which slows the next clock', () {
    final m = match()..attackWith(AttackRoute.quick);
    m.attackResult(Outcome.bigChance, rare: true);
    expect(m.lastOutcome, Outcome.goal);
    expect(m.us, 1);
    expect(m.momentum, isTrue);
    m.carryOn();
    m.attackWith(AttackRoute.quick);
    m.tick(4);
    expect(m.minute, closeTo(60.5, 0.01), reason: 'half speed with momentum');
  });

  test('a big chance is a corner; scoring it is a goal', () {
    final m = match()..attackWith(AttackRoute.quick);
    m.attackResult(Outcome.bigChance);
    m.carryOn();
    expect(m.phase, ComebackPhase.corner);
    m.cornerResult(true);
    expect(m.us, 1);
  });

  test('losing the ball on a quick attack means a save to make; build-up play is safe', () {
    final m = match()..attackWith(AttackRoute.quick);
    m.attackResult(Outcome.counter);
    m.carryOn();
    expect(m.phase, ComebackPhase.defend);
    m.defendResult(false);
    expect(m.them, 4);
    final safe = match()..attackWith(AttackRoute.buildUp);
    safe.attackResult(Outcome.counter);
    safe.carryOn();
    expect(safe.phase, ComebackPhase.choose);
    expect(safe.them, 3);
  });

  test('full time at 90, and the share card tells the story', () {
    final m = match()..attackWith(AttackRoute.quick);
    m.tick(130); // past 90
    m.attackResult(Outcome.goal);
    m.carryOn();
    expect(m.phase, ComebackPhase.fullTime);
    expect(m.shareText(), contains('FULL TIME: LOST 1–3'));
  });
}
