import 'package:flutter_test/flutter_test.dart';
import 'package:quizinho/data/in_memory_football_repository.dart';
import 'package:quizinho/data/models.dart';
import 'package:quizinho/games/comeback/comeback_match.dart';

import 'fixtures.dart';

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
    expect(m.phase, ComebackPhase.lastChance); // 1-3 down at the death
    m.takeResult();
    expect(m.shareText(), contains('FULL TIME: LOST 1–3'));
  });

  test('past 90 and not winning: take the result, or keeper up - a goal or an empty net', () {
    final m = match()..attackWith(AttackRoute.quick);
    m.tick(130); // past 90
    m.attackResult(Outcome.possession);
    m.carryOn();
    expect(m.phase, ComebackPhase.lastChance);
    m.attackWith(AttackRoute.keeperUp);
    m.attackResult(Outcome.counter);
    expect(m.them, 4);
    expect(m.headline, 'EMPTY NET');
    m.carryOn();
    expect(m.phase, ComebackPhase.fullTime);

    final settle = match()..attackWith(AttackRoute.quick);
    settle.tick(130);
    settle.attackResult(Outcome.possession);
    settle.carryOn();
    settle.takeResult();
    expect(settle.phase, ComebackPhase.fullTime);
    expect(settle.them, 3);
  });

  test('a seed picks the same question every time', () async {
    final repo = InMemoryFootballRepository(players: allPlayers, connections: [
      for (var i = 0; i < 10; i++)
        ClubConnection(id: 'c$i', clubA: arsenal, clubB: barcelona, answerIds: const {'thierry-henry'}, difficulty: 1),
    ]);
    final a = await repo.pickClubConnection(seed: 42);
    for (var i = 0; i < 5; i++) {
      expect((await repo.pickClubConnection(seed: 42))!.id, a!.id);
    }
  });

  test('every scenario starts behind, or level and down to ten', () {
    for (final sc in Scenario.all) {
      expect(sc.us < sc.them || (sc.us == sc.them && sc.tenMen), isTrue, reason: sc.name);
    }
  });

  test('ten men: the saves come first, then your attacks', () {
    final m = ComebackMatch(day: 1, scenario: Scenario.all.firstWhere((s) => s.tenMen))..kickOff();
    expect(m.phase, ComebackPhase.defend);
    m.defendResult(true);
    expect(m.nextIsSave, isTrue);
    m.carryOn();
    expect(m.phase, ComebackPhase.defend);
    m.defendResult(false);
    expect(m.nextIsSave, isFalse);
    m.carryOn();
    expect(m.phase, ComebackPhase.choose);
  });

  test('the clock reads like a match clock', () {
    final m = match()..attackWith(AttackRoute.quick);
    m.tick(6); // 90 match seconds
    expect(m.clock, '61:30');
  });
}
