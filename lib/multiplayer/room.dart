import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/question_history.dart';
import '../domain/tournament.dart';
import 'room_link.dart';

/// Phones in a room. The host phone runs the game and judges everything; the
/// others show the question and send buzzes and answers.
///
/// rooms/CODE/
///   host       {teams: [{name, color, players}], at}
///   members/D  {name, team, at}     a phone (device D) that picked a name
///   view       what's on screen now, drawn by every phone
///   buzzes/K   {d, k, at}           device d buzzed on question k
///   answers/K  {d, k, p | pass}     device d answered player p (or passed)

/// No I, L, O or 0/1 — easy to read off a screen and type.
const _codeLetters = 'ABCDEFGHJKMNPQRSTUVWXYZ';

String newRoomCode([Random? random]) {
  final r = random ?? Random.secure();
  return List.generate(4, (_) => _codeLetters[r.nextInt(_codeLetters.length)]).join();
}

String normaliseRoomCode(String s) => s.toUpperCase().replaceAll(RegExp('[^A-Z]'), '');

class RoomMember {
  const RoomMember({required this.device, required this.name, required this.team});
  final String device;
  final String name;
  final int team;
}

class RemoteBuzz {
  const RemoteBuzz({required this.device, required this.question, required this.at, this.tap, this.received = 0});
  final String device;
  final String question;

  /// When it reached the database (the database's clock).
  final int at;

  /// When it was tapped, on the database's clock ([ServerClock]); null from a
  /// phone that hasn't lined its clock up yet.
  final int? tap;

  /// When the host heard it, on the database's clock.
  final int received;

  /// Best guess at the tap: [tap], or [at] less a typical upload.
  int get tappedAt => tap ?? at - 150;
}

class RemoteAnswer {
  const RemoteAnswer({required this.device, required this.question, this.playerId, this.pass = false});
  final String device;
  final String question;
  final String? playerId;
  final bool pass;
}

Map<String, RoomMember> _members(Object? v) => {
      for (final e in asMap(v).entries)
        if (asMap(e.value) case final m when m['name'] is String && m['team'] is num)
          e.key: RoomMember(device: e.key, name: m['name']! as String, team: (m['team']! as num).toInt()),
    };

/// The host phone's side of a room.
class HostRoom extends ChangeNotifier {
  HostRoom._(this.link, this.code, this.history);

  /// This phone's question history: while the room's open it also counts what
  /// the joined phones have had (they hand it over as they join), and every
  /// question picked here is passed on for them to remember too.
  final QuestionHistory? history;

  final RoomLink link;
  final String code;
  String get _root => 'rooms/$code';

  /// Phones that have picked a name, by device.
  Map<String, RoomMember> members = const {};

  /// The name this (main) phone plays as, if picked here: (team, name). The
  /// joined phones can't pick it.
  (int, String)? me;
  List<TeamSetup> _teams = const [];

  /// Who's playing on this phone: the name picked here - or, when everyone
  /// else has joined on their own phones, the one name left.
  (int, String)? get thisPhone {
    if (me != null) return me;
    (int, String)? left;
    for (final (i, t) in _teams.indexed) {
      for (final n in t.players) {
        if (memberFor(i, n) != null) continue;
        if (left != null) return null; // more than one: can't tell
        left = (i, n);
      }
    }
    return left;
  }

  /// Picks (or with null, clears) the name this phone plays as.
  Future<void> setMe((int, String)? who) {
    me = who;
    notifyListeners();
    return setTeams(_teams);
  }

  /// The database's clock, as this phone reckons it (for fair buzzes).
  final ServerClock serverClock = ServerClock();
  Timer? _tick;

  /// When each phone last checked in (its member entry's "at" changing:
  /// joined phones re-save it every [GuestRoom.heartbeat]).
  final Map<String, Object?> _lastAt = {};
  final Map<String, DateTime> _heard = {};

  /// A phone that hasn't checked in for this long has gone (locked, closed,
  /// lost signal): its turns are played on the host instead.
  static const offlineAfter = Duration(seconds: 40);

  /// The clock phones are judged by (tests move it on).
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  bool online(String device) {
    final heard = _heard[device];
    return heard != null && clock().difference(heard) < offlineAfter;
  }

  final _buzzes = StreamController<RemoteBuzz>.broadcast();
  final _answers = StreamController<RemoteAnswer>.broadcast();
  final Set<String> _seenBuzzes = {};
  final Set<String> _seenAnswers = {};
  final List<StreamSubscription<Object?>> _subs = [];
  String? _lastView;

