import 'dart:typed_data';

import '../data/models.dart';
import 'text_normaliser.dart';

/// A ranked search hit.
class PlayerMatch {
  const PlayerMatch(this.player, this.score, {this.base = 0, this.exact = false, this.answer = false});
  final Player player;

  /// Higher is better: [base] plus a little for fame, plus a lot for being
  /// a right answer to the current question.
  final double score;

  /// How well the words match the name alone. ≥100 = exact full name/alias,
  /// 92 = exact surname, 88–95 = sounds like it.
  final double base;

  /// The name (or surname, or nickname) was actually said — not just a sound-alike.
  final bool exact;

  /// A right answer to the current question.
  final bool answer;
}

/// In-memory, accent-insensitive lookup over every player in the database.
///
/// Used by the answer picker today (type 3 letters → tap the name) and by
/// speech recognition in Phase 2 (transcript → best candidates). Answers are
/// always judged by stable player IDs, never by the text itself.
class PlayerIndex {
  PlayerIndex(Iterable<Player> players) {
    players.forEach(_add);
  }

  /// [base] plus [extra] players, without re-indexing [base] (Hat-Trick: the
  /// main list plus everyone who played for the set's three clubs).
  PlayerIndex.extended(PlayerIndex base, Iterable<Player> extra) {
    _entries.addAll(base._entries);
    _byId.addAll(base._byId);
    for (final p in extra) {
      if (!_byId.containsKey(p.id)) _add(p);
    }
  }

  void _add(Player p) {
    {
      final keys = <String>{};
      void add(String raw) {
        final k = normaliseName(raw);
        if (k.isNotEmpty) keys.add(k);
      }

      add(p.name);
      p.aliases.forEach(add);
      final tokens = <String>{};
      // Surnames: everything after the first name ("van dijk", "alexander arnold")
      // and the final word ("dijk", "arnold"). A first name alone is never one.
      final surnames = <String>{};
      for (final k in keys) {
        final parts = k.split(' ');
        for (final t in parts) {
          if (t.length >= 3) tokens.add(t);
        }
        if (parts.length >= 2) {
          surnames.add(parts.sublist(1).join(' '));
          if (parts.last.length >= 3) surnames.add(parts.last);
        }
      }
      // How it sounds: the spelling read as English, plus respellings of the
      // native pronunciation ("urdegord") — only ever used for sound matching.
      final soundNames = {...keys, for (final s in p.spoken) normaliseName(s)}..remove('');
      final soundTokens = {...tokens};
      final soundSurnames = {...surnames};
      for (final s in p.spoken) {
        final parts = normaliseName(s).split(' ');
        soundTokens.addAll(parts.where((t) => t.length >= 3));
        if (parts.length >= 2) {
          soundSurnames.add(parts.sublist(1).join(' '));
          soundSurnames.add(parts.last);
        }
      }
      _entries.add(_Entry(
        p,
        keys.toList(),
        tokens.toList(),
        {for (final k in soundNames) soundKey(k)}..removeWhere((k) => k.length < 3),
        {for (final t in soundTokens) soundKey(t)}..removeWhere((k) => k.length < 2),
        surnames,
        {for (final s in soundSurnames) soundKey(s)}..removeWhere((k) => k.length < 3),
        {for (final n in soundNames) if (n.contains(' ')) soundKey(n.split(' ').first)}..remove(''),
      ));
      _byId[p.id] = p;
    }
  }

  final List<_Entry> _entries = [];
  final Map<String, Player> _byId = {};

  int get length => _entries.length;
  Iterable<Player> get all => _byId.values;
  Player? byId(String id) => _byId[id];

  List<PlayerMatch> search(String query, {int limit = 8}) {
    final q = normaliseName(query);
    if (q.isEmpty) return const [];
    final hits = <PlayerMatch>[];
    for (final e in _entries) {
      final s = _score(e, q);
      if (s > 0) hits.add(PlayerMatch(e.player, s + e.player.fame * 2));
    }
    hits.sort((a, b) {
      final c = b.score.compareTo(a.score);
      return c != 0 ? c : a.player.name.compareTo(b.player.name);
    });
    return hits.length > limit ? hits.sublist(0, limit) : hits;
  }

