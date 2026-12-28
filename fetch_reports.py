#!/usr/bin/env python3
"""תמצית דוח כספי אחרון לכל מניה (פעם בשבוע, בענן), מדף החברה במאיה. בלי AI: חישוב שינויים ומרווחים ותבנית טקסט קבועה.
כותב reports_summary.json (fetch_data.py מטמיע אותו ב-data.js תחת rep). שימוש:  --need (קוד 0 = להריץ)  |  ללא דגלים  |  --force
"""
import argparse
import asyncio
import json
import os
import re
import sys

from fetch_data import now_il, log, read_tickers  # noqa: F401

BASE = "https://maya.tase.co.il"
TASE = "https://market.tase.co.il"
LAB = {"rev": ["סה\"כ הכנסות", "הכנסות", "הכנסות ריבית, נטו"], "gp": ["רווח גולמי"], "op": ["רווח תפעולי"], "net": ["רווח נקי", "רווח נקי מיוחס לבעלי המניות"], "eps": ["רווח נקי בסיסי למניה"],
       "eqr": ["הון למאזן"], "roe": ["תשואה להון"]}


def week():
    from datetime import datetime
    y, w, _ = datetime.strptime(now_il()[:10], "%Y-%m-%d").isocalendar()
    return f"{y}-W{w:02d}"


def num(s):
    s = s.replace(",", "").replace("%", "").strip()
    try:
        return float(s)
    except ValueError:
        return None


def parse(text):
    """מחזיר {unit, cols, m: {מפתח: [ערכים לפי עמודות]}, next} או None אם אין טבלת נתונים עיקריים."""
    text = text.replace("״", '"')
    mk = re.search(r"דוחות כספיים\s*-\s*נתונים עיקריים\s*(?:\(([^)]+)\))?", text)
    if not mk:
        return None
    unit, cols, m, nxt = mk.group(1) or "", None, {}, None
    for line in text[:mk.start()].splitlines():   # מועדים ותשלומים קרובים נמצאים לפני טבלת הנתונים
        cells = [c.strip() for c in re.split(r"\t|\|", line) if c.strip()]
        if nxt is None and len(cells) > 1 and "פרסום דוחות" in cells and re.match(r"\d\d/\d\d/\d{4}", cells[0]):
            nxt = cells[0] + (f" ({cells[-1]})" if len(cells) > 4 and not re.match(r"\d", cells[-1]) else "")
    for line in text[mk.end():].splitlines():
        cells = [c.strip() for c in re.split(r"\t|\|", line) if c.strip()]
        if len(cells) < 2:
            continue
        if cells[0] == "שם" and cols is None:
            cols = cells[1:]
            continue
        for k, names in LAB.items():
            if cells[0] in names and k not in m:
                m[k] = [num(c) for c in cells[1:]]
    if not cols or not (m.get("rev") or m.get("net") or m.get("op")):
        return None
    return {"unit": unit, "cols": cols, "m": m, "next": nxt}


def money(v, unit):
    if unit.startswith("אלפי "):
        return f"{v / 1000:,.0f} מיליון {unit[5:]}"
    return f"{v:,.0f} {unit}".strip()


def cmp(label, c, p, unit):
    if c is None or p is None:
        return None
    a, b = money(c, unit), money(p, unit)
    if p > 0 and c >= 0:
        return f"{label}: {a} מול {b} ({(c / p - 1) * 100:+.1f}%)"
    if p > 0 and c < 0:
        return f"{label}: מעבר מרווח להפסד ({a} מול {b})"
    if p <= 0 and c > 0:
        return f"{label}: מעבר מהפסד לרווח ({a} מול {b})"
    return f"{label}: {a} מול {b}"


def summarize(P):
    """שורות תמצית מתוך הפלט של parse; ערכים בעמודה 0 = תקופה אחרונה, 1 = אותה תקופה אשתקד."""
    m, u = P["m"], P["unit"]
    g = lambda k, i: (m.get(k) or [None] * 3)[i] if len(m.get(k) or []) > i else None  # noqa: E731
    L = [cmp("הכנסות", g("rev", 0), g("rev", 1), u), cmp("רווח תפעולי", g("op", 0), g("op", 1), u), cmp("רווח נקי", g("net", 0), g("net", 1), u)]
    if g("eps", 0) is not None and g("eps", 1) is not None:
        L.append(f"רווח למניה: {g('eps', 0):.2f} מול {g('eps', 1):.2f}")
    r0, r1 = g("rev", 0), g("rev", 1)
    mg = [f"{lab} {g(k, 0) / r0 * 100:.1f}% (אשתקד {g(k, 1) / r1 * 100:.1f}%)" for k, lab in (("gp", "מרווח גולמי"), ("op", "מרווח תפעולי"))
          if r0 and r1 and g(k, 0) is not None and g(k, 1) is not None]
    if mg:
        L.append(", ".join(mg))
    if g("eqr", 0) is not None or g("roe", 0) is not None:
        L.append("מבנה: " + ", ".join(x for x in (f"הון למאזן {g('eqr', 0):.1f}%" if g("eqr", 0) is not None else "", f"תשואה להון {g('roe', 0):.1f}%" if g("roe", 0) is not None else "") if x))
    c = P["cols"]
    return {"period": f"{c[0]} מול {c[1]}" if len(c) > 1 else c[0], "lines": [x for x in L if x], "next": P["next"]}