  Stream<RemoteBuzz> get buzzes => _buzzes.stream;
  Stream<RemoteAnswer> get answers => _answers.stream;

  static Future<HostRoom> open(RoomLink link, List<TeamSetup> teams, {Random? random, QuestionHistory? history}) async {
    final room = HostRoom._(link, newRoomCode(random), history);
    await room.setTeams(teams);
    await link.put('${room._root}/view', {'kind': 'lobby'});
    room._listen();
    return room;
  }

  /// Picks a room back up after the app was closed: same code, so phones
  /// that joined carry on without scanning again.
  static HostRoom reattach(RoomLink link, String code, {QuestionHistory? history}) =>
      HostRoom._(link, code, history).._listen();

  /// Names to pick from on the phones (call again if the team sheet changes).
  Future<void> setTeams(List<TeamSetup> teams) {
    _teams = teams;
    final who = me;
    // A picked name that's gone from the sheet isn't this phone's any more.
    if (who != null && (who.$1 >= teams.length || !teams[who.$1].players.contains(who.$2))) me = null;
    return serverClock.stamp(() => link.putRead('$_root/host', {
          'teams': [
            for (final t in teams) {'name': t.name, 'color': t.colorIndex, 'players': t.players},
          ],
          if (me case (final team, final name)) 'me': {'team': team, 'name': name},
          'at': serverTime,
        }));
  }

  void _listen() {
    // Keeps this phone's clock lined up with the database's (and phones see
    // the room's still alive).
    unawaited(serverClock.stamp(() => link.putRead('$_root/host/at', serverTime)));
    // A few more straight away: the quickest round trip sets the clock best,
    // and the first is often slow (the connection's still opening).
    for (var i = 1; i <= 4; i++) {
      Timer(Duration(milliseconds: 1500 * i), () {
        if (_tick != null) unawaited(serverClock.stamp(() => link.putRead('$_root/host/at', serverTime)));
      });
    }
    _tick ??= Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(serverClock.stamp(() => link.putRead('$_root/host/at', serverTime)));
    });
    if (history case final h?) {
      h.onRecord = _record;
      _subs.add(link.watch('$_root/seen').listen((v) {
        if (h.onRecord == _record) h.setOthers(seenLists(v));
      }));
    }
    _subs.add(link.watch('$_root/members').listen((v) {
      members = _members(v);
      for (final e in asMap(v).entries) {
        final at = asMap(e.value)['at'];
        if (!_heard.containsKey(e.key) || _lastAt[e.key] != at) _heard[e.key] = clock();
        _lastAt[e.key] = at;
      }
      notifyListeners();
    }));
    _subs.add(link.watch('$_root/buzzes').listen((v) {
      for (final e in asMap(v).entries) {
        if (!_seenBuzzes.add(e.key)) continue;
        final m = asMap(e.value);
        if (m['d'] is String && m['k'] is String) {
          _buzzes.add(RemoteBuzz(
            device: m['d']! as String,
            question: m['k']! as String,
            at: (m['at'] as num?)?.toInt() ?? 0,
            tap: (m['tap'] as num?)?.toInt(),
            received: serverClock.now,
          ));
        }
      }
    }));
    _subs.add(link.watch('$_root/answers').listen((v) {
      for (final e in asMap(v).entries) {
        if (!_seenAnswers.add(e.key)) continue;
        final m = asMap(e.value);
        if (m['d'] is String && m['k'] is String) {
          _answers.add(RemoteAnswer(
              device: m['d']! as String, question: m['k']! as String, playerId: m['p'] as String?, pass: m['pass'] == true));
        }
      }
    }));
  }

  /// Tells the joined phones what was just asked, to remember it.
  Future<void> _asked(String kind, List<String> ids) async {
    try {
      await link.push('$_root/asked', {'k': kind, 'i': ids});
    } catch (e) {
      debugPrint('Asked not sent: $e');
    }
  }

  late final void Function(String, List<String>) _record = (kind, ids) => unawaited(_asked(kind, ids));

  /// (Only if it's still this room's: a newer room may have taken over.)
  void _letGoOfHistory() {
    final h = history;
    if (h == null || h.onRecord != _record) return;
    h.onRecord = null;
    h.setOthers(const {});
  }

  /// The phone [name] in [team] is using, if they've joined.
  RoomMember? memberFor(int team, String name) {
    for (final m in members.values) {
      if (m.team == team && m.name == name) return m;
    }
    return null;
  }

  /// Puts [view] on every phone (skipped when nothing changed).
  /// One at a time and in order: two saves in flight can land either way
  /// round, and the phones would be left on the older view (the plain table
  /// over the one with the teaser on it). A view overtaken while it waits
  /// isn't sent at all.
  Future<void> show(Map<String, Object?> view) {
    final json = jsonEncode(view);
    if (json == _lastView) return _viewSaved;
    _lastView = json;
    return _viewSaved = _viewSaved.then((_) async {
      if (_lastView != json) return;
      try {
        await link.put('$_root/view', view);
      } catch (e) {
        debugPrint('Room view not sent: $e');
      }
    });
  }

  Future<void> _viewSaved = Future.value();

  int _lineCount = 0;

  /// The pundit's line, shown on every phone for [ms] as it is here.
  Future<void> say(String line, {int ms = 2600}) async {
    try {
      await link.put('$_root/line', {'t': line, 'n': ++_lineCount, 'ms': ms});
    } catch (e) {
      debugPrint('Room line not sent: $e');
    }
  }

  /// "Eyes on the main screen" for parts of the game played on the host phone.
  Future<void> showMainScreen(Tournament t, String what) => show({
        'kind': 'main',
        'what': what,
        'teams': teamsView(t),
      });

  /// The table after a round or at full time ([MatchTable] snapshot), as the
  /// main phone shows it.
  Future<void> showTable(Map<String, Object?> table) => show({'kind': 'table', ...table});

  /// The rules card for the game about to start, so joined phones can read
  /// along with the main phone.
  Future<void> showRules(Tournament t,
          {required String title,
          required String tagline,
          required List<String> rules,
          String whoPlays = '',
          int color = 0xFFFFCC29,
          bool doublePoints = false}) =>
      show({
        'kind': 'rules',
        'title': title,
        'tagline': tagline,
        'rules': rules,
        if (whoPlays.isNotEmpty) 'who': whoPlays,
        'color': color,
        if (doublePoints) 'double': true,
        'round': '${t.roundNumber.clamp(1, t.totalRounds)}/${t.totalRounds}',
        'teams': teamsView(t),
      });

  /// The party's over: phones show "Full time", then the room is deleted
  /// from the database a few seconds later (so they've seen it).
  Future<void> end() async {
    await close();
    await Future<void>.delayed(const Duration(seconds: 10));
    try {
      await link.remove(_root);
    } catch (_) {}
  }

  Future<void> close() async {
    _letGoOfHistory();
    _tick?.cancel(); // no more saves once it's over (they'd bring the room back)
    _tick = null;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    try {
      await link.put('$_root/view', {'kind': 'closed'});
    } catch (_) {}
  }

  @override
  void dispose() {
    _letGoOfHistory();
    _tick?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _buzzes.close();
    _answers.close();
    super.dispose();
  }
}

