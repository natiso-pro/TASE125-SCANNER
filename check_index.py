#!/usr/bin/env python3
"""בדיקת הרכב מדד ת"א-125 (פעם בחודש, בענן): משווה את רשימת הבורסה ל-tickers.txt ול-data.js.
כותב index_check.json (הדוח שמוצג באפליקציה) ו-tickers_extra.txt (ניירות חדשים שנטענים לנתונים אך ממתינים לאישור).
שימוש:  python check_index.py --need   (קוד 0 = צריך להריץ החודש)   |   python check_index.py   |   --force
"""
import argparse
import json
import os
import sys

from fetch_data import IL, load_data_js, log, now_il, read_tickers  # noqa: F401

URL = "https://market.tase.co.il/he/market_data/index/137/components/index_weight"
JS = """async()=>{const sleep=ms=>new Promise(r=>setTimeout(r,ms)),rows=()=>[...document.querySelectorAll('index-weight tbody tr')],
 total=+((document.body.innerText.match(/סה"כ\\s*(\\d+)\\s*רשומות/)||[])[1]||0);
 const scr=()=>{window.scrollTo(0,document.body.scrollHeight);
  document.querySelectorAll('gridview-lib,index-weight,table').forEach(e=>{let p=e;while(p){if(p.scrollHeight>p.clientHeight+5)p.scrollTop=p.scrollHeight;p=p.parentElement}});
  const b=[...document.querySelectorAll('button,a')].find(x=>/טען עוד|הצג עוד|עוד תוצאות/.test(x.innerText));if(b)b.click()};
 let last=-1,same=0;
 for(let i=0;i<80&&same<6&&!(total&&rows().length>=total);i++){scr();await sleep(700);const n=rows().length;same=n==last?same+1:0;last=n}
 const out=[];rows().forEach(tr=>{const c=[...tr.cells].map(x=>x.innerText.replace(/\\s+/g,' ').trim());
  if(c.length>=5)out.push({name:(tr.cells[0].childNodes[0]||{}).textContent.trim(),sym:c[1],id:c[2],isin:c[3],w:+c[4]})});
 return {total,rows:out}}"""


def month():
    return now_il()[:7]


def load_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except Exception:  # noqa: BLE001
        return None


def compare(tase, tickers, stocks, prev):
    """tase: [{name,isin,id,w}], tickers: [(שם, ISIN)], stocks: data.js stocks, prev: הדוח הקודם או None."""
    T = {r["isin"]: r for r in tase}
    mine = {v: n for n, v in tickers}
    removed = [{"name": n, "isin": i} for i, n in mine.items() if i not in T]
    new = [{"name": r["name"], "isin": i, "w": r["w"]} for i, r in T.items() if i not in mine]
    # ניירות שכבר סומנו "חדשים" בחודש קודם ועדיין במדד נשארים ברשימה (עד אישור באפליקציה)
    kept = [a for a in (prev or {}).get("added", []) if a["isin"] in T and a["isin"] not in {x["isin"] for x in new}]
    added = kept + new
    pend = {a["name"] for a in added}
    nodata = [n for n in (mine[i] for i in mine if i in T) if n not in pend and not (stocks.get(n) or {}).get("rows")]
    last = max([s["rows"][-1][0] for s in stocks.values() if s.get("rows")] or [""])
    stale = []
    if last:
        from datetime import datetime, timedelta
        cut = (datetime.strptime(last, "%Y-%m-%d") - timedelta(days=4)).strftime("%Y-%m-%d")
        stale = [n for n in (mine[i] for i in mine if i in T) if n not in pend and (stocks.get(n) or {}).get("rows") and stocks[n]["rows"][-1][0] < cut]
    return {"total": len(tase), "removed": removed, "added": added, "noData": nodata, "stale": stale,
            "ok": not (removed or added or nodata or stale)}


def read_tase():
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        b = p.chromium.launch()
        pg = b.new_page(locale="he-IL")
        pg.goto(URL, wait_until="networkidle", timeout=90000)
        pg.wait_for_selector("index-weight tbody tr", timeout=60000)
        r = pg.evaluate(JS)
        if r["total"] and len(r["rows"]) < r["total"]:   # גלילה אמיתית בעכבר: במצב headless הגלילה דרך JS לא תמיד מפעילה טעינת שורות
            pg.set_viewport_size({"width": 1400, "height": 700})
            pg.mouse.move(700, 400)
            for _ in range(60):
                pg.mouse.wheel(0, 1500)
                pg.wait_for_timeout(500)
                r = pg.evaluate(JS)
                if len(r["rows"]) >= r["total"]:
                    break
        b.close()
    if not r["total"] or len(r["rows"]) != r["total"]:
        raise RuntimeError(f"נקראו {len(r['rows'])} מתוך {r['total']}")
    return r["rows"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=".")
    ap.add_argument("--need", action="store_true")
    ap.add_argument("--force", action="store_true")
    a = ap.parse_args()
    out_p = os.path.join(a.dir, "index_check.json")
    prev = load_json(out_p)
    due = a.force or not prev or prev.get("month") != month()
    if a.need:
        sys.exit(0 if due else 1)
    if not due:
        return
    base = prev or {}
    try:
        tase = read_tase()
        tickers = read_tickers(os.path.join(a.dir, "tickers.txt"))
        extra_p = os.path.join(a.dir, "tickers_extra.txt")
        if os.path.exists(extra_p):
            tickers += read_tickers(extra_p)
        res = compare(tase, tickers, load_data_js(os.path.join(a.dir, "data.js")).get("stocks", {}), prev)
        res.update({"month": month(), "checked": now_il(), "err": None})
        with open(extra_p, "w", encoding="utf-8") as f:   # ניירות חדשים נטענים לנתונים; האפליקציה לא מכניסה אותם להמלצות עד אישור
            f.write("# נוצר אוטומטית ע\"י check_index.py\n")
            for x in res["added"]:
                f.write(f"{x['name']} = {x['isin']}\n")
        log(f"הרכב: {res['total']} בבורסה, יצאו {len(res['removed'])}, נכנסו {len(res['added'])}, בלי נתונים {len(res['noData'])}, ישנים {len(res['stale'])}")
    except Exception as e:  # noqa: BLE001
        log(f"בדיקת הרכב נכשלה: {str(e)[:150]}")
        res = dict(base, err=str(e)[:150], checked=now_il())   # month נשאר כמו קודם, ולכן ינסה שוב בריצה הבאה
        res.setdefault("month", "")
    with open(out_p, "w", encoding="utf-8") as f:
        json.dump(res, f, ensure_ascii=False)


if __name__ == "__main__":
    main()
