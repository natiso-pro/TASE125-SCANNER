#!/usr/bin/env python3
"""
איסוף נרות של 30 דקות (בסיס ל-Market Profile): קובץ לכל מניה, intraday/<סימול>.tsv
שורה:  זמן תחילת הנר (UTC, yyyy-MM-ddTHH:mmZ) <TAB> פתיחה <TAB> גבוה <TAB> נמוך <TAB> סגירה <TAB> נפח

- Yahoo נותן נרות 15 דקות עד כ-58 ימים אחורה; מצרפים אותם לנרות 30 דקות
  (בקשה ישירה ל-30 דקות עלולה להחזיר נרות של שעה).
- מניות חדשות: כל ה-58 ימים. קיימות: משלימים מהנר האחרון פחות יום.
- ב-GitHub Actions הקבצים הקודמים נטענים מהאתר המפורסם (SITE_URL), כי ה-repo לא שומר אותם.
- מחירי תל אביב מגיעים באגורות (ILA) ומומרים לשקלים.
שימוש:  python fetch_intraday.py [--dir PATH] [--max-new N]
"""
import argparse
import os
import re
import sys
import time
from datetime import datetime, timedelta, timezone

import requests
import yfinance as yf

from fetch_data import load_data_js, retry

MAX_DAYS = 58
BATCH = 20
MAX_FAIL_RATIO = 0.5


def log(*a):
    print(*a, flush=True)


def bars_path(base, sym):
    return os.path.join(base, "intraday", re.sub(r"[^A-Za-z0-9.\-]", "_", sym) + ".tsv")


def read_bars(path):
    bars = {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            for ln in f:
                p = ln.rstrip("\n").split("\t")
                if len(p) == 6:
                    bars[p[0]] = p[1:]
    return bars


def write_bars(path, bars):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="") as f:
        for k in sorted(bars):
            f.write(k + "\t" + "\t".join(bars[k]) + "\n")
    os.replace(tmp, path)


def fetch_previous(site, path):
    """אם אין קובץ מקומי: מנסה להוריד את הקודם מהאתר המפורסם."""
    if os.path.exists(path) or not site:
        return os.path.exists(path)
    url = site.rstrip("/") + "/intraday/" + os.path.basename(path)
    try:
        r = requests.get(url, timeout=30)
        if r.status_code == 200 and r.text.strip():
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(r.text)
            return True
    except Exception:  # noqa: BLE001
        pass
    return False


def num(x):
    s = ("%.4f" % x).rstrip("0").rstrip(".")
    return s or "0"


def to_30m(df, factor):
    """נרות 15 דקות (DataFrame) -> {מפתח-זמן-UTC: [o,h,l,c,v]} בנרות 30 דקות."""
    if df is None or len(df) == 0:
        return {}
    d = df.dropna(subset=["Open", "High", "Low", "Close"]).copy()
    if len(d) == 0:
        return {}
    d.index = d.index.tz_localize("UTC") if d.index.tz is None else d.index.tz_convert("UTC")
    g = d.resample("30min", label="left", closed="left").agg(
        {"Open": "first", "High": "max", "Low": "min", "Close": "last", "Volume": "sum"}
    ).dropna(subset=["Close"])
    out = {}
    for idx, r in g.iterrows():
        out[idx.strftime("%Y-%m-%dT%H:%MZ")] = [
            num(r["Open"] / factor), num(r["High"] / factor), num(r["Low"] / factor),
            num(r["Close"] / factor), str(int(r["Volume"] or 0)),
        ]
    return out


def fetch_15m(symbols, start):
    import pandas as pd
    out = {}
    df = retry(lambda: yf.download(
        symbols, start=start, interval="15m", auto_adjust=False, actions=False,
        group_by="ticker", progress=False, threads=False, timeout=40, prepost=False))
    if df is None or len(df) == 0:
        return out
    if not isinstance(df.columns, pd.MultiIndex):
        out[symbols[0]] = df
        return out
    top = set(df.columns.get_level_values(0))
    for s in symbols:
        if s in top:
            d = df[s].dropna(subset=["Close"])
            if len(d):
                out[s] = d
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=".")
    ap.add_argument("--max-new", type=int, default=100000)
    args = ap.parse_args()
    base = args.dir
    site = os.environ.get("SITE_URL", "")
    stocks = load_data_js(os.path.join(base, "data.js")).get("stocks", {})
    syms, seen = [], set()
    for name, st in stocks.items():
        if st.get("sym") and st["sym"] not in seen:
            seen.add(st["sym"])
            syms.append((name, st["sym"]))
    if not syms:
        log("אין מניות ב-data.js (יש להריץ קודם את fetch_data.py)")
        sys.exit(1)

    now = datetime.now(timezone.utc)
    floor = now - timedelta(days=MAX_DAYS)
    state, new_syms = {}, []
    for name, sym in syms:
        path = bars_path(base, sym)
        fetch_previous(site, path)
        bars = read_bars(path)
        state[sym] = (name, path, bars)
        if not bars:
            new_syms.append(sym)
    new_syms = new_syms[:args.max_new]
    old_syms = [s for _, s in syms if state[s][2]]

    plan = []
    if new_syms:
        plan.append((new_syms, floor))
    if old_syms:
        last = min(max(state[s][2]) for s in old_syms)
        start = datetime.strptime(last, "%Y-%m-%dT%H:%MZ").replace(tzinfo=timezone.utc) - timedelta(days=1)
        plan.append((old_syms, max(start, floor)))

    ok, failed, added = 0, [], 0
    for group, start in plan:
        for i in range(0, len(group), BATCH):
            chunk = group[i:i + BATCH]
            log(f"מושך נרות 15 דקות מ-{start.strftime('%Y-%m-%d')} עבור {len(chunk)} מניות…")
            try:
                got = fetch_15m(chunk, start.strftime("%Y-%m-%d"))
            except Exception as e:  # noqa: BLE001
                log(f"  כשל בקבוצה: {str(e)[:100]}")
                failed += chunk
                continue
            for sym in chunk:
                name, path, bars = state[sym]
                df = got.get(sym)
                if df is None:
                    failed.append(sym)
                    continue
                before = len(bars)
                bars.update(to_30m(df, 100.0 if sym.endswith(".TA") else 1.0))
                write_bars(path, bars)
                added += len(bars) - before
                ok += 1
            time.sleep(1.0)

    with open(os.path.join(base, "intraday_report.txt"), "w", encoding="utf-8") as f:
        f.write(f"עודכן: {now.strftime('%Y-%m-%dT%H:%MZ')}  (מניה | סימול | נרות 30 דקות | מ- | עד)\n")
        for name, sym in syms:
            b = state[sym][2]
            if b:
                f.write(f"{name} | {sym} | {len(b)} | {min(b)} | {max(b)}\n")
    log(f"נרות 30 דקות: עודכנו {ok} מניות, נוספו {added} נרות, נכשלו {len(failed)}")
    if plan and len(failed) > MAX_FAIL_RATIO * (len(new_syms) + len(old_syms)):
        log("שגיאה: רוב המניות נכשלו (כנראה חסימה של Yahoo). הקבצים הקודמים נשארים.")
        sys.exit(1)


if __name__ == "__main__":
    main()