  /// Judges a typed answer without giving anything away: it must be a full
  /// name, a known nickname or a surname — spelling slips allowed, and the
  /// first 5 letters of a surname will do; first names never. Returns every player it could mean (one =
  /// accept, several = "which one?", none = not recognised).
  List<Player> matchTyped(String text) {
    final q = normaliseName(text);
    if (q.length < 2) return const [];
    final qs = soundKey(q);
    final qb = _bagOf(q);
    final exact = <Player>[];
    final close = <Player>[];
    for (final e in _entries) {
      _sort(e, q, qs, qb, exact, close);
    }
    return _result(exact, close);
  }

  /// The same as [matchTyped], a slice at a time, giving the phone a breath
  /// between slices so typing never waits on it (a cheap phone's browser).
  /// [stale] is checked between slices: true = a newer search started, stop.
  Future<List<Player>?> matchTypedInSlices(String text, bool Function() stale) async {
    final q = normaliseName(text);
    if (q.length < 2) return const [];
    final qs = soundKey(q);
    final qb = _bagOf(q);
    final exact = <Player>[];
    final close = <Player>[];
    for (var i = 0; i < _entries.length; i++) {
      if (i % 4000 == 0 && i > 0) {
        await Future<void>.delayed(Duration.zero);
        if (stale()) return null;
      }
      _sort(_entries[i], q, qs, qb, exact, close);
    }
    return _result(exact, close);
  }

  static List<Player> _result(List<Player> exact, List<Player> close) {
    final out = exact.isNotEmpty ? exact : close;
    return out..sort((a, b) => b.fame.compareTo(a.fame));
  }

  /// One player against what's typed: an exact name, or close to it.
  void _sort(_Entry e, String q, String qs, Uint8List qb, List<Player> exact, List<Player> close) {
    if (e.keys.contains(q) || e.surnames.contains(q)) {
      exact.add(e.player);
      return;
    }
    if (q.length < 4) return;
    // One slip in a name, two in one long word ("tarkosky" is Tarkowski).
    final nearSpelling = e.keys.any((k) => _near(q, qb, k)) || e.surnames.any((k) => _near(q, qb, k));
    final soundsRight = qs.length >= 3 && (e.sounds.contains(qs) || e.surnameSounds.contains(qs));
    // The start of a surname, 5 letters or more ("ibrah", "zidan"), or of a
    // full name once the surname's begun ("zinedine zid"). Enough to show
    // you know him, too much to fish with. First names alone never count.
    final started = q.length >= 5 &&
        (e.surnames.any((k) => k.startsWith(q)) || (q.contains(' ') && e.keys.any((k) => k.startsWith(q))));
    if (nearSpelling || soundsRight || started) close.add(e.player);
  }

  /// One slip in a name, two in one long word. Names whose lengths are too
  /// far apart to ever be that close are skipped before the (slow) spelling
  /// comparison: on a cheap phone's browser, comparing every player on every
  /// key press made typing lag.
  ///
  /// Then a letter count: the spelling gap is at least how many letters one
  /// has that the other hasn't, so names far off on that are skipped too.
  /// Neither changes which names count, only how fast they're found.
  static bool _near(String q, Uint8List qb, String k) {
    final need = k.length >= 8 && !k.contains(' ') ? 0.75 : 0.8;
    final longest = q.length > k.length ? q.length : k.length;
    if (1 - (q.length - k.length).abs() / longest < need) return false;
    final allowed = ((1 - need) * longest + 1e-6).floor();
    final kb = _bags[k] ??= _bagOf(k);
    var extra = 0, missing = 0;
    for (var i = 0; i < 27; i++) {
      final d = qb[i] - kb[i];
      if (d > 0) {
        extra += d;
      } else {
        missing -= d;
      }
    }
    if ((extra > missing ? extra : missing) > allowed) return false;
    return similarity(q, k) >= need;
  }

  /// Letter counts (a-z, then everything else) for [_near].
  static final Map<String, Uint8List> _bags = {};
  static Uint8List _bagOf(String s) {
    final b = Uint8List(27);
    for (final c in s.codeUnits) {
      final i = c - 97;
      b[i >= 0 && i < 26 ? i : 26]++;
    }
    return b;
  }

  /// True when the text is only someone's first name ("thierry").
  bool isFirstNameOnly(String text) {
    final q = normaliseName(text);
    return q.isNotEmpty && !q.contains(' ') && _entries.any((e) => e.tokens.contains(q) && !e.surnames.contains(q));
  }

  /// For free text (typed or spoken): the single best player if the match is
  /// unambiguous enough to act on, else null so the UI can ask the room.
  Player? resolveConfidently(String text) {
    final hits = search(text, limit: 2);
    if (hits.isEmpty) return null;
    final best = hits.first;
    if (best.score < 90) return null;
    if (hits.length > 1 && hits[1].score >= best.score - 5) return null;
    return best.player;
  }

