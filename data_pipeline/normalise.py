"""Turn the raw Wikidata dump into Quizinho's seed files.

    python3 data_pipeline/normalise.py            # writes seed/players.json + seed/clubs.json
    python3 data_pipeline/normalise.py --report   # stats only, writes nothing

Reads data_pipeline/raw/*.json.gz (from wikidata_fetch.py). The output uses
the same format as the hand-written demo seed, so build_db.py works unchanged.

Rules for "played for a club" (see README):
  * senior first teams only — national teams, youth, reserve and B sides,
    women's sides and futsal are dropped
  * spells recorded with 0 matches played are dropped (signed, never played)
  * spells with no start date are dropped (can't place them in a career)
  * loans are kept and flagged
"""

from __future__ import annotations

import argparse
import datetime as dt
import gzip
import json
import pathlib
import re
import sys
import unicodedata
from collections import Counter, defaultdict

ROOT = pathlib.Path(__file__).resolve().parent
RAW = ROOT / "raw"
SEED = ROOT / "seed"

# Team types (P31) that are never a senior men's club side. Checked against the
# real dump — several plausible-looking codes turned out to be attached to
# Juventus, Barcelona etc., so only verified codes are listed here.
EXCLUDE_TYPES = {
    "Q6979593", "Q135408445", "Q23905105", "Q23759293", "Q45053817",  # national / olympic / national B
    "Q23901123", "Q23904672", "Q23904673", "Q21945604",  # youth national teams
    "Q2412834",  # reserve team (Barça Atlètic, Castilla, Jong Ajax, Bayern II)
    "Q18558301", "Q2367225",  # university / college teams
    "Q13393265", "Q4498974", "Q17156793", "Q17376093",  # basketball, ice hockey, NFL, cricket
}
# Reserve sides whose Wikidata label doesn't say so (or has been vandalised).
RESERVE_CLUBS = {
    "Q950835",  # Sevilla Atlético, labelled "FC barcelona" (gave Sergio Ramos a Barcelona spell)
}

NON_SENIOR_LABEL = re.compile(
    r"(\bU-?\d{2}\b|\bunder[- ]?\d{2}\b|\byouth\b|\bacademy\b|\breserves?\b|\bjuvenil\b|\bprimavera\b"
    r"|\bjong\b|\bcastilla\b|\batl[eè]tic\b"
    r"|\bfutsal\b|\bnational\b|\bolympic\b|\bstatistics\b| B$| II$| III$| C$|\bB team\b| Sub-\d\d\b)",
    re.IGNORECASE,
)
# Women's teams are kept (the women's game is its own pool, never mixed into
# men's questions). Known by type, or by the label when the type is missing.
WOMEN_TYPES = {"Q28140340", "Q51481377"}  # women's association football club / team
WOMEN_LABEL = re.compile(
    r"(\bwomen\b|\bladies\b|\bfemen[ií]\w*|\bf[ée]minin\w*|\bfrauen\b|\bdamen\b|\bvrouwen\b"
    r"|\bkvinner\b|\bdam\b|\bW\.?F\.?C\.?$)",
    re.IGNORECASE,
)


def womens_club(c: dict) -> bool:
    return bool(set(c.get("types", [])) & WOMEN_TYPES) or bool(WOMEN_LABEL.search(c.get("name") or ""))


# A team must carry at least one of these types — this is what keeps out the
# cities and countries that bad P54 statements point at ("Brazil", "Messina").
CLUB_TYPES = {
    "Q476028", "Q847017", "Q94579592", "Q15944511", "Q28140340", "Q51481377", "Q13580678",
    "Q103229495", "Q14752149", "Q12973014", "Q10517054", "Q20639856", "Q163740", "Q4830453",
}
# FIFA codes where Wikidata only gives ISO codes (or nothing, for the home nations).
FIFA = {
    "Q21": "ENG", "Q22": "SCO", "Q25": "WAL", "Q26": "NIR", "Q55": "NED",
    "PRT": "POR", "DEU": "GER", "NLD": "NED", "CHE": "SUI", "HRV": "CRO", "DNK": "DEN", "GRC": "GRE",
    "URY": "URU", "CHL": "CHI", "ZAF": "RSA", "PRY": "PAR", "BGR": "BUL", "SVN": "SVN", "IRN": "IRN",
    "NGA": "NGA", "CIV": "CIV", "DZA": "ALG", "MAR": "MAR", "TUN": "TUN", "SAU": "KSA", "ARE": "UAE",
    "PHL": "PHI", "IDN": "IDN", "MYS": "MAS", "LVA": "LVA", "IRL": "IRL", "TGO": "TOG", "GMB": "GAM",
    "ZWE": "ZIM", "ZMB": "ZAM", "AGO": "ANG", "MDG": "MAD", "HND": "HON", "SLV": "SLV", "GTM": "GUA",
    "CRI": "CRC", "HTI": "HAI", "TTO": "TRI", "VCT": "VIN", "KNA": "SKN", "LKA": "SRI", "NPL": "NEP",
}
LOAN = {"Q2914547"}  # loan (19,700 uses in the dump; other acquisition codes are transfers)
# Formal bits to strip from club names for display ("AFC Ajax" -> "Ajax").
CLUB_PREFIX = re.compile(r"^(P\.?F\.?C\.?|F\.?C\.?|A\.?F\.?C\.?|C\.?F\.?|S\.?L\.?|SV|S\.?S\.?C\.?|R\.?C\.?D\.?|K\.?R\.?C\.?|E\.?C\.?|S\.?C\.?"
                         r"|A\.C\.|S\.S\.|U\.?S\.?|Club Atl[ée]tico|Clube(?= Atl)|Club de F[úu]tbol|Esporte Clube|Calcio|TSG 1899) ")