async def read_all(targets, base, tase, known, conc=3):
    """targets: [(שם, מספר ני"ע)]. מספר החברה במאיה נלקח מדף הנייר בבורסה (לא ניתן לחשב אותו מהמספר), ונשמר ב-known.
    מחזיר [(שם, מספר חברה, כותרת, טקסט, שגיאה)]. הדף מאומת: חייב להכיל את מספר הנייר, אחרת זו חברה אחרת."""
    from playwright.async_api import async_playwright
    async with async_playwright() as p:
        b = await p.chromium.launch()
        sem = asyncio.Semaphore(conc)

        async def attempt(name, sid):
            pg = await b.new_page(locale="he-IL")
            try:
                cid = known.get(name)
                if not cid:
                    await pg.goto(f"{tase}/he/market_data/security/{sid}/major_data", wait_until="domcontentloaded", timeout=60000)
                    await pg.wait_for_selector('a[href*="securityId="]', state="attached", timeout=20000)
                    cid = int(re.search(r"companies/(\d+)\?securityId=", await pg.content()).group(1))
                await pg.goto(f"{base}/he/companies/{cid}", wait_until="domcontentloaded", timeout=60000)
                await pg.wait_for_function("document.body.innerText.includes('נתונים עיקריים')", timeout=20000)
                text = await pg.inner_text("body")
                if str(sid) not in text:
                    return name, cid, "", "", "חברה לא תואמת (מספר הנייר לא מופיע בדף)"
                return name, cid, await pg.title(), text, None
            except Exception as e:  # noqa: BLE001
                return name, known.get(name), "", "", str(e)[:80]
            finally:
                await pg.close()

        async def one(name, sid):
            async with sem:
                r = await attempt(name, sid)
                if r[4] and "לא תואמת" not in r[4]:
                    r = await attempt(name, sid)   # ניסיון חוזר אחד (עומס זמני)
                return r
        res = await asyncio.gather(*[one(n, c) for n, c in targets])
        await b.close()
    return res


def targets_from(tickers):
    """(שם, מספר ני"ע). מספר ני"ע ב-ISIN ישראלי: IL + 9 ספרות + ספרת ביקורת."""
    t, skip = [], []
    for n, v in tickers:
        if re.fullmatch(r"IL\d{10}", v):
            t.append((n, int(v[2:11])))
        else:
            skip.append(n)
    return t, skip


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=".")
    ap.add_argument("--base", default=BASE)
    ap.add_argument("--tase", default=TASE)
    ap.add_argument("--need", action="store_true")
    ap.add_argument("--force", action="store_true")
    a = ap.parse_args()
    out_p = os.path.join(a.dir, "reports_summary.json")
    try:
        with open(out_p, encoding="utf-8") as f:
            prev = json.load(f)
    except Exception:  # noqa: BLE001
        prev = None
    due = a.force or not prev or prev.get("v") != 2 or prev.get("week") != week()
    if a.need:
        sys.exit(0 if due else 1)
    if not due:
        return
    tk = read_tickers(os.path.join(a.dir, "tickers.txt"))
    ex = os.path.join(a.dir, "tickers_extra.txt")
    if os.path.exists(ex):
        have = {v for _, v in tk}
        tk += [t for t in read_tickers(ex) if t[1] not in have]
    targets, skip = targets_from(tk)
    if prev and prev.get("v") != 2:   # גרסה ישנה (מיפוי חברות שגוי): לא סומכים עליה
        prev = dict(prev, items={}, map={})
    old, known = (prev or {}).get("items", {}), dict((prev or {}).get("map", {}))
    items, failed, errs = {}, [], {}
    for name, cid, title, text, err in asyncio.run(read_all(targets, a.base, a.tase, known)):
        if cid and not err:
            known[name] = cid
        P = parse(text) if text else None
        if not P:
            failed.append(name)
            errs[name] = err or "אין טבלת נתונים עיקריים"
            if name in old:
                items[name] = old[name]   # נשארת התמצית הקודמת
            continue
        items[name] = dict(summarize(P), co=re.sub(r"^פרטי החברה - |\s*\|.*$", "", title).strip())
    log(f"תמציות דוחות: {len(items)} מתוך {len(targets)}, נכשלו {len(failed)}, בלי מאיה (זרות) {len(skip)}")
    if targets and len(failed) > 0.8 * len(targets):
        log("רוב הקריאות נכשלו (כנראה חסימה): הקובץ הקודם נשאר")
        return
    with open(out_p, "w", encoding="utf-8") as f:
        json.dump({"v": 2, "week": week(), "updated": now_il(), "items": items, "failed": failed, "errs": errs, "skipped": skip, "map": known}, f, ensure_ascii=False)


if __name__ == "__main__":
    main()