  /// Words people say around a name: "it's… um… David Luiz".
  static const _filler = {
    'its', 'it', 'is', 'um', 'uh', 'er', 'erm', 'umm', 'the', 'i', 'think', 'maybe', 'was', 'that',
    'player', 'oh', 'ah', 'yeah', 'yes', 'no', 'wait', 'a', 'and', 'like',
  };

  static String _cleanSpoken(String text) =>
      normaliseName(text).split(' ').where((w) => w.isNotEmpty && !_filler.contains(w)).join(' ');

  /// Search tuned for speech: spelling-based matching plus sound-alike matching.
  /// With [isAnswer], right answers to the current question rank first, so a
  /// loose sound-alike ("chesney") lands on the right player (Szczęsny).
  List<PlayerMatch> searchSpoken(String transcript, {int limit = 6, bool Function(Player)? isAnswer}) {
    final q = _cleanSpoken(transcript);
    if (q.isEmpty) return const [];
    final words = q.split(' ');
    final whole = soundKey(q);
    final wordKeys = [for (final w in words) soundKey(w)];
    final hits = <PlayerMatch>[];
    for (final e in _entries) {
      final spelt = _score(e, q);
      final answer = isAnswer?.call(e.player) ?? false;
      var s = spelt;
      if (whole.length >= 3 && e.sounds.contains(whole)) {
        // Whole name sounds right: "david louise" = David Luiz. One word that
        // only sounds like a one-word nickname is no surer than a surname.
        final sure = words.length >= 2 ? 95.0 : 90.0;
        s = s < sure ? sure : s;
      } else if (words.length >= 2 && wordKeys.every((k) => k.length >= 2 && e.tokenSounds.contains(k))) {
        s = s < 93 ? 93 : s; // every word sounds like part of the name
      } else if (whole.length >= 3 && e.surnameSounds.contains(whole)) {
        s = s < 90 ? 90 : s; // surname alone sounds right, even heard as two words ("order guard")
      } else if (answer && words.length >= 2 && words.length <= 4) {
        // The right answer, heard badly — but only if the first name roughly fits too:
        // "Pneumonia Vidić" (surname spot on) or "Martin Audiard" (close all through).
        final leads = [wordKeys.first, soundKey(words.sublist(0, words.length - 1).join(' '))];
        final firstFits = leads.any((l) => e.firstSounds.any((f) => similarity(l, f) >= 0.5));
        if (words.last.length >= 4 && e.surnames.contains(words.last)) {
          // The surname heard spelt exactly ("Bouček Szczęsny"): the first name
          // can be any old mishearing.
          s = s < 90 ? 90 : s;
        } else if (firstFits && wordKeys.last.length >= 3 && e.surnameSounds.contains(wordKeys.last)) {
          s = s < 90 ? 90 : s;
        } else if (firstFits && whole.length >= 4 && e.sounds.any((k) => similarity(whole, k) >= 0.75)) {
          s = s < 88 ? 88 : s;
        } else if (wordKeys.length == 2 &&
            e.firstSounds.contains(wordKeys.first) &&
            wordKeys.last.length >= 2 &&
            e.surnameSounds.any((k) => k.isNotEmpty && k[0] == wordKeys.last[0] && similarity(wordKeys.last, k) >= 0.6)) {
          // First name heard right, surname close and starting the same:
          // "Nicholas Aneld" is Nicolas Anelka.
          s = s < 88 ? 88 : s;
        }
      }
      if (s > 0) {
        hits.add(PlayerMatch(e.player, s + e.player.fame * 2 + (answer ? 20 : 0),
            base: s, exact: spelt >= 92, answer: answer));
      }
    }
    hits.sort((a, b) {
      final c = b.score.compareTo(a.score);
      return c != 0 ? c : a.player.name.compareTo(b.player.name);
    });
    return hits.length > limit ? hits.sublist(0, limit) : hits;
  }