# "Real Betis Balompié" -> "Real Betis", "Cagliari Calcio" -> "Cagliari", "Parma Calcio 1913" -> "Parma".
CLUB_SUFFIX = re.compile(r" (F\.?C\.?|A\.?F\.?C\.?|C\.?F\.?|S\.?C\.?|E\.?C\.?|FBPA|Club de F[úu]tbol|Football Club|K\.?V\.?|S\.?A\.?D\.?"
                         r"|Balompi[ée]|Calcio(?: \d{4})?|(?:Esporte )?Futebol Clube|Esporte Clube|F[úu]tbol Club)$")
POSITION_CODES = [
    ("goalkeeper", "GK"), ("centre-back", "CB"), ("center back", "CB"), ("full-back", "FB"), ("fullback", "FB"),
    ("wing-back", "WB"), ("defender", "DF"), ("defensive midfielder", "DM"), ("attacking midfielder", "AM"),
    ("winger", "W"), ("midfielder", "MF"), ("centre-forward", "ST"), ("striker", "ST"), ("forward", "FW"),
]


def load(name: str):
    with gzip.open(RAW / f"{name}.json.gz", "rt", encoding="utf-8") as f:
        return json.load(f)


def slug(text: str) -> str:
    t = unicodedata.normalize("NFKD", text.replace("'", "").replace("’", ""))
    t = "".join(c for c in t if not unicodedata.combining(c)).lower()
    t = t.replace("ø", "o").replace("ß", "ss").replace("ł", "l").replace("đ", "d").replace("ı", "i").replace("æ", "ae")
    return re.sub(r"[^a-z0-9]+", "-", t).strip("-")


def year(date: str | None) -> int | None:
    if not date:
        return None
    m = re.match(r"^-?(\d{4})", date)
    return int(m.group(1)) if m else None


def player_fame(sitelinks: int, women: bool = False) -> int:
    if women:  # women's players have far fewer Wikipedia pages at the same standing
        return 5 if sitelinks >= 45 else 4 if sitelinks >= 32 else 3 if sitelinks >= 20 else 2 if sitelinks >= 11 else 1
    # calibrated on the dump: ~90 at 5, ~450 at 4+, ~2,500 at 3+
    return 5 if sitelinks >= 85 else 4 if sitelinks >= 60 else 3 if sitelinks >= 42 else 2 if sitelinks >= 28 else 1


def club_fame(sitelinks: int) -> int:
    # ~50 clubs at 5, ~200 at 4+, ~650 at 3+
    return 5 if sitelinks >= 95 else 4 if sitelinks >= 70 else 3 if sitelinks >= 48 else 2 if sitelinks >= 30 else 1


def position_code(labels: list[str]) -> str | None:
    for label in labels:
        low = label.lower()
        for key, code in POSITION_CODES:
            if key in low:
                return code
    return None