/// The joined phones' question lists, as they're kept in a room (by phone,
/// then kind).
Map<String, Map<String, List<String>>> seenLists(Object? v) => {
      for (final e in asMap(v).entries)
        e.key: {
          for (final k in asMap(e.value).entries) k.key: [for (final id in asList(k.value)) '$id'],
        },
    };

/// Team names, colours and scores for a view.
List<Map<String, Object?>> teamsView(Tournament t) => [
      for (var i = 0; i < t.teamCount; i++)
        {'name': t.teamName(i), 'color': t.config.teams[i].colorIndex, 'score': t.scores[i]},
    ];

/// A joining phone's side of a room.
class GuestRoom extends ChangeNotifier {
  GuestRoom(this.link, String code, this.device, {this.history}) : code = normaliseRoomCode(code);

  /// This phone's question history: handed to the main phone on joining (so it
  /// can avoid what this phone's had), and added to as the main phone asks.
  final QuestionHistory? history;
  final Set<String> _askedSeen = {};

  final RoomLink link;
  final String code;
  final String device;
  String get _root => 'rooms/$code';

  /// Team sheet from the host (null until loaded).
  List<TeamSetup>? teams;

  /// No room with this code.
  bool missing = false;
  Map<String, RoomMember> members = const {};

  /// What the host is showing now.
  Map<String, Object?> view = const {};

  /// The pundit's latest line, as the main phone says it ({t, n, ms}). Not
  /// the one already there on joining: only lines said from then on.
  final ValueNotifier<Map<String, Object?>?> line = ValueNotifier(null);
  bool _lineSeen = false;
  final List<StreamSubscription<Object?>> _subs = [];

  RoomMember? get me => members[device];