  /// The player a spoken answer should count as, or null to show the "Did
  /// you mean…?" list instead. A miss never costs a life by accident:
  ///  * A right answer (per [isAnswer]) goes in even from a sound-alike —
  ///    "chesney" is Szczęsny if he's the answer — unless several right
  ///    answers sound alike, then they tap.
  ///  * A wrong answer only counts if the full name, a nickname or the exact
  ///    surname was actually said, unambiguously ("Ronaldo" → tap which), and
  ///    never from rambling chatter.
  /// [partial] = words still coming in: wrong answers need the full name.
  Player? resolveSpoken(List<String> alternatives, {bool partial = false, bool Function(Player)? isAnswer}) {
    // Recognisers list their guesses best first; the first clear-cut one wins.
    // Each guess is judged on its own so a vague one ("ronaldo") can't block a
    // clear one ("cristiano ronaldo").
    for (final (i, alt) in alternatives.indexed) {
      final words = _cleanSpoken(alt).split(' ').where((w) => w.isNotEmpty).length;
      final hits = searchSpoken(alt, limit: 6, isAnswer: isAnswer);
      final ranked = hits.where((m) => m.base >= (partial ? 90 : 88)).toList();
      // What's been said so far is the start of a right answer's name ("Tim…"
      // for Tim Cahill): it can't count as anyone else.
      final answerUnderway = hits.any((m) => m.answer && m.base >= 70);
      if (ranked.isEmpty) continue;
      final answers = ranked.where((m) => m.answer).toList();
      final others = ranked.where((m) => !m.answer).toList();
      // Someone else's full name said outright beats a loose sound-alike of the answer.
      final saidSomeoneElse = others.any((m) => m.base >= 100) && !answers.any((m) => m.exact);
      if (answers.length == 1 && !saidSomeoneElse) {
        final a = answers.first;
        // Only a surname heard ("richardson"), and it also sounds like another
        // right answer (Richarlison): the recogniser may have swapped the
        // name for a commoner word - try its other guesses, else they tap.
        final rival = a.base < 100 && hits.any((m) => m.answer && m.player.id != a.player.id && m.base >= 37);
        if (!rival) return a.player;
        continue;
      }
      if (answers.length > 1 || others.isEmpty) continue;
      final top = others.first;
      // Further down the recogniser's list, a wrong answer needs a full name
      // said exactly — never a lone surname or sound-alike long shot ("Sio"
      // for Mignolet, "Nari" for Gnabry).
      if (i > 0 && top.base < 100) continue;
      if (answerUnderway) continue;
      // Mid-speech in a game, never a wrong answer: "Tim…" is a Brazilian called
      // Tim until "…Cahill" arrives. Wrong answers wait for the pause.
      if (partial && isAnswer != null) continue;
      // One word naming someone obscure isn't an answer anyone meant ("Tim").
      if (words == 1 && top.player.fame < 3) continue;
      // A wrong answer needs the name really said: exactly, or the whole name
      // sounding right ("Virgil van Dyke") — never words that each merely sound
      // like part of someone's name ("Bouček Szczęsny" isn't Shinya Yabusaki).
      if (!(top.exact || top.base >= 95) || words > 4 || (partial && top.base < 100)) continue;
      if (others.length > 1 && others[1].score >= top.score - 6) continue;
      return top.player;
    }
    return null;
  }

  double _score(_Entry e, String q) {
    var best = 0.0;
    for (final k in e.keys) {
      if (k == q) return 100;
      if (k.startsWith(q)) best = best < 80 ? 80 : best;
      // "alexander arnold" inside "trent alexander arnold"
      if (q.contains(' ') && k.contains(' $q')) best = best < 75 ? 75 : best;
    }
    for (final t in e.tokens) {
      if (t == q) {
        // A surname in full is a real answer; a first name alone is not.
        final s = e.surnames.contains(q) ? 92.0 : 60.0;
        if (s > best) best = s;
      }
      if (t.startsWith(q)) best = best < 70 ? 70 : best;
    }
    if (best == 0 && q.length >= 4) {
      // typo tolerance: compare against full keys and single tokens
      var sim = 0.0;
      for (final k in [...e.keys, ...e.tokens]) {
        final s = similarity(q, k);
        if (s > sim) sim = s;
      }
      if (sim >= 0.75) best = 50 * sim;
    }
    return best;
  }
}

class _Entry {
  _Entry(this.player, this.keys, this.tokens, this.sounds, this.tokenSounds, this.surnames, this.surnameSounds,
      this.firstSounds);
  final Player player;
  final List<String> keys;
  final List<String> tokens;

  /// Sound keys of full names/aliases, and of individual name words.
  final Set<String> sounds;
  final Set<String> tokenSounds;
  final Set<String> surnames;
  final Set<String> surnameSounds;

  /// Sound keys of first names (for judging a half-heard right answer).
  final Set<String> firstSounds;
}