# Typos and vandalism in Wikidata labels, by Wikidata id.
NAME_FIXES = {
    "Q108159340": "Arda Güler",      # Greek capital alpha
    "Q20645743": "Álvaro Montero",   # vandalised label
    "Q27990922": "Ayumu Seko",       # stray digits
    "Q4105046": "Akanni-Sunday Wasiu",
    "Q2183285": "Mich D'Avray",
    "Q1138205": "Paweł Abbott",       # missing space
    "Q55973303": "Kennedy Egbus Mikuni",
    "Q222151": "João Moutinho",      # zero for o
    "Q19116103": "André Onana",
    "Q22082660": "Robert Arboleda",  # zero for o
    "Q2612089": "Johnny Herrera",    # vandalised label
    "Q60736591": "Brian Rodríguez",
    "Q11557367": "Takuma Asano",
    "Q186330": "Rafael Márquez",
    "Q294204": "Joaquín",
    "Q218394": "Frédéric Kanouté",
    "Q14602686": "Gabriel Paulista",
    "Q372605": "Nicolás Gaitán",
    "Q251721": "Ángel Labruna",
    "Q10557534": "Mahmoud Kahraba",
    "Q1042372": "Carlo Parola",
    "Q946473": "Umut Bulut",
    "Q133760": "Jordan Spence",
    "Q933222": "Mohammad Reza Khalatbari",
    "Q16302370": "Guido Vadalá",
    "Q1996365": "Aldo Leão Ramírez",
    "Q936015": "Florin Petre",
    "Q30089624": "Lucas Paquetá",
    "Q603681": "Antonio Mirante",
    "Q15130650": "Roger Martínez",
    "Q529244": "Julio César de León",
    "Q2557773": "Fabián Rinaudo",
}
# Greek/Cyrillic letters that look Latin, slipped into Latin-script names.
_LOOKALIKES = str.maketrans("ΑΒΕΗΙΚΜΝΟΡΤΧΥΖаеорсухАВЕКМНОРСТХ", "ABEHIKMNOPTXYZaeopcyxABEKMHOPCTX")


def clean_name(name: str | None, qid: str | None = None) -> str | None:
    """Drop disambiguation like 'Pedro (footballer, born 1987)'."""
    if qid in NAME_FIXES:
        return NAME_FIXES[qid]
    if not name or re.fullmatch(r"Q\d+", name):
        return None
    name = re.sub(r"\s*\(.*?\)\s*$", "", name).strip()
    if re.search(r"[A-Za-zÀ-ž]", name):
        name = name.translate(_LOOKALIKES)
    return name or None


def good_alias(alias: str, name: str) -> bool:
    """Keep short nicknames/surname forms; drop full legal names and junk."""
    if alias == name or len(alias) < 2 or len(alias) > 28 or re.search(r"[\d()\[\],/]", alias):
        return False
    return len(alias.split()) <= 3


def senior_club(c: dict) -> bool:
    types = set(c.get("types", []))
    if types & EXCLUDE_TYPES or not types & CLUB_TYPES:
        return False
    return not NON_SENIOR_LABEL.search(c.get("name") or "")


def display_club_name(name: str, aliases: list[str]) -> str:
    """Everyday name: the shortest alias found inside the formal label
    ("Clube de Regatas do Flamengo" -> "Flamengo"), then strip FC/AFC etc."""
    out = name
    for _ in range(2):
        out = CLUB_SUFFIX.sub("", CLUB_PREFIX.sub("", out)).strip()
    if len(out) > 22:
        # still long ("Clube de Regatas do Flamengo"): use the longest alias that
        # appears inside it, so "Bayern Munich" never shrinks to "Munich"
        words = f" {out.lower()} "
        inside = [a for a in aliases if len(a) >= 5 and f" {a.lower()} " in words and len(a) < len(out)]
        if inside:
            out = max(inside, key=len)
    return out or name


def country_code(qid: str, countries: dict) -> str | None:
    if qid in FIFA:
        return FIFA[qid]
    c = countries.get(qid, {})
    code = c.get("fifa") or c.get("iso3")
    return FIFA.get(code, code) if code else None


# A senior national side: not youth, Olympic, B, futsal, beach or amateur.
NOT_SENIOR = re.compile(r"under-?\d|\bU-?\d|\byouth\b|olympic|\bB\b|\bfutsal\b|\bbeach\b|\bamateur\b|"
                        r"\bmilitary\b|\buniversit|\bstudent|\bschool|\bunder\b|\breserve", re.I)
NATIONAL = re.compile(r"\bnational\b.*\bteam\b", re.I)
HOME_NATIONS = [("Northern Ireland", "NIR"), ("Republic of Ireland", "IRL"), ("England", "ENG"),
                ("Scotland", "SCO"), ("Wales", "WAL")]


def senior_nations(spells_raw: list[dict], clubs_raw: dict, countries: dict) -> dict[str, str]:
    """Player QID -> FIFA code of the senior national team they played for."""
    nation_of: dict[str, str] = {}
    for cid, c in clubs_raw.items():
        name = c.get("name") or ""
        if not NATIONAL.search(name) or NOT_SENIOR.search(name):
            continue
        code = next((k for n, k in HOME_NATIONS if name.startswith(n)), None)
        if code is None and c.get("country"):
            code = country_code(c["country"], countries)
        if code and code != "GBR":
            nation_of[cid] = code
    best: dict[str, tuple] = {}
    for sp in spells_raw:
        code = nation_of.get(sp["team"])
        if not code:
            continue
        key = (sp.get("apps") or 0, sp.get("end") or "9999")
        if sp["player"] not in best or key > best[sp["player"]][0]:
            best[sp["player"]] = (key, code)
    return {pid: code for pid, (_, code) in best.items()}


