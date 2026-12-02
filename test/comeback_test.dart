import 'package:flutter_test/flutter_test.dart';
import 'package:quizinho/data/in_memory_football_repository.dart';
import 'package:quizinho/data/models.dart';
import 'package:quizinho/games/comeback/comeback_match.dart';

import 'fixtures.dart';

void main() {
  ComebackMatch match() => ComebackMatch(day: 1, scenario: Scenario.all.first)..kickOff();

  /// Opens a question and lets its passage of play race by.
  void open(ComebackMatch m, AttackRoute r) {
    m.attackWith(r);
    m.tick(r.playMinutes / 4);
  }

  test('each question takes its play minutes off the clock, then ticks at the route’s speed', () {
    final m = match();
    open(m, AttackRoute.quick);
    expect(m.minute, closeTo(62, 0.05));
    m.tick(4); // 4 s at 15 match-seconds a second = 1 minute
    expect(m.minute, closeTo(63, 0.05));
    final easy = match();
    open(easy, AttackRoute.buildUp);
    easy.tick(4);
    expect(easy.minute, closeTo(64, 0.05), reason: 'easy questions burn the clock faster');
  });

  test('build-up: three passes in a row is a goal; a miss breaks the move down safely', () {
    final m = match();
    for (var i = 0; i < 2; i++) {
      open(m, AttackRoute.buildUp);
      m.attackResult(Outcome.bigChance);
      expect(m.headline, buildUpStage(i).$2);
      expect(m.midMove, isTrue);
    }
    open(m, AttackRoute.buildUp);
    m.attackResult(Outcome.bigChance);
    expect(m.us, 1);
    open(m, AttackRoute.buildUp);
    m.attackResult(Outcome.counter);
    expect(m.headline, 'MOVE BROKEN DOWN');
    expect(m.nextIsSave, isFalse);
    expect(m.them, 3);
  });

  test('a rare answer adds injury time - nothing else', () {
    final m = match();
    open(m, AttackRoute.quick);
    m.attackResult(Outcome.bigChance, rare: true);
    expect(m.headline, 'PENALTY!');
    expect(m.injury, baseInjury + injuryPerRare);
  });

  test('the ref blows at 90 + injury time, even mid-question', () {
    final m = match();
    open(m, AttackRoute.quick);
    m.attackResult(Outcome.bigChance, rare: true); // +2
    m.carryOn();
    m.cornerResult(false);
    m.carryOn();
    open(m, AttackRoute.buildUp);
    for (var i = 0; i < 200 && m.phase == ComebackPhase.attack; i++) {
      m.tick(1);
    }
    expect(m.headline, 'THE REF’S BLOWN UP');
    expect(m.minute, lessThan(90 + baseInjury + injuryPerRare + 0.5));
    m.carryOn();
    expect(m.phase, ComebackPhase.fullTime);
  });

  test('quick attack: right wins a corner, its own question; a miss means a save', () {
    final m = match();
    open(m, AttackRoute.quick);
    m.attackResult(Outcome.bigChance);
    expect(m.nextIsCorner, isTrue);
    m.carryOn();
    expect(m.phase, ComebackPhase.corner);
    m.cornerResult(true);
    expect(m.us, 1);
    m.carryOn();
    open(m, AttackRoute.routeOne);
    m.attackResult(Outcome.counter);
    expect(m.nextIsSave, isTrue);
    m.carryOn();
    m.defendResult(false);
    expect(m.them, 4);
  });

  test('keeper up: offered in injury time when not winning; a goal or an empty net, then full time', () {
    final m = match();
    open(m, AttackRoute.quick);
    m.tick(110); // 60 + 2 + 27.5 = 89.5
    m.attackResult(Outcome.possession);
    m.carryOn();
    expect(m.keeperUpOffered, isFalse, reason: 'not injury time yet');
    open(m, AttackRoute.routeOne);
    m.tick(1);
    m.attackResult(Outcome.possession);
    m.carryOn();
    expect(m.minute, greaterThanOrEqualTo(90));
    expect(m.keeperUpOffered, isTrue);
    m.attackWith(AttackRoute.keeperUp);
    final at = m.minute;
    m.tick(30); // the ref waits: only the corner's minute goes
    expect(m.minute, closeTo(at + 1, 0.05));
    m.attackResult(Outcome.counter);
    expect(m.headline, 'EMPTY NET');
    m.carryOn();
    expect(m.phase, m.over ? ComebackPhase.fullTime : ComebackPhase.choose, reason: 'play on if there’s time left');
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
    m.defendResult(false);
    m.carryOn();
    expect(m.phase, ComebackPhase.choose);
  });

  /// The balance: every answer right, at realistic thinking times (easy 6 s,
  /// medium 9 s, hard 12 s, corners and saves 6 s). All easy never gets a
  /// point; all medium only just wins.
  (int, int) simulate(Scenario sc, List<AttackRoute> plan) {
    final m = ComebackMatch(day: 1, scenario: sc)..kickOff();
    while (m.phase == ComebackPhase.defend) {
      m.tick(6);
      m.defendResult(true);
      m.carryOn();
    }
    var i = 0;
    while (m.phase == ComebackPhase.choose) {
      final r = plan[i++ % plan.length];
      do {
        m.attackWith(r);
        m.tick(r.playMinutes / 4);
        if (m.phase == ComebackPhase.attack) m.tick(switch (r) { AttackRoute.buildUp => 6, AttackRoute.quick => 9, _ => 12 });
        if (m.phase != ComebackPhase.attack) break; // the ref's blown
        m.attackResult(Outcome.bigChance);
        if (m.nextIsCorner) {
          m.carryOn();
          m.tick(cornerMinutes / 4);
          if (m.phase == ComebackPhase.corner) m.tick(6);
          if (m.phase != ComebackPhase.corner) break;
          m.cornerResult(true);
        }
      } while (m.midMove);
      m.carryOn();
    }
    return (m.us, m.them);
  }

  test('balance: easy alone never comes back; all medium only just wins', () {
    for (final sc in Scenario.all) {
      final (eu, et) = simulate(sc, [AttackRoute.buildUp]);
      expect(sc.us < sc.them ? eu < et : eu <= et, isTrue, reason: '${sc.name}: all easy got $eu-$et');
      final (mu, mt) = simulate(sc, [AttackRoute.buildUp, AttackRoute.quick]);
      expect(mu <= mt, isTrue, reason: '${sc.name}: easy + medium got $mu-$mt');
      final (qu, qt) = simulate(sc, [AttackRoute.quick]);
      expect(qu - qt, 1, reason: '${sc.name}: all medium got $qu-$qt');
    }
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
}