  /// How often this phone tells the host it's still here (re-saving its
  /// name), so a phone that's gone doesn't get handed the next turn.
  static const heartbeat = Duration(seconds: 12);
  Timer? _beat;

  void start() {
    _beat ??= Timer.periodic(heartbeat, (_) {
      if (me case final m?) claim(m.team, m.name);
    });
    // Line the clock up properly early (the quickest round trip wins), so
    // buzzes are timed fairly from the first question.
    for (var i = 1; i <= 4; i++) {
      Timer(Duration(milliseconds: 1500 * i), () {
        if (_beat == null) return;
        if (me case final m?) claim(m.team, m.name);
      });
    }
    if (history case final h?) {
      _subs.add(link.watch('$_root/asked').listen((v) {
        for (final e in asMap(v).entries) {
          if (!_askedSeen.add(e.key)) continue;
          final m = asMap(e.value);
          if (m['k'] is String) h.addFromRoom(m['k']! as String, [for (final id in asList(m['i'])) '$id']);
        }
      }));
    }
    _subs.add(link.watch('$_root/host').listen((v) {
      final m = asMap(v);
      if (m.isEmpty) {
        missing = true;
        // The room was there and now it's gone: the game is over.
        if (teams != null) _stop();
      } else {
        missing = false;
        final me = asMap(m['me']);
        hostMe = me['name'] is String && me['team'] is num ? ((me['team']! as num).toInt(), me['name']! as String) : null;
        teams = [
          for (final t in asList(m['teams']))
            if (asMap(t) case final tm)
              TeamSetup(
                name: '${tm['name'] ?? ''}',
                colorIndex: (tm['color'] as num?)?.toInt() ?? 0,
                players: [for (final p in asList(tm['players'])) '$p'],
              ),
        ];
      }
      notifyListeners();
    }));
    _subs.add(link.watch('$_root/members').listen((v) {
      members = _members(v);
      notifyListeners();
    }));
    _subs.add(link.watch('$_root/line').listen((v) {
      if (_lineSeen) line.value = asMap(v);
      _lineSeen = true;
    }));
    _subs.add(link.watch('$_root/view').listen((v) {
      view = asMap(v);
      notifyListeners();
      // Full time: the phone lets go of the room by itself (connections and
      // the 12-second check-in), so nothing carries over into the next game
      // - even if this tab is just left open.
      if (view['kind'] == 'closed') _stop();
    }));
  }

  /// Stops listening and checking in. The last view stays on screen.
  void _stop() {
    _beat?.cancel();
    _beat = null;
    final subs = [..._subs];
    _subs.clear();
    // Not from inside a listener callback mid-delivery.
    scheduleMicrotask(() {
      for (final s in subs) {
        s.cancel();
      }
    });
  }

  /// The name the main phone plays as, if it picked one.
  (int, String)? hostMe;

  /// Taken by another phone (or by the main phone).
  bool taken(int team, String name) =>
      hostMe == (team, name) || members.values.any((m) => m.team == team && m.name == name && m.device != device);

  /// Also lines this phone's clock up with the database's ([serverClock]):
  /// every check-in is a timed save.
  ///
  /// The first time, it also hands the main phone this phone's question list.
  Future<void> claim(int team, String name) {
    if (!_seenSent && history != null) {
      _seenSent = true;
      final mine = history!.export();
      if (mine.isNotEmpty) unawaited(_sendSeen(mine));
    }
    return serverClock.stamp(
        () => link.putRead('$_root/members/$device', {'name': name, 'team': team, 'at': serverTime}));
  }

  bool _seenSent = false;

  Future<void> _sendSeen(Map<String, List<String>> mine) async {
    try {
      await link.put('$_root/seen/$device', mine);
    } catch (e) {
      _seenSent = false; // try again at the next check-in
      debugPrint('Seen not sent: $e');
    }
  }

  /// The database's clock, as this phone reckons it.
  final ServerClock serverClock = ServerClock();

  Future<void> leave() => link.remove('$_root/members/$device');

  /// Carries the moment of the tap on the shared clock, so the main phone
  /// can judge it fairly against its own buzzers.
  Future<void> buzz(String question) => link.push('$_root/buzzes', {
        'd': device,
        'k': question,
        'at': serverTime,
        if (serverClock.synced) 'tap': serverClock.now,
      });

  Future<void> answer(String question, String playerId) =>
      link.push('$_root/answers', {'d': device, 'k': question, 'p': playerId});

  Future<void> pass(String question) => link.push('$_root/answers', {'d': device, 'k': question, 'pass': true});

  @override
  void dispose() {
    _beat?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}