def _fold(t: str | None) -> str:
    return unicodedata.normalize("NFKD", t or "").encode("ascii", "ignore").decode().lower()


def pl_appearances(players_raw: list[dict]) -> dict[str, dict[str, tuple[int, int]]]:
    """Every Premier League appearance (raw/pl_matches.json.gz), as our
    Wikidata id -> PL club id -> (first season, last season). A feed player
    is ours when the birth date matches and a name word is shared."""
    path = RAW / "pl_matches.json.gz"
    pl_path = SEED / "pl_clubs.json"
    if not path.exists() or not pl_path.exists():
        return {}
    d = json.load(gzip.open(path, "rt", encoding="utf-8"))
    pl_clubs = json.loads(pl_path.read_text(encoding="utf-8"))["clubs"]  # qid -> "Arsenal F.C."

    def club_qid(feed_name: str) -> str | None:
        f = _fold(feed_name)
        hits = [q for q, n in pl_clubs.items() if _fold(n).startswith(f) or f in _fold(n)]
        return hits[0] if len(hits) == 1 else None
    team_q = {t[1]: club_qid(t[1]) for m in d["matches"] for t in m["teams"]}
    by_dob: dict[str, list[dict]] = defaultdict(list)
    for p in players_raw:
        if p.get("dob"):
            by_dob[p["dob"]].append(p)

    def words(*names: str) -> set[str]:
        return {w for n in names for w in re.findall(r"[a-z]+", _fold(n)) if len(w) > 2}
    ours: dict[str, str | None] = {}
    for pid, (name, millis, _) in d["people"].items():
        if millis is None:
            continue
        import datetime as _dt
        dob = _dt.datetime.fromtimestamp(millis / 1000, _dt.timezone.utc).date().isoformat()
        want = words(name)
        last = words(name.split()[-1]) if name.split() else set()
        cands = [p for p in by_dob.get(dob, []) if want & words(p.get("name") or "", *p.get("aliases", []))]
        best = [p for p in cands if last & words(p.get("name") or "", *p.get("aliases", []))] or cands
        ours[pid] = best[0]["id"] if len(best) == 1 else None
    out: dict[str, dict[str, tuple[int, int]]] = defaultdict(dict)
    for m in d["matches"]:
        season = int(re.search(r"(\d{4})/", m["season"]).group(1))
        names = {str(t[0]): t[1] for t in m["teams"]}
        on = {e[2] for e in m["events"] if e[0] == "S" and e[1] == "ON"}
        for tid, rows in m["lineups"].items():
            club = team_q.get(names.get(tid, ""))
            if not club:
                continue
            for pid, _, start in rows:
                if not (start or pid in on):
                    continue
                q = ours.get(str(pid))
                if not q:
                    continue
                a, b = out[q].get(club, (season, season))
                out[q][club] = (min(a, season), max(b, season))
    return out


