"""Turns the raw usage events (ev/ in the rooms database, from
lib/core/analytics.dart) into the numbers the dashboard shows
(site/stats/index.html). Run hourly by .github/workflows/analytics.yml.

    python3 scripts/analytics_report.py events.json > stats.json
"""

import collections
import datetime as dt
import json
import sys
from zoneinfo import ZoneInfo

UK = ZoneInfo("Europe/London")
VISIT_GAP_MS = 30 * 60 * 1000
DAY_MS = 24 * 3600 * 1000
PRICE_GBP = 2.99

MODES = {
    "clubConnections": "Club Connections",
    "careerPath": "Career Path",
    "startingXi": "Starting XI Bomb",
    "headsUp": "On Your Head",
    "ticTacToe": "Noughts & Crosses",
    "biddingWar": "Bidding War",
    "pointless": "Under the Radar",
    "checkout501": "Football 501",
    "top10": "Top 10",
    "hatTrick": "Hat-Trick",
    "wildcard": "Wildcard",
}

PAYWALL_FROM = {
    "tournament": "Start tournament (after the free one)",
    "home_tournament": "Locked tournament button",
    "home_solo": "Locked solo button",
    "solo": "Solo",
    "settings": "Settings",
    "rematch": "Rematch",
}


def mode_name(m):
    return MODES.get(m, m or "?")


def kind(p):
    if p.get("solo"):
        return "free solo" if p.get("free") else "solo"
    return "free tournament" if p.get("free") else "tournament"


def day(t):
    return dt.datetime.fromtimestamp(t / 1000, UK).date()


def visit_end_label(ev):
    e, p = ev["e"], ev.get("p") or {}
    if e == "game_start":
        return f"Quit during {mode_name(p.get('mode'))} ({kind(p)})"
    if e == "game_end":
        return f"After finishing a game ({kind(p)})"
    if e == "match_start":
        return f"Just after starting a {kind(p)}"
    if e == "match_end":
        return f"Finished a {kind(p)}"
    if e == "match_abandon":
        return f"Abandoned a match ({p.get('at') or '?'})"
    if e == "paywall":
        return f"Looking at the paywall – {PAYWALL_FROM.get(p.get('from'), p.get('from'))}"
    if e == "paywall_close":
        if p.get("bought"):
            return "Just after buying"
        return f"Closed the paywall – {PAYWALL_FROM.get(p.get('from'), p.get('from'))}"
    if e in ("open", "install"):
        return "Opened the app, did nothing"
    if e == "solo_start":
        return f"Just after starting {kind({'solo': True, 'free': p.get('free')})}"
    if e == "solo_end":
        return f"Finished {kind({'solo': True, 'free': p.get('free')})}"
    if e == "buy_cancel":
        return "Cancelled the purchase"
    if e == "buy_tap":
        return "Tapped buy, then left"
    if e == "room_open":
        return "Opened own-phones QR, then left"
    return e


def pct(a, b):
    return round(100 * a / b, 1) if b else 0


