#!/usr/bin/env python3
"""Capture ESPN's live scoreboard and news JSON, one file per league.

Writes <league>.json, news-<league>.json and summary.txt into the output
directory. The summary is meant to be diffable: a league that starts failing,
or a payload that suddenly doubles, should be obvious without reading the JSON.

Usage: capture.py [OUTDIR]      (default: ./capture-out)
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request

BASE = "https://site.api.espn.com/apis/site/v2/sports"

# Do NOT send an iOS 6 mobile Safari user agent. Measured 2026-12-05:
#   mobile UA only -> 403,  no UA -> 200,  desktop UA -> 200
# ESPN's edge blocks that UA string. The tweak uses a desktop UA for the same
# reason ug-revived does (kUserAgent there is a Mac Safari string).
UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
      "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15")

# name -> (sport path, league path)
LEAGUES = {
    "nfl":    ("football", "nfl"),
    "ncaaf":  ("football", "college-football"),
    "nba":    ("basketball", "nba"),
    "ncaam":  ("basketball", "mens-college-basketball"),
    "mlb":    ("baseball", "mlb"),
    "nhl":    ("hockey", "nhl"),
    "epl":    ("soccer", "eng.1"),
    "mls":    ("soccer", "usa.1"),
    "laliga": ("soccer", "esp.1"),
}

# Accept is required on some leagues: football/nfl/scoreboard is 403 without it.
HEADERS = {"Accept": "application/json", "User-Agent": UA}

RETRY_STATUS = {403, 429, 500, 502, 503, 504}


def get(url):
    """GET with backoff. ESPN 403s intermittently on bursts, so a single 403
    is not a dead route; only a 403 that survives three tries is reported."""
    last = None
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=20) as r:
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            last = e
            if e.code not in RETRY_STATUS:
                raise
            time.sleep(0.8 * (attempt + 1))
        except Exception as e:
            last = e
            time.sleep(0.8 * (attempt + 1))
    if isinstance(last, urllib.error.HTTPError):
        raise last
    raise last


def summarize(name, st, body):
    line = f"{name:<8} http={st:<4} bytes={len(body):>7}"
    try:
        d = json.loads(body)
    except ValueError:
        return line + "  PARSE-FAIL", None
    ev = d.get("events")
    if ev is not None:
        states = {}
        for e in ev:
            s = (((e.get("status") or {}).get("type") or {}).get("state")) or "?"
            states[s] = states.get(s, 0) + 1
        comp = sum(len(e.get("competitions") or []) for e in ev)
        line += f"  events={len(ev):<3} competitions={comp:<3} states={states}"
        return line, d
    art = d.get("articles")
    if art is not None:
        line += f"  articles={len(art)}"
        return line, d
    return line + "  (no events/articles)", d


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "capture-out"
    os.makedirs(out, exist_ok=True)
    summary = []
    failed = False

    for name, (sport, league) in LEAGUES.items():
        for kind, path in (("", "scoreboard"), ("news-", "news")):
            fname = f"{kind}{name}.json"
            url = f"{BASE}/{sport}/{league}/{path}"
            try:
                st, body = get(url)
            except urllib.error.HTTPError as e:
                failed = True
                summary.append(f"{kind + name:<8} http={e.code:<4} bytes=0  HTTP-ERROR")
                continue
            except Exception as e:  # network, DNS, timeout
                failed = True
                summary.append(f"{kind + name:<8} FAILED  {e}")
                continue
            with open(os.path.join(out, fname), "wb") as fh:
                fh.write(body)
            line, _ = summarize(kind + name, st, body)
            summary.append(line)
            if st != 200:
                failed = True
            time.sleep(0.25)  # pace the burst; ESPN throttles rapid sequences

    with open(os.path.join(out, "summary.txt"), "w") as fh:
        fh.write("\n".join(summary) + "\n")
    print("\n".join(summary))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