def cross_check(by_player: dict, players_raw: list[dict], keep_clubs: dict, stats: Counter) -> None:
    """Belt and braces for careers: Wikidata's clubs, the English Wikipedia
    infobox's (raw/infobox.json.gz) and every Premier League line-up.

    Where they agree, nothing changes. Where they don't:
      infobox only     the club is added (Wikidata goes stale on recent moves:
                       Andersen and Sarr at Palace, Arthur's Liverpool loan)
      Wikidata only    kept if a Premier League line-up confirms it or
                       Wikidata records games there, else dropped (youth
                       sides, coaching jobs: Busquets at Lleida)
      years differ     the infobox's years are used
      line-ups only    a Premier League club neither source has is added
    A club counts if he played a game there in any competition: no league
    games but a cup or European one (career-statistics table) still counts.
    Every disagreement goes in seed/career_anomalies.json, best-known players
    first, to check by hand."""
    path = RAW / "infobox.json.gz"
    infobox = json.load(gzip.open(path, "rt", encoding="utf-8")) if path.exists() else {}
    pl = pl_appearances(players_raw)
    current = max((b for clubs in pl.values() for _, b in clubs.values()), default=0)  # season under way
    names = {p["id"]: (p.get("name") or p["id"], p.get("sitelinks", 0)) for p in players_raw}
    anomalies: list[dict] = []

    def note(q: str, kind: str, club: str, detail: str = "") -> None:
        stats[f"career_{kind}"] += 1
        n, sl = names.get(q, (q, 0))
        anomalies.append({"player": n, "wikidata": q, "sitelinks": sl, "kind": kind,
                          "club": keep_clubs.get(club, {}).get("name", club), "detail": detail})

    def clashes(s: dict, ib: list[dict]) -> bool:
        """Overlaps a non-loan infobox spell by more than a season."""
        a0, a1 = s["start"], s["end"] or current
        return any(min(a1, i["end"] or current) - max(a0, i["start"]) >= 1 for i in ib if not i["loan"])

    for q in sorted(set(by_player) | set(infobox) | set(pl)):
        wd = by_player.get(q, [])
        # 0 league games still counts if the career-statistics table shows
        # cup or European games there ("total"): he played for them.
        rows = [r for r in infobox.get(q, []) if not r.get("national") and r["team"] in keep_clubs
                and (r.get("apps") != 0 or (r.get("total") or 0) > 0) and r.get("start")]
        if rows:
            ib = [{"club": r["team"], "start": r["start"], "end": r["end"], "loan": bool(r.get("loan")),
                   "raw_start": f"{r['start']}-07-01", "apps": r.get("apps"), "goals": r.get("goals")} for r in rows]
            ib_clubs = {s["club"] for s in ib}
            wd_clubs = {s["club"] for s in wd}
            merged = list(ib)
            for s in wd:
                if s["club"] in ib_clubs:
                    starts = [i["start"] for i in ib if i["club"] == s["club"]]
                    if min(abs(s["start"] - x) for x in starts) > 1:
                        note(q, "years_differ", s["club"], f"Wikidata {s['start']}, infobox {sorted(starts)}")
                elif s["club"] in pl.get(q, {}):
                    merged.append(s)
                    note(q, "wikidata_only_kept", s["club"], "confirmed by Premier League line-ups")
                elif (s.get("apps") or 0) > 0 and not clashes(s, ib):
                    # Wikidata records games there, in a gap in the infobox's
                    # career: a real spell the infobox didn't link up (Keegan,
                    # Scunthorpe, 124 games). One that overlaps the infobox's
                    # clubs is a duplicate entry or a mistake (Passarella's
                    # second River Plate; Vidal at Universidad de Chile).
                    merged.append(s)
                    note(q, "wikidata_only_kept", s["club"], f"{s['apps']} games on Wikidata")
                else:
                    note(q, "wikidata_only_dropped", s["club"], f"{s['start']}-{s['end'] or ''}")
            for c in ib_clubs - wd_clubs:
                if wd:
                    note(q, "infobox_only_added", c)
        else:
            merged = list(wd)
        have = {s["club"] for s in merged}
        for c, (a, b) in pl.get(q, {}).items():
            if c not in have and c in keep_clubs:
                end = None if b >= current else b + 1  # still there this season
                merged.append({"club": c, "start": a, "end": end, "loan": False, "raw_start": f"{a}-08-01",
                               "apps": None, "goals": None})
                note(q, "premier_league_only_added", c, f"{a}-{end or ''}")
        if merged:
            by_player[q] = merged
    anomalies.sort(key=lambda a: (-a["sitelinks"], a["wikidata"], a["kind"], a["club"]))
    kinds = Counter(a["kind"] for a in anomalies)
    (SEED / "career_anomalies.json").write_text(json.dumps(
        {"_note": "Where Wikidata, the Wikipedia infobox and the Premier League line-ups disagree on a career, "
                  "and what normalise.py did about it (see cross_check). Best-known players first. "
                  f"Counts: {dict(kinds)}",
         "anomalies": anomalies[:3000]}, ensure_ascii=False, indent=0), encoding="utf-8")
    print(f"careers cross-checked: {dict(kinds)}")