def build(raw, now_ms):
    events = []
    for v in (raw or {}).values():
        if not isinstance(v, dict) or not v.get("i") or not v.get("e") or not isinstance(v.get("t"), (int, float)):
            continue
        if v.get("s") in ("smoke",):
            continue
        events.append(v)
    events.sort(key=lambda v: v["t"])

    by_install = collections.defaultdict(list)
    for v in events:
        by_install[v["i"]].append(v)

    app = {i: evs for i, evs in by_install.items() if evs[0].get("s") != "web"}
    web = {i: evs for i, evs in by_install.items() if evs[0].get("s") == "web"}
    today = day(now_ms)

    def has(evs, name, **want):
        return any(v["e"] == name and all((v.get("p") or {}).get(k) == w for k, w in want.items()) for v in evs)

    # Daily series, last 30 days.
    days = [today - dt.timedelta(days=n) for n in range(29, -1, -1)]
    series = {d.isoformat(): collections.Counter() for d in days}
    active = collections.defaultdict(set)
    for v in events:
        d = day(v["t"]).isoformat()
        if d not in series:
            continue
        web_ev = v.get("s") == "web"
        if not web_ev:
            active[d].add(v["i"])
        c = series[d]
        e = v["e"]
        if e == "install" and not web_ev:
            c["installs"] += 1
        elif e == "bought":
            c["purchases"] += 1
        elif e == "match_start":
            c["tournaments"] += 1
        elif e == "solo_start":
            c["solo"] += 1
        elif e == "guest_join":
            c["joins"] += 1
    daily = [{"day": d, "active": len(active[d]), **{k: series[d][k] for k in ("installs", "purchases", "tournaments", "solo", "joins")}}
             for d in series]

    # Funnel over app installs seen installing (since tracking began).
    installed = [evs for evs in app.values() if evs[0]["e"] == "install" or has(evs, "install")]
    base = installed or list(app.values())
    steps = [
        ("Installed and opened", lambda evs: True),
        ("Started the free tournament", lambda evs: has(evs, "match_start", free=True)),
        ("Finished the free tournament", lambda evs: has(evs, "match_end", free=True)),
        ("Saw the paywall", lambda evs: has(evs, "paywall")),
        ("Tapped buy", lambda evs: has(evs, "buy_tap")),
        ("Bought the full game", lambda evs: has(evs, "bought")),
    ]
    funnel = []
    for label, test in steps:
        n = sum(1 for evs in base if test(evs))
        funnel.append({"step": label, "n": n, "pct": pct(n, len(base))})
    solo_funnel = []
    for label, test in [
        ("Installed and opened", lambda evs: True),
        ("Tried the free solo game", lambda evs: has(evs, "solo_start", free=True)),
        ("Finished it", lambda evs: has(evs, "solo_end", free=True)),
    ]:
        n = sum(1 for evs in base if test(evs))
        solo_funnel.append({"step": label, "n": n, "pct": pct(n, len(base))})

    # Paywall, by what opened it.
    pw = collections.defaultdict(lambda: {"views": 0, "people": set(), "bought": 0})
    for v in events:
        p = v.get("p") or {}
        if v["e"] == "paywall":
            r = pw[p.get("from", "?")]
            r["views"] += 1
            r["people"].add(v["i"])
        elif v["e"] == "paywall_close" and p.get("bought"):
            pw[p.get("from", "?")]["bought"] += 1
    paywall = sorted(
        ({"from": PAYWALL_FROM.get(k, k), "views": r["views"], "people": len(r["people"]), "bought": r["bought"],
          "rate": pct(r["bought"], len(r["people"]))} for k, r in pw.items()),
        key=lambda r: -r["views"])

    # Where visits end (app only): the last thing before 30+ minutes away.
    ends = collections.Counter()
    visits = 0
    for evs in app.values():
        for n, v in enumerate(evs):
            nxt = evs[n + 1] if n + 1 < len(evs) else None
            if nxt is None and now_ms - v["t"] < VISIT_GAP_MS:
                continue  # still playing
            if nxt is None or nxt["t"] - v["t"] >= VISIT_GAP_MS:
                visits += 1
                ends[visit_end_label(v)] += 1
    visit_ends = [{"label": k, "n": c, "pct": pct(c, visits)} for k, c in ends.most_common(15)]

    abandons = collections.Counter()
    for v in events:
        if v["e"] == "match_abandon":
            at = (v.get("p") or {}).get("at") or "?"
            if at.startswith("after "):
                at = "after " + mode_name(at[6:])
            else:
                at = MODES.get(at, at)
            abandons[at] += 1

    # Games.
    g = collections.defaultdict(lambda: collections.Counter())
    for v in events:
        if v["e"] in ("game_start", "game_end"):
            p = v.get("p") or {}
            row = g[p.get("mode", "?")]
            row[v["e"]] += 1
            row[f"{v['e']}:{'solo' if p.get('solo') else 'group'}"] += 1
    games = sorted(
        ({"mode": mode_name(m), "started": c["game_start"], "finished": c["game_end"],
          "completion": pct(c["game_end"], c["game_start"]), "group": c["game_start:group"], "solo": c["game_start:solo"]}
         for m, c in g.items()),
        key=lambda r: -r["started"])

    # Coming back (app installs at least 1 / 7 days old).
    def came_back(evs, after_days):
        first = evs[0]["t"]
        return any(v["t"] - first >= after_days * DAY_MS and v["e"] == "open" for v in evs)

    old1 = [evs for evs in app.values() if now_ms - evs[0]["t"] >= DAY_MS]
    old7 = [evs for evs in app.values() if now_ms - evs[0]["t"] >= 7 * DAY_MS]
    retention = {
        "day1": {"n": sum(came_back(e, 1) for e in old1), "of": len(old1), "pct": pct(sum(came_back(e, 1) for e in old1), len(old1))},
        "day7": {"n": sum(came_back(e, 7) for e in old7), "of": len(old7), "pct": pct(sum(came_back(e, 7) for e in old7), len(old7))},
    }

    starts = [v.get("p") or {} for v in events if v["e"] == "match_start"]
    full_starts = [p for p in starts if not p.get("free")]
    setups = {
        "levels": collections.Counter(p.get("level", "?") for p in starts).most_common(),
        "teams": sorted(collections.Counter(int(p.get("teams", 0)) for p in starts).items()),
        "own_phones_pct": pct(sum(1 for p in starts if p.get("phones")), len(starts)),
        "voice_on_pct": pct(sum(1 for p in starts if p.get("voice")), len(starts)),
        "tournaments": len(starts),
        "full_tournaments": len(full_starts),
        "finished": sum(1 for v in events if v["e"] == "match_end"),
    }

    count = collections.Counter(v["e"] for v in events)
    platforms = collections.Counter(evs[0].get("s", "?") for evs in by_install.values())
    bought = count["bought"]
    app_installs = len(base)
    week_ago = today - dt.timedelta(days=6)
    summary = {
        "app_installs": app_installs,
        "installs_7d": sum(1 for evs in base if day(evs[0]["t"]) >= week_ago),
        "active_today": len(active[today.isoformat()]),
        "active_7d": len({v["i"] for v in events if v.get("s") != "web" and day(v["t"]) >= week_ago}),
        "purchases": bought,
        "restores": count["restored"],
        "conversion_pct": pct(sum(1 for evs in base if has(evs, "bought")), app_installs),
        "revenue_gbp": round(bought * PRICE_GBP, 2),
        "web_people": len(web),
    }
    purchases = {k: count[k] for k in ("paywall", "buy_tap", "buy_cancel", "buy_error", "bought", "restore_tap", "restored")}
    joined = {
        "rooms_opened": count["room_open"],
        "phones_joined": count["guest_join"],
        "via_link": sum(1 for v in events if v["e"] == "guest_join" and (v.get("p") or {}).get("via") == "link"),
        "get_app_taps": sum(1 for v in events if v["e"] == "store_link" and (v.get("p") or {}).get("from") == "joined phone"),
        "web_paywall_store_taps": sum(1 for v in events if v["e"] == "store_link" and (v.get("p") or {}).get("from") == "paywall"),
        "rate_prompts": count["rate_prompt"],
    }

    first = events[0]["t"] if events else now_ms
    return {
        "generated": now_ms,
        "since": first,
        "events": len(events),
        "summary": summary,
        "daily": daily,
        "funnel": funnel,
        "solo_funnel": solo_funnel,
        "paywall": paywall,
        "purchases": purchases,
        "visit_ends": visit_ends,
        "visits": visits,
        "abandons": abandons.most_common(12),
        "games": games,
        "retention": retention,
        "setups": setups,
        "platforms": platforms.most_common(),
        "joined": joined,
    }


if __name__ == "__main__":
    raw = json.load(open(sys.argv[1])) if len(sys.argv) > 1 else json.load(sys.stdin)
    now = int(dt.datetime.now(dt.timezone.utc).timestamp() * 1000)
    json.dump(build(raw, now), sys.stdout, separators=(",", ":"))
