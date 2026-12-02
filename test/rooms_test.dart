import 'package:flutter_test/flutter_test.dart';
import 'package:quizinho/data/question_history.dart';
import 'package:quizinho/domain/player_index.dart';
import 'package:quizinho/domain/tournament.dart';
import 'package:quizinho/games/buzz_race_controller.dart';
import 'package:quizinho/games/club_connections/club_connections_controller.dart';
import 'package:quizinho/multiplayer/buzz_bridge.dart';
import 'package:quizinho/multiplayer/memory_room_link.dart';
import 'package:quizinho/multiplayer/room.dart';
import 'package:quizinho/multiplayer/room_link.dart';
import 'package:quizinho/multiplayer/turn_bridge.dart';

import 'fixtures.dart';

Future<void> settle([int ms = 0]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  group('the shared tree', () {
    test('writes, merges and removes like the database', () {
      Object? t = writeAt(null, ['a', 'b'], 1);
      t = writeAt(t, ['a'], {'c': 2}, merge: true);
      expect(t, {'a': {'b': 1, 'c': 2}});
      t = writeAt(t, ['a', 'b'], null);
      expect(t, {'a': {'c': 2}});
      expect(readAt(t, ['a', 'c']), 2);
      expect(asList({'0': 'x', '1': 'y'}), ['x', 'y']);
    });
  });

  test('the main phone plays as the name picked on it - or the one left - and phones can’t take it', () async {
    final link = MemoryRoomLink();
    final teams = [
      TeamSetup(name: 'Home', colorIndex: 0, players: ['Alex', 'Pete']),
      TeamSetup(name: 'Away', colorIndex: 1, players: ['Ann', 'Bob']),
    ];
    final host = await HostRoom.open(link, teams);
    final ann = GuestRoom(link, host.code, 'phone-ann')..start();
    await settle();
    expect(host.thisPhone, isNull, reason: 'four names, nobody joined: can’t tell');
    await host.setMe((0, 'Alex'));
    await settle();
    expect(host.thisPhone, (0, 'Alex'));
    expect(ann.taken(0, 'Alex'), isTrue);
    await host.setMe(null);
    await ann.claim(1, 'Ann');
    await GuestRoom(link, host.code, 'phone-bob').claim(1, 'Bob');
    await GuestRoom(link, host.code, 'phone-pete').claim(0, 'Pete');
    await settle();
    expect(host.thisPhone, (0, 'Alex'), reason: 'everyone else joined: the one name left');
    ann.dispose();
    host.dispose();
  });

  test('a joined phone lets go of the room at full time', () async {
    final link = MemoryRoomLink();
    final teams = [TeamSetup(name: 'Home', colorIndex: 0, players: ['Ann'])];
    final host = await HostRoom.open(link, teams);
    final ann = GuestRoom(link, host.code, 'phone-ann')..start();
    await settle();
    await ann.claim(0, 'Ann');
    await host.show({'kind': 'main', 'what': 'Round 1'});
    await settle();
    expect(ann.view['kind'], 'main');
    await host.close();
    await settle();
    expect(ann.view['kind'], 'closed');
    // Anything written to that room afterwards no longer reaches the phone:
    // its connections are closed, so nothing builds up game after game.
    await link.put('rooms/${host.code}/view', {'kind': 'main', 'what': 'stale'});
    await settle();
    expect(ann.view['kind'], 'closed');
    ann.dispose();
    host.dispose();
  });

  test('joined phones hand over what they have had, and remember what the main phone asks', () async {
    final link = MemoryRoomLink();
    final hostHistory = QuestionHistory()..add('teaser', 'mine');
    final annHistory = QuestionHistory()..addAll('teaser', ['t1', 't2']);
    final host = await HostRoom.open(link, [TeamSetup(name: 'Home', colorIndex: 0, players: ['Ann'])], history: hostHistory);
    final ann = GuestRoom(link, host.code, 'phone-ann', history: annHistory)..start();
    await settle();
    expect(hostHistory.seen('teaser'), {'mine'}, reason: 'nothing until a name is picked');
    await ann.claim(0, 'Ann');
    await settle();
    expect(hostHistory.seen('teaser'), {'mine', 't1', 't2'});
    hostHistory.add('top10', 'list-9');
    await settle();
    expect(annHistory.seen('top10'), {'list-9'});
    // Room over: the main phone's back to its own.
    await host.close();
    expect(hostHistory.seen('teaser'), {'mine'});
    hostHistory.add('top10', 'after');
    await settle();
    expect(annHistory.seen('top10'), {'list-9'});
    host.dispose();
    ann.dispose();
  });

  group('a buzzer game across phones', () {
    late MemoryRoomLink link;
    late HostRoom host;
    late GuestRoom ann;
    late GuestRoom bob;
    late ClubConnectionsController game;
    late BuzzBridge bridge;
    late Tournament tournament;
    var clock = 1000;

    setUp(() async {
      link = MemoryRoomLink(clock: () => clock);
      final teams = [
        TeamSetup(name: 'Home', colorIndex: 0, players: ['Ann', 'Al']),
        TeamSetup(name: 'Away', colorIndex: 1, players: ['Bob']),
      ];
      tournament = Tournament(TournamentConfig(teams: teams));
      host = await HostRoom.open(link, teams);
      ann = GuestRoom(link, host.code, 'phone-ann')..start();
      bob = GuestRoom(link, host.code, 'phone-bob')..start();
      await settle();
      await ann.claim(0, 'Ann');
      await bob.claim(1, 'Bob');
      await settle();
      game = ClubConnectionsController(teamCount: 2, questions: [arsenalBarca()]);
      bridge = BuzzBridge(
        room: host,
        controller: game,
        tournament: tournament,
        players: PlayerIndex(const [henry, fabregas, gallas]),
        title: 'CLUB CONNECTIONS',
        prompt: 'Name a player who has played for both',
        question: () => {'clubs': [game.current.clubA.name, game.current.clubB.name]},
        answerIds: () => game.current.answerIds,
        reveal: () => ['Thierry Henry'],
        faceOff: () => null,
        paused: () => false,
      )..start();
      await settle();
    });

    tearDown(() {
      bridge.dispose();
      host.dispose();
      ann.dispose();
      bob.dispose();
    });

    test('phones join by name and see the question', () {
      expect(host.members.values.map((m) => m.name), containsAll(['Ann', 'Bob']));
      expect(ann.view['kind'], 'buzz');
      expect(asList(asMap(ann.view['question'])['clubs']), ['Arsenal', 'Barcelona']);
      expect(ann.taken(1, 'Bob'), isTrue);
    });

    /// A phone's buzz tapped at [tap] on the shared clock.
    Future<void> buzzAt(String device, int tap) =>
        link.push('rooms/${host.code}/buzzes', {'d': device, 'k': bridge.questionKey, 'at': tap + 100, 'tap': tap});

    test('the earliest tap answers, on their phone (not the first to arrive)', () async {
      final now = host.serverClock.now;
      await buzzAt('phone-bob', now);
      await buzzAt('phone-ann', now - 300); // Ann tapped first, even though hers arrives second
      await settle(300);
      expect(game.phase, BuzzPhase.answering);
      expect(game.answeringTeam, 0);
      expect(bridge.remote?.name, 'Ann');
      expect(asMap(ann.view['answering'])['device'], 'phone-ann');

      await ann.answer(bridge.questionKey, 'thierry-henry');
      await settle();
      expect(game.outcome?.scored, isTrue);
      expect(game.outcome?.team, 0);
    });

    test('a phone tapped before the main phone\'s buzz takes the answer over', () async {
      expect(host.serverClock.synced, isTrue);
      game.buzz(0); // Home, on the main phone: counts at once
      await settle();
      expect(game.answeringTeam, 0);
      expect(bridge.remote, isNull);
      await buzzAt('phone-bob', host.serverClock.now - 200); // Bob tapped 0.2 s earlier
      await settle();
      expect(game.phase, BuzzPhase.answering);
      expect(game.answeringTeam, 1);
      expect(bridge.remote?.name, 'Bob');
      expect(asMap(bob.view['answering'])['device'], 'phone-bob');
    });

    test('a phone tapped after the main phone\'s buzz doesn\'t', () async {
      game.buzz(0);
      await settle();
      await buzzAt('phone-bob', host.serverClock.now + 50);
      await settle();
      expect(game.answeringTeam, 0);
      expect(bridge.remote, isNull);
    });

    test('a wrong answer reaches the phones, so their question card shakes', () async {
      await buzzAt('phone-ann', host.serverClock.now);
      await settle(300);
      await ann.answer(bridge.questionKey, 'william-gallas');
      await settle();
      final miss = asMap(bob.view['miss']);
      expect(miss['name'], 'William Gallas');
      expect(miss['n'], isA<num>());
    });

    test('phones get the clock again when it drifts, so it never sticks', () async {
      final first = (ann.view['left']! as num).toDouble();
      for (var i = 0; i < 20; i++) {
        game.advance(const Duration(milliseconds: 100));
      }
      await settle();
      final now = (ann.view['left']! as num).toDouble();
      expect(now, lessThan(first - 1));
      expect((now - game.secondsLeft).abs(), lessThan(0.6));
    });

    test('only the answering phone can answer', () async {
      await ann.buzz(bridge.questionKey);
      await settle(300);
      await bob.answer(bridge.questionKey, 'thierry-henry');
      await settle();
      expect(game.phase, BuzzPhase.answering);
    });

    test('a team turn goes to the captain\'s phone; a named turn to that player', () async {
      final turns = TurnBridge(host, tournament)..start();
      final picked = <String>[];
      var passed = 0;
      RoomMember? showTurn(int team, {String? name}) => turns.show(
            key: 'k-$team-$name',
            team: team,
            name: name,
            stage: TurnStage.answer,
            title: 'POINTLESS',
            headline: 'Arsenal players',
            index: PlayerIndex(const [henry, fabregas]),
            answers: {'thierry-henry'},
            onPick: (p) => picked.add(p.id),
            onPass: () => passed++,
          );

      // Home's captain is Ann (first on the sheet): her phone plays it.
      expect(showTurn(0)?.name, 'Ann');
      await settle();
      expect(asMap(ann.view['who'])['device'], 'phone-ann');
      await bob.answer('k-0-null', 'thierry-henry'); // not Bob's turn
      await ann.answer('k-0-null', 'thierry-henry');
      await settle();
      expect(picked, ['thierry-henry']);

      // Al's own turn, but Al hasn't joined: played on the host.
      expect(showTurn(0, name: 'Al'), isNull);

      // Ann's phone stops checking in (locked, closed): her team's next
      // turn is played on the host, and her phone no longer counts.
      HostRoom.clock = () => DateTime.now().add(HostRoom.offlineAfter * 2);
      addTearDown(() => HostRoom.clock = DateTime.now);
      expect(showTurn(0), isNull);
      await ann.pass('k-0-null');
      await settle();
      expect(passed, 0);
      turns.dispose();
    });

    test('in a face-off only the two named phones can buzz', () async {
      bridge.dispose();
      game = ClubConnectionsController(teamCount: 2, questions: [arsenalBarca()]);
      bridge = BuzzBridge(
        room: host,
        controller: game,
        tournament: tournament,
        players: PlayerIndex(const [henry]),
        title: 'CLUB CONNECTIONS',
        prompt: '',
        question: () => const {},
        answerIds: () => game.current.answerIds,
        reveal: () => const [],
        faceOff: () => const FaceOff({0: 'Al', 1: 'Bob'}),
        paused: () => false,
      )..start();
      await ann.buzz(bridge.questionKey); // Ann isn't in this face-off
      await settle(300);
      expect(game.phase, BuzzPhase.open);
      await bob.buzz(bridge.questionKey);
      await settle(300);
      expect(game.answeringTeam, 1);
    });
  });
}