class CareerGuard:
    """Vandalism guard. Wikipedia and Wikidata are open to anyone, and bad
    edits are usually undone within hours, so a change to a player's PAST
    career (a club gained or lost, against what's live now in
    seed/players.json) only goes live once two refreshes in a row have seen
    it. Until then the live version stays, and the change waits in
    seed/career_pending.json; one that isn't seen again is forgotten.
    New transfers (a club starting this season or last) and new players go
    live straight away. accept_all puts everything live (after a rule fix).
    Applied to each player's final career, exactly as it would ship."""

    def __init__(self, keep_clubs: dict, stats: Counter, accept_all: bool = False) -> None:
        self.keep_clubs, self.stats, self.accept_all = keep_clubs, stats, accept_all
        live_path, self.pending_path = SEED / "players.json", SEED / "career_pending.json"
        self.live = ({p["wikidata"]: p["career"] for p in json.loads(live_path.read_text(encoding="utf-8"))["players"]}
                     if live_path.exists() else {})
        self.pending = (json.loads(self.pending_path.read_text(encoding="utf-8")).get("pending", {})
                        if self.pending_path.exists() and not accept_all else {})
        self.recent = dt.date.today().year - 1
        self.still: dict[str, dict[str, str]] = {}

    def apply(self, q: str, career: list[dict]) -> list[dict]:
        if q not in self.live:
            return career  # a new player: nothing live to protect
        was = {s[0]: s for s in self.live[q]}
        now = {s["club"] for s in career}
        waiting = self.pending.get(q, {})
        put_back = False
        for c in now - was.keys():
            if min(s["start"] for s in career if s["club"] == c) >= self.recent:
                continue  # a new move
            if self.accept_all or waiting.get(c) == "add":
                self.stats["career_change_live"] += 1
                continue
            career = [s for s in career if s["club"] != c]
            self.still.setdefault(q, {})[c] = "add"
            self.stats["career_change_held"] += 1
        for c in was.keys() - now:
            if c not in self.keep_clubs:
                continue  # the club itself is gone (excluded by a rule)
            if self.accept_all or waiting.get(c) == "remove":
                self.stats["career_change_live"] += 1
                continue
            s = was[c]
            career.append({"club": c, "start": s[1], "end": s[2], "loan": len(s) > 3,
                           "raw_start": f"{s[1]}-07-01", "apps": None, "goals": None})
            self.still.setdefault(q, {})[c] = "remove"
            self.stats["career_change_held"] += 1
            put_back = True
        # Only re-sort when a held spell went back in (otherwise the order by
        # exact date - a loan in February before a move in August - stands).
        return sorted(career, key=lambda s: (s["start"], s["raw_start"])) if put_back else career

    def save(self) -> None:
        self.pending_path.write_text(json.dumps(
            {"_note": "Past-career changes seen once, waiting for a second refresh before going live "
                      "(normalise.py CareerGuard): player -> {club: add|remove}.",
             "pending": self.still}, indent=0, sort_keys=True), encoding="utf-8")
        print(f"career changes: {self.stats['career_change_live']} live, "
              f"{self.stats['career_change_held']} held for a second look")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--min-club-sitelinks", type=int, default=10, help="drop very obscure clubs")
    ap.add_argument("--accept-all", action="store_true",
                    help="put every career change live now (after changing the rules, not for a normal refresh)")
    args = ap.parse_args()

    players_raw = load("players")
    spells_raw = load("spells")
    clubs_raw = {c["id"]: c for c in load("clubs")}
    countries = {c["id"]: c for c in load("countries")} if (RAW / "countries.json.gz").exists() else {}
    stats: Counter = Counter()
    # Hand-checked fixes for wrong Wikidata spells (seed/career_corrections.json).
    fixes = {(f["player"], f["team"], f["start"]): f["to"]
             for f in json.loads((SEED / "career_corrections.json").read_text(encoding="utf-8"))["spells"]}
    fixed = []
    for s in spells_raw:
        key = (s["player"], s["team"], year(s.get("start")))
        if key in fixes:
            stats["spell_corrected"] += 1
            if fixes[key] is None:
                continue
            s = {**s, "team": fixes[key]}
        fixed.append(s)
    spells_raw = fixed

    # ---- clubs ------------------------------------------------------------
    keep_clubs: dict[str, dict] = {}
    for cid, c in clubs_raw.items():
        if cid in RESERVE_CLUBS:
            stats["club_not_senior"] += 1
            continue
        name = clean_name(c.get("name"))
        if not name:
            stats["club_no_name"] += 1
            continue
        if not senior_club({**c, "name": name}):
            stats["club_not_senior"] += 1
            continue
        if c.get("sitelinks", 0) < args.min_club_sitelinks:
            stats["club_too_obscure"] += 1
            continue
        women = womens_club({**c, "name": name})
        base = WOMEN_LABEL.sub("", name).strip(" -–,") if women else name
        # US/Canadian club names are mostly city + FC ("Los Angeles FC") — keep them whole
        short = base if c.get("country") in ("Q30", "Q16") else display_club_name(base, c.get("aliases", []))
        if women:
            short = f"{short} Women"  # "Arsenal W.F.C." -> "Arsenal Women", never just "Arsenal"
        keep_clubs[cid] = {**c, "name": short, "formal": name, "women": women}
    # A short name that's another club's too ("Arsenal Fútbol Club" -> "Arsenal")
    # keeps its full name.
    taken = defaultdict(int)
    for c in keep_clubs.values():
        taken[c["name"]] += 1
    for c in keep_clubs.values():
        if taken[c["name"]] > 1 and c["name"] != c["formal"]:
            c["name"] = c["formal"]

    # ---- spells -----------------------------------------------------------
    # The senior national team each player represented: the nationality a
    # football fan means (Giggs is Wales, not "GBR"). Most caps wins.
    capped = senior_nations(spells_raw, clubs_raw, countries)
    by_player: dict[str, list[dict]] = defaultdict(list)
    new_moves: list[dict] = []
    for s in spells_raw:
        if s["team"] not in keep_clubs:
            stats["spell_dropped_club"] += 1
            continue
        # 0 apps = never played for them (squad numbers, unused youth) — except
        # a brand-new move: signings show 0 until Wikidata catches up (Barcola
        # at Liverpool, Salah at Trabzonspor). Those are checked once the whole
        # career is known, below.
        if s.get("apps") == 0:
            if not s.get("end") and year(s.get("start")) is not None:
                new_moves.append(s)
            stats["spell_zero_apps"] += 1
            continue
        start = year(s.get("start"))
        if start is None:
            stats["spell_no_start"] += 1
            continue
        end = year(s.get("end"))
        if end is not None and end < start:
            end = start
        by_player[s["player"]].append({
            "club": s["team"], "start": start, "end": end,
            "loan": bool(set(s.get("acq", [])) & LOAN), "raw_start": s.get("start") or "",
            "apps": s.get("apps"), "goals": s.get("goals"),
        })

    # A 0-app current spell counts only as the latest move to a club the player
    # hasn't been at — not a stale duplicate of an old loan or an earlier spell.
    for s in new_moves:
        others = by_player.get(s["player"], [])
        start = year(s["start"])
        if others and all(o["club"] != s["team"] and o["start"] <= start for o in others):
            by_player[s["player"]].append({
                "club": s["team"], "start": start, "end": None,
                "loan": bool(set(s.get("acq", [])) & LOAN), "raw_start": s.get("start") or "",
                "apps": None, "goals": None,
            })
            stats["spell_zero_apps"] -= 1
            stats["spell_new_move_kept"] += 1

    # ---- cross-check: Wikidata v Wikipedia infobox v Premier League -------
    cross_check(by_player, players_raw, keep_clubs, stats)
    guard = CareerGuard(keep_clubs, stats, accept_all=args.accept_all)

    # ---- players ----------------------------------------------------------
    managers = {m["name"].removeprefix("Sir ") for m in
                json.loads((SEED / "grid_managers.json").read_text(encoding="utf-8"))["managers"]}
    out_players = []
    used_slugs: dict[str, str] = {}
    used_clubs: set[str] = set()
    # most famous first, so they get the plain slug ("pedro" = the famous Pedro)
    for p in sorted(players_raw, key=lambda p: -p.get("sitelinks", 0)):
        name = clean_name(p.get("name"), p.get("id"))
        spells = by_player.get(p["id"], [])
        # Women's game if recorded female, or if the career was mostly at
        # women's clubs (covers players whose recorded gender isn't female but
        # who played in the women's game). A woman's spell logged against a
        # men's club item is a data slip, and dropped below.
        in_womens = sum(1 for s in spells if keep_clubs[s["club"]]["women"])
        women = p.get("sex") == "f" or (bool(spells) and in_womens * 2 > len(spells))
        # never mix: a men's player's stray women's-team spell (data error) and vice versa
        spells = [s for s in spells if keep_clubs[s["club"]]["women"] == women]
        if not spells:
            stats["spell_wrong_gender"] += len(by_player.get(p["id"], []))
        spells = sorted(spells, key=lambda s: (s["raw_start"], s["loan"]))
        if not name or not spells:
            stats["player_no_career" if name else "player_no_name"] += 1
            continue
        # merge back-to-back spells at the same club (a loan logged inside a
        # permanent spell, or one spell split in two) so a club never shows twice in a row
        career: list[dict] = []
        for s in spells:
            prev = career[-1] if career else None
            if prev and prev["club"] == s["club"]:
                prev["end"] = None if None in (prev["end"], s["end"]) else max(prev["end"], s["end"])
                prev["loan"] = prev["loan"] and s["loan"]
                continue
            career.append(dict(s))
        career = guard.apply(p["id"], career)
        pid = slug(name)
        if pid in used_slugs:
            pid = f"{pid}-{year(p.get('dob')) or p['id'].lower()}"
            if pid in used_slugs:
                pid = f"{slug(name)}-{p['id'].lower()}"
        used_slugs[pid] = p["id"]
        # Famous as managers, not players (Wenger at Strasbourg, Mourinho at
        # Rio Ave): their Wikipedia pages say nothing about their playing
        # days, so an uncapped one counts as little known.
        fame = player_fame(p.get("sitelinks", 0), women)
        if name in managers and p["id"] not in capped:
            fame = min(fame, 2)
        stored = next((code for n in p.get("nationalities", []) if (code := country_code(n, countries))), None)
        nat = capped.get(p["id"]) or stored
        stats["nat_from_caps" if p["id"] in capped else "nat_stored" if stored else "nat_none"] += 1
        aliases = [a for a in p.get("aliases", []) if good_alias(a, name)][:6]
        for fam in p.get("family_names", [])[:1]:
            if fam and fam not in aliases and fam.lower() not in name.lower().split()[-1:]:
                aliases.append(fam)
        used_clubs.update(s["club"] for s in career)
        # League apps + goals per club (Football 501), summed over every spell
        # there — only when every spell has numbers, so a total never undercounts.
        club_stats: dict[str, list[int]] = {}
        for cid in sorted({s["club"] for s in spells}):  # sorted: same file every run
            at = [s for s in spells if s["club"] == cid]
            if all(s["apps"] is not None and s["goals"] is not None for s in at) and sum(s["apps"] for s in at) > 0:
                club_stats[cid] = [sum(s["apps"] for s in at), sum(s["goals"] for s in at)]
        out_players.append({
            "id": pid, "wikidata": p["id"], "name": name, "nat": nat,
            "pos": position_code(p.get("positions", [])), "fame": fame,
            "reach": p.get("sitelinks", 0), **({"g": "w"} if women else {}),
            "aliases": aliases,
            "career": [[s["club"], s["start"], s["end"]] + (["loan"] if s["loan"] else []) for s in career],
            **({"stats": club_stats} if club_stats else {}),
        })

    guard.save()

    # Club fame = how many well-known players played there (Wikipedia coverage
    # alone ranks Kuban Krasnodar above Arsenal). Ranked into 5 bands.
    # Women's clubs are ranked among women's clubs (a far smaller pool).
    weight = {5: 8, 4: 4, 3: 2, 2: 1}
    score: Counter = Counter()
    for p in out_players:
        for cid in {c[0] for c in p["career"]}:
            score[cid] += weight.get(p["fame"], 0)
    band: dict[str, int] = {}
    cuts = {False: (40, 150, 450, 1200), True: (12, 40, 100, 250)}
    for women in (False, True):
        ranked = [cid for cid, _ in score.most_common() if keep_clubs[cid]["women"] == women]
        c5, c4, c3, c2 = cuts[women]
        band.update({cid: 5 if i < c5 else 4 if i < c4 else 3 if i < c3 else 2 if i < c2 else 1
                     for i, cid in enumerate(ranked)})

    out_clubs = []
    for cid in sorted(used_clubs):
        c = keep_clubs[cid]
        country_qid = c.get("country") or ""
        aliases = [a for a in [c["formal"], *c.get("aliases", [])] if good_alias(a, c["name"])
                   # a women's team's nickname must say so ("Arsenal Ladies"), never the men's name
                   and (not c["women"] or WOMEN_LABEL.search(a))][:6]
        out_clubs.append([cid, c["name"], country_code(country_qid, countries), band.get(cid, 1), aliases,
                          c.get("sitelinks", 0), "w" if c["women"] else "m"])

    fame = Counter(p["fame"] for p in out_players)
    print(f"players kept: {len(out_players)} of {len(players_raw)}  fame: {dict(sorted(fame.items()))}"
          f"  women: {sum(1 for p in out_players if p.get('g') == 'w')}")
    print(f"clubs kept: {len(out_clubs)} of {len(clubs_raw)}")
    print("dropped:", dict(stats))
    if args.report:
        return 0

    SEED.mkdir(exist_ok=True)
    note = "GENERATED by normalise.py from Wikidata (CC0). Do not edit by hand — wrong Wikidata spells go in career_corrections.json."
    (SEED / "clubs.json").write_text(json.dumps({"_note": note, "clubs": out_clubs}, ensure_ascii=False, indent=0), encoding="utf-8")
    (SEED / "players.json").write_text(json.dumps({"_note": note, "players": out_players}, ensure_ascii=False, indent=0), encoding="utf-8")
    names = {"ENG": "England", "SCO": "Scotland", "WAL": "Wales", "NIR": "Northern Ireland", "NED": "the Netherlands"}
    for qid, c in countries.items():
        code = country_code(qid, countries)
        if code and c.get("name") and code not in names:
            names[code] = c["name"]
    (SEED / "countries.json").write_text(json.dumps({"_note": note, "countries": names}, ensure_ascii=False, indent=0), encoding="utf-8")
    print("wrote seed/clubs.json, seed/players.json and seed/countries.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
