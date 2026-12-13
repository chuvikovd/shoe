#!/usr/bin/env python3
"""Show GitHub release downloads, Sparkle appcast checks, and repo traffic for Shoe."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import json
import os
import subprocess
import sys

REPO = os.environ.get("REPO", "gobijan/shoe")
TAP = os.environ.get("TAP", "gobijan/homebrew-tap")


def gh_json(endpoint, paginate=False):
    cmd = ["gh", "api"]
    if paginate:
        cmd.append("--paginate")
    cmd.append(endpoint)
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        return None
    if paginate:
        # `gh api --paginate` concatenates JSON arrays across pages
        dec = json.JSONDecoder()
        s = proc.stdout.strip()
        items = []
        idx = 0
        while idx < len(s):
            while idx < len(s) and s[idx].isspace():
                idx += 1
            if idx >= len(s):
                break
            obj, idx = dec.raw_decode(s, idx)
            if isinstance(obj, list):
                items.extend(obj)
            else:
                items.append(obj)
        return items
    return json.loads(proc.stdout)


def parse_iso(ts):
    return datetime.fromisoformat(ts.replace("Z", "+00:00"))


def fmt_duration(seconds):
    if seconds < 3600:
        return f"{max(1, int(round(seconds / 60)))}m"
    if seconds < 86400:
        return f"{seconds / 3600:.1f}h"
    return f"{seconds / 86400:.1f}d"


def main():
    ap = argparse.ArgumentParser(description="Show Shoe release & GitHub traffic stats.")
    ap.add_argument("--all", action="store_true", help="Show all releases instead of the latest 12")
    ap.add_argument("--json", action="store_true", help="Output raw summary as JSON")
    args = ap.parse_args()

    color = sys.stdout.isatty() and not os.environ.get("NO_COLOR")
    B = "\033[1m" if color else ""
    D = "\033[2m" if color else ""
    C = "\033[36m" if color else ""
    G = "\033[32m" if color else ""
    R = "\033[0m" if color else ""

    endpoints = {
        "repo": (f"repos/{REPO}", False),
        "views": (f"repos/{REPO}/traffic/views", False),
        "clones": (f"repos/{REPO}/traffic/clones", False),
        "referrers": (f"repos/{REPO}/traffic/popular/referrers", False),
        "tap_clones": (f"repos/{TAP}/traffic/clones", False),
        "releases": (f"repos/{REPO}/releases?per_page=100", True),
    }

    with ThreadPoolExecutor(max_workers=len(endpoints)) as pool:
        futs = {k: pool.submit(gh_json, ep, pag) for k, (ep, pag) in endpoints.items()}
        data = {k: f.result() for k, f in futs.items()}

    if data["repo"] is None or data["releases"] is None:
        print("stats.py: gh api failed (is `gh` installed and signed in?)", file=sys.stderr)
        return 1

    now = datetime.now(timezone.utc)
    raw_rels = [r for r in data["releases"] if not r.get("draft") and r.get("published_at")]
    raw_rels.sort(key=lambda r: parse_iso(r["published_at"]), reverse=True)

    releases = []
    for i, r in enumerate(raw_rels):
        pub = parse_iso(r["published_at"])
        until = parse_iso(raw_rels[i - 1]["published_at"]) if i > 0 else now
        span_sec = max(0.0, (until - pub).total_seconds())
        assets = r.get("assets", [])
        zips = sum(a["download_count"] for a in assets if a["name"].endswith(".zip"))
        appcast = sum(a["download_count"] for a in assets if a["name"] == "appcast.xml")
        rate = (appcast / (span_sec / 86400.0)) if span_sec >= 43200 else None
        releases.append({
            "tag": r["tag_name"],
            "published_at": r["published_at"],
            "date": pub.strftime("%Y-%m-%d"),
            "span_sec": span_sec,
            "is_latest": i == 0,
            "zips": zips,
            "appcast": appcast,
            "appcast_per_day": round(rate, 1) if rate is not None else None,
        })

    total_zips_all = sum(r["zips"] for r in releases)
    total_zips_v1 = sum(r["zips"] for r in releases if r["tag"].startswith("v1."))
    total_appcast = sum(r["appcast"] for r in releases)

    # Estimate daily active Sparkle checks from recent releases that stayed latest >= 1 day
    stable = [r for r in releases if r["span_sec"] >= 86400][:5]
    est_daily = (
        sum(r["appcast"] for r in stable) / (sum(r["span_sec"] for r in stable) / 86400.0)
        if stable else None
    )

    repo = data["repo"]
    views = data["views"] or {}
    clones = data["clones"] or {}
    tap_clones = data["tap_clones"] or {}
    referrers = data["referrers"] or []

    if args.json:
        out = {
            "repo": REPO,
            "stars": repo.get("stargazers_count", 0),
            "forks": repo.get("forks_count", 0),
            "open_issues": repo.get("open_issues_count", 0),
            "views_14d": {"count": views.get("count", 0), "uniques": views.get("uniques", 0)},
            "clones_14d": {"count": clones.get("count", 0), "uniques": clones.get("uniques", 0)},
            "tap_clones_14d": {"count": tap_clones.get("count", 0), "uniques": tap_clones.get("uniques", 0)},
            "referrers_14d": referrers,
            "totals": {
                "zips_all": total_zips_all,
                "zips_v1": total_zips_v1,
                "appcast_all": total_appcast,
                "est_appcast_per_day": round(est_daily, 1) if est_daily is not None else None,
            },
            "releases": releases if args.all else releases[:12],
        }
        print(json.dumps(out, indent=2))
        return 0

    stars = repo.get("stargazers_count", 0)
    forks = repo.get("forks_count", 0)
    issues = repo.get("open_issues_count", 0)

    print(f"\n{B}Shoe Stats{R}  {D}({REPO}){R}\n")
    print(f"  {B}GitHub{R}")
    print(f"    Stars / Forks / Issues  {G}{stars}{R} / {forks} / {issues}  "
          f"{D}(homebrew-cask: {stars}/75 std, {stars}/225 self){R}")
    print(f"    Views (14d)             {views.get('count', 0)}  {D}({views.get('uniques', 0)} unique){R}")
    print(f"    Clones (14d)            {clones.get('count', 0)}  {D}({clones.get('uniques', 0)} unique){R}")
    if tap_clones:
        print(f"    Homebrew tap (14d)      {tap_clones.get('count', 0)} clones  "
              f"{D}({tap_clones.get('uniques', 0)} unique){R}")

    if referrers:
        top = ", ".join(f"{r['referrer']} ({r['uniques']})" for r in referrers[:5])
        print(f"    Referrers (14d)         {D}{top}{R}")

    print(f"\n  {B}Downloads & Sparkle{R}")
    print(f"    ZIP downloads           {G}{total_zips_v1}{R} since v1.0.0  {D}({total_zips_all} all-time){R}")
    if est_daily is not None:
        print(f"    Sparkle checks/day      {C}~{est_daily:.1f}/day{R}  "
              f"{D}(avg over last {len(stable)} releases >= 1d; includes bots){R}")

    shown = releases if args.all else releases[:12]
    print(f"\n  {B}Releases{R} {D}({len(shown)} of {len(releases)}){R}")
    print(f"    {D}{'Tag':<18} {'Date':<12} {'Latest for':>10} {'ZIPs':>7} {'Appcast':>9} {'App/day':>9}{R}")
    for r in shown:
        span = fmt_duration(r["span_sec"]) + ("*" if r["is_latest"] else "")
        rate = f"{r['appcast_per_day']:.1f}" if r["appcast_per_day"] is not None else "—"
        tag = f"{C}{r['tag']:<18}{R}" if r["is_latest"] else f"{r['tag']:<18}"
        print(f"    {tag} {r['date']:<12} {span:>10} {r['zips']:>7} {r['appcast']:>9} {rate:>9}")

    if not args.all and len(releases) > len(shown):
        print(f"\n  {D}Run `make stats ARGS=--all` for all {len(releases)} releases (or `ARGS=--json`).{R}")
    print()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
