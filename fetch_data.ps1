# fetch_data.ps1 - מושך נתוני מניות מ-Yahoo Finance וכותב אותם ל-data.js
# אפשר להוסיף/להסיר מניות ברשימה: 'שם בעברית' = 'סימול.TA'
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$inv = [Globalization.CultureInfo]::InvariantCulture
$ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'

$tickers = [ordered]@{
  'טבע'='TEVA.TA'; 'נייס'='NICE.TA'; 'בנק לאומי'='LUMI.TA'; 'בנק הפועלים'='POLI.TA'
  'דיסקונט'='DSCT.TA'; 'מזרחי טפחות'='MZTF.TA'; 'הבינלאומי'='FIBI.TA'; 'אלביט מערכות'='ESLT.TA'
  'איי.סי.אל'='ICL.TA'; 'בזק'='BEZQ.TA'; 'שטראוס'='STRS.TA'; 'עזריאלי'='AZRG.TA'
  'פוקס'='FOX.TA'; 'אמות'='AMOT.TA'; 'דלק קבוצה'='DLEKG.TA'; 'שיכון ובינוי'='SKBN.TA'
  'נובה'='NVMI.TA'; 'אנלייט'='ENLT.TA'; 'הראל'='HARL.TA'; 'הפניקס'='PHOE.TA'
  'מגדל ביטוח'='MGDL.TA'; 'כלל ביטוח'='CLIS.TA'; 'אופקו'='OPCE.TA'; 'אלקטרה'='ELTR.TA'
}

$utf8nb = New-Object Text.UTF8Encoding $false

# רשימת המניות נטענת מ-tickers.txt אם הוא קיים (אחרת נשארת הרשימה המובנית שלמעלה).
# ערך יכול להיות סימול Yahoo (TEVA.TA) או ISIN (אז הסימול נמצא אוטומטית ונשמר ב-symbols.tsv).
$tf = Join-Path $PSScriptRoot 'tickers.txt'
if (Test-Path $tf) {
  $t2 = [ordered]@{}
  foreach ($ln in [IO.File]::ReadAllLines($tf, $utf8nb)) {
    $l = ($ln -replace '\s+#.*$', '').Trim(); if (-not $l -or $l.StartsWith('#')) { continue }
    $p = $l.Split('=', 2)
    if ($p.Count -eq 2) { $n = $p[0].Trim(); $sy = $p[1].Trim() } else { $sy = $l; $n = ($l -replace '\.TA$', '') }
    if ($sy -match '^[A-Z]{2}[A-Z0-9]{9}\d$') { $sy = 'ISIN:' + $sy } elseif ($sy -notmatch '\.TA$') { $sy = $sy + '.TA' }
    if ($n -and -not $t2.Contains($n)) { $t2[$n] = $sy }
  }
  if ($t2.Count -gt 0) { $tickers = $t2 }
}
# רמזי סימול לחברות מוכרות, לשימוש רק אם החיפוש לפי ISIN ב-Yahoo נכשל
$legacyHints = @{
  'IL0006290147' = 'TEVA.TA'   # טבע
  'IL0002730112' = 'NICE.TA'   # נייס
  'IL0006046119' = 'LUMI.TA'   # לאומי
  'IL0006625771' = 'POLI.TA'   # פועלים
  'IL0006912120' = 'DSCT.TA'   # דיסקונט א
  'IL0006954379' = 'MZTF.TA'   # מזרחי טפחות
  'IL0007630119' = 'FIBI.TA'   # פיבי
  'IL0010811243' = 'ESLT.TA'   # אלביט מערכות
  'IL0002810146' = 'ICL.TA'   # איי.סי.אל
  'IL0002300114' = 'BEZQ.TA'   # בזק
  'IL0007460160' = 'STRS.TA'   # שטראוס
  'IL0011194789' = 'AZRG.TA'   # עזריאלי קבוצה
  'IL0010870223' = 'FOX.TA'   # פוקס
  'IL0010972789' = 'AMOT.TA'   # אמות
  'IL0010841281' = 'DLEKG.TA'   # דלק קבוצה
  'IL0010819428' = 'SKBN.TA'   # שיכון ובינוי
  'IL0010845571' = 'NVMI.TA'   # נובה
  'IL0007200111' = 'ENLT.TA'   # אנלייט אנרגיה
  'IL0005850180' = 'HARL.TA'   # הראל השקעות
  'IL0010811656' = 'MGDL.TA'   # מגדל ביטוח
  'IL0002240146' = 'CLIS.TA'   # כלל עסקי ביטוח
  'IL0011415713' = 'OPCE.TA'   # או פי סי אנרגיה
  'IL0007390375' = 'ELTR.TA'   # אלקטרה
  'IL0010823792' = 'TSEM.TA'   # טאואר
  'IL0010952641' = 'CAMT.TA'   # קמטק
  'IL0010834849' = 'PTNR.TA'   # פרטנר
  'IL0011015349' = 'CEL.TA'   # סלקום
  'IL0003230146' = 'MLSR.TA'   # מליסרון
  'IL0010972607' = 'BIG.TA'   # ביג
}
$script:H = $null; $script:FIN = $null; $script:fullAt = $null; $script:fx = $null; $script:LQ = @{}; $script:lastFlush = [datetime]::MinValue

# ---- אחסון מצטבר: history.tsv (מחירים), fin.tsv (דוחות ומכפיל), data.js (נגזר ממנו עבור האפליקציה) ----
function Load-History {
  $h = [ordered]@{}
  $f = Join-Path $PSScriptRoot 'history.tsv'
  if (Test-Path $f) {
    foreach ($ln in [IO.File]::ReadAllLines($f, $utf8nb)) {
      $p = $ln.Split("`t"); if ($p.Count -lt 5) { continue }
      if (-not $h.Contains($p[0])) { $h[$p[0]] = @{ sym = $p[1]; rows = (New-Object 'System.Collections.Generic.SortedDictionary[string,string]') } }
      $val = $p[3] + ',' + $p[4]; if ($p.Count -ge 8) { $val += ',' + $p[5] + ',' + $p[6] + ',' + $p[7] }   # סגירה,נפח[,פתיחה,גבוה,נמוך]
      $h[$p[0]].rows[$p[2]] = $val
    }
  }
  return ,$h
}
function Save-History {
  $sb = New-Object Text.StringBuilder
  foreach ($name in $script:H.Keys) {
    $e = $script:H[$name]
    foreach ($d in $e.rows.Keys) {
      $cv = $e.rows[$d].Split(',')
      [void]$sb.Append($name).Append("`t").Append($e.sym).Append("`t").Append($d).Append("`t").Append($cv[0]).Append("`t").Append($cv[1])
      if ($cv.Count -ge 5) { [void]$sb.Append("`t").Append($cv[2]).Append("`t").Append($cv[3]).Append("`t").Append($cv[4]) }
      [void]$sb.Append("`n")
    }
  }
  [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'history.tsv'), $sb.ToString(), $utf8nb)
}
function Load-Fin {
  $m = @{}
  $f = Join-Path $PSScriptRoot 'fin.tsv'
  if (Test-Path $f) {
    foreach ($ln in [IO.File]::ReadAllLines($f, $utf8nb)) {
      $p = $ln.Split("`t", 4); if ($p.Count -eq 4) { $m[$p[0]] = @{ d = $p[1]; pe = $p[2]; j = $p[3] } }
    }
  }
  return ,$m
}
function Save-Fin {
  $sb = New-Object Text.StringBuilder
  foreach ($k in $script:FIN.Keys) { $e = $script:FIN[$k]; [void]$sb.Append($k).Append("`t").Append($e.d).Append("`t").Append($e.pe).Append("`t").Append($e.j).Append("`n") }
  [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'fin.tsv'), $sb.ToString(), $utf8nb)
}

# ---- פתרון סימולים לפי ISIN: symbols.tsv (ISIN, סימול, שם ב-Yahoo) ----
function Load-Sym {
  $m = @{}
  $f = Join-Path $PSScriptRoot 'symbols.tsv'
  if (Test-Path $f) {
    foreach ($ln in [IO.File]::ReadAllLines($f, $utf8nb)) { $p = $ln.Split("`t"); if ($p.Count -ge 2) { $m[$p[0]] = @{ s = $p[1]; n = $(if ($p.Count -ge 3) { $p[2] } else { '' }) } } }
  }
  return ,$m
}
function Save-Sym {
  $sb = New-Object Text.StringBuilder
  foreach ($k in $script:SYM.Keys) { [void]$sb.Append($k).Append("`t").Append($script:SYM[$k].s).Append("`t").Append($script:SYM[$k].n).Append("`n") }
  [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'symbols.tsv'), $sb.ToString(), $utf8nb)
}
function Build-Ticks {
  $o = [ordered]@{}
  foreach ($n in $tickers.Keys) {
    $v = $tickers[$n]
    if ($v -like 'ISIN:*') { $e = $script:SYM[$v.Substring(5)]; if ($e) { $o[$n] = $e.s } } else { $o[$n] = $v }
  }
  $script:Ticks = $o
}
function Ensure-Ticks {
  if ($null -eq $script:SYM) { $script:SYM = Load-Sym }
  if ($null -eq $script:Ticks) { Build-Ticks }
}
function Find-Symbol($isin) {
  try {
    $r = Invoke-RestMethod "https://query2.finance.yahoo.com/v1/finance/search?q=${isin}&quotesCount=8&newsCount=0&listsCount=0" -UserAgent $ua
    $m = @($r.quotes) | Where-Object { $_.symbol -like '*.TA' -and (-not $_.quoteType -or $_.quoteType -eq 'EQUITY') } | Select-Object -First 1
    if ($m) { return @{ s = [string]$m.symbol; n = [string]$m.shortname } }
  } catch { Write-Warning "חיפוש ISIN נכשל ($isin): $($_.Exception.Message)" }
  return $null
}
function Resolve-All {
  if ($null -eq $script:SYM) { $script:SYM = Load-Sym }
  $new = $false
  foreach ($n in $tickers.Keys) {
    $v = $tickers[$n]
    if ($v -like 'ISIN:*') {
      $isin = $v.Substring(5)
      if (-not $script:SYM.ContainsKey($isin)) {
        $f = Find-Symbol $isin
        if (-not $f -and $legacyHints.ContainsKey($isin)) { $f = @{ s = $legacyHints[$isin]; n = '(רמז מובנה)' } }
        if ($f) { $script:SYM[$isin] = $f; $new = $true } else { Write-Warning "לא נמצא סימול ב-Yahoo עבור $n ($isin). אפשר לכתוב אותו ידנית ב-tickers.txt." }
        Start-Sleep -Milliseconds 250
      }
    }
  }
  if ($new) { Save-Sym }
  Build-Ticks
}
function Ensure-State {
  if ($null -eq $script:H) { $script:H = Load-History }
  if ($null -eq $script:FIN) { $script:FIN = Load-Fin }
  if ($null -eq $script:fullAt) { $mf = Join-Path $PSScriptRoot 'meta.txt'; if (Test-Path $mf) { $ml = [IO.File]::ReadAllLines($mf, $utf8nb); if ($ml.Count -ge 1) { $script:fullAt = $ml[0].Trim() }; if ($ml.Count -ge 2) { $script:fx = $ml[1].Trim() } } }
}
function Write-DataJs {
  Ensure-Ticks
  $parts = foreach ($name in $script:H.Keys) {
    if (-not $script:Ticks.Contains($name)) { continue }   # מציגים רק מניות שברשימה הנוכחית
    $e = $script:H[$name]; if ($e.rows.Count -lt 1) { continue }
    $f = $script:FIN[$e.sym]
    $peV = if ($f) { $f.pe } else { 'null' }
    $fj = if ($f) { $f.j } else { '{"q":[],"a":[]}' }
    $rows = foreach ($d in $e.rows.Keys) { $cv = $e.rows[$d].Split(','); if ($cv.Count -ge 5) { '["{0}",{1},{2},{3},{4},{5}]' -f $d, $cv[0], $cv[1], $cv[2], $cv[3], $cv[4] } else { '["{0}",{1},{2}]' -f $d, $cv[0], $cv[1] } }
    '"{0}":{{"sym":"{1}","pe":{2},"fin":{3},"rows":[{4}]}}' -f $name, $e.sym, $peV, $fj, ($rows -join ',')
  }
  $js = 'window.TASE_DATA={"updated":"' + (Get-Date -Format 's') + '","full":"' + $script:fullAt + '","fx":' + $(if ($script:fx) { $script:fx } else { 'null' }) + ',"stocks":{' + ($parts -join ',') + '}};'
  [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'data.js'), $js, $utf8nb)
}
# שמירת סגירה יומית: כל כמה דקות (בזמן שהסורק פתוח) כותב את המחיר והנפח האחרונים של היום לקבצים.
# אחרי הסגירה זה הופך לשורת הסגירה של היום. הרענון הבא ממילא מתקן ימים אחרונים מול Yahoo (חפיפה של 7 ימים).
function Save-TodayIfDue {
  Ensure-Ticks
  if (((Get-Date) - $script:lastFlush).TotalMinutes -lt 5 -or $script:LQ.Count -eq 0) { return }
  Ensure-State
  $any = $false
  foreach ($name in $script:Ticks.Keys) {
    $sym = $script:Ticks[$name]; $q = $script:LQ[$sym]
    if (-not $q -or -not $script:H.Contains($name)) { continue }   # אין היסטוריה עדיין: מחכים לרענון המלא הראשון
    $row = $q.p + ',' + $q.v; if ($q.o -ne 'null' -and $q.h -ne 'null' -and $q.l -ne 'null') { $row += ',' + $q.o + ',' + $q.h + ',' + $q.l }
    $script:H[$name].rows[$q.d] = $row
    if ($q.pe -ne 'null' -and $script:FIN.ContainsKey($sym)) { $script:FIN[$sym].pe = $q.pe }
    $any = $true
  }
  if ($any) { Save-History; Save-Fin; Write-DataJs }
  $script:lastFlush = Get-Date
}

$script:ws = $null; $script:crumb = $null
function Get-Quotes {   # שליפה קלה של מחיר/נפח עדכניים לכל המניות בבקשה אחת
  Ensure-Ticks
  for ($try = 0; $try -lt 2; $try++) {
    try {
      if (-not $script:crumb) {
        try { $null = Invoke-WebRequest -UseBasicParsing 'https://fc.yahoo.com' -SessionVariable w -UserAgent $ua } catch { }
        $script:ws = $w
        $script:crumb = (Invoke-WebRequest -UseBasicParsing 'https://query1.finance.yahoo.com/v1/test/getcrumb' -WebSession $script:ws -UserAgent $ua).Content
      }
      $syms = $script:Ticks.Values -join ','
      $q = Invoke-RestMethod "https://query1.finance.yahoo.com/v7/finance/quote?symbols=${syms}&crumb=$($script:crumb)" -WebSession $script:ws -UserAgent $ua
      $parts = foreach ($r in $q.quoteResponse.result) {
        if ($null -eq $r.regularMarketPrice) { continue }
        $div = if ($r.currency -eq 'ILA') { 100 } else { 1 }
        $d = [DateTimeOffset]::FromUnixTimeSeconds([long]$r.regularMarketTime).ToLocalTime().ToString('yyyy-MM-dd')
        $peV = if ($r.trailingPE) { ([double]$r.trailingPE).ToString('0.##', $inv) } else { 'null' }
        $pS = [math]::Round($r.regularMarketPrice / $div, 2).ToString($inv); $vS = ([long]$r.regularMarketVolume).ToString($inv)
        $oS = if ($null -ne $r.regularMarketOpen) { [math]::Round($r.regularMarketOpen / $div, 2).ToString($inv) } else { 'null' }
        $hS = if ($null -ne $r.regularMarketDayHigh) { [math]::Round($r.regularMarketDayHigh / $div, 2).ToString($inv) } else { 'null' }
        $lS = if ($null -ne $r.regularMarketDayLow) { [math]::Round($r.regularMarketDayLow / $div, 2).ToString($inv) } else { 'null' }
        $script:LQ[$r.symbol] = @{ p = $pS; v = $vS; d = $d; pe = $peV; o = $oS; h = $hS; l = $lS }
        '"{0}":{{"p":{1},"v":{2},"d":"{3}","pe":{4},"o":{5},"h":{6},"l":{7}}}' -f $r.symbol, $pS, $vS, $d, $peV, $oS, $hS, $lS
      }
      return '{"ok":true,"t":"' + (Get-Date -Format 's') + '","q":{' + ($parts -join ',') + '}}'
    } catch { $script:crumb = $null; if ($try -eq 1) { throw } }
  }
}

function N($x) { if ($null -eq $x) { 'null' } else { ([double]$x).ToString('0.####', $inv) } }
function Get-Fin($res) {
  $m = @{ q = @{}; a = @{} }
  foreach ($it in $res) {
    $k = $it.meta.type[0]; $kind = if ($k -like 'quarterly*') { 'q' } else { 'a' }
    $f = if ($k -like '*Revenue') { 0 } elseif ($k -like '*NetIncome') { 1 } else { 2 }
    foreach ($e in @($it.$k)) {
      if ($null -eq $e) { continue }
      $d = $e.asOfDate; if (-not $m[$kind].ContainsKey($d)) { $m[$kind][$d] = @($null, $null, $null) }
      $m[$kind][$d][$f] = $e.reportedValue.raw
    }
  }
  $parts = foreach ($kind in 'q', 'a') {
    $n = if ($kind -eq 'q') { 4 } else { 3 }   # 4 רבעונים אחרונים, 3 שנים אחרונות
    $rows = $m[$kind].Keys | Sort-Object -Descending | Select-Object -First $n | ForEach-Object {
      $v = $m[$kind][$_]; '["{0}",{1},{2},{3}]' -f $_, (N $v[0]), (N $v[1]), (N $v[2]) }
    '"{0}":[{1}]' -f $kind, ($rows -join ',')
  }
  '{' + ($parts -join ',') + '}'
}

function Update-TaseData {
  Ensure-State
  Resolve-All
  $failed = New-Object System.Collections.Generic.List[string]; $ynames = @{}
  # מכפיל רווח (לא קריטי: אם נכשל, ממשיכים בלעדיו)
  $pe = @{}
  try {
    try { $null = Invoke-WebRequest -UseBasicParsing 'https://fc.yahoo.com' -SessionVariable ws -UserAgent $ua } catch { }
    $crumb = (Invoke-WebRequest -UseBasicParsing 'https://query1.finance.yahoo.com/v1/test/getcrumb' -WebSession $ws -UserAgent $ua).Content
    $syms = $script:Ticks.Values -join ','
    $q = Invoke-RestMethod "https://query1.finance.yahoo.com/v7/finance/quote?symbols=${syms}&crumb=${crumb}" -WebSession $ws -UserAgent $ua
    foreach ($r in $q.quoteResponse.result) { $pe[$r.symbol] = $r }
  } catch { Write-Warning "מכפיל רווח לא זמין: $($_.Exception.Message)" }

  $p2 = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); $ok = 0; $i = 0
  foreach ($name in $script:Ticks.Keys) {
    $sym = $script:Ticks[$name]; $i++
    try {
      $e = $script:H[$name]
      # היסטוריה ישנה בלי פתיחה/גבוה/נמוך (נרות): מורידים מחדש 5 שנים פעם אחת
      $needFull = $false
      if ($e -and $e.rows.Count -gt 0) { $needFull = $true; foreach ($kk in ($e.rows.Keys | Select-Object -Last 30)) { if ($e.rows[$kk].Split(',').Count -ge 5) { $needFull = $false; break } } }   # אין אף שורה עם OHLC ב-30 הימים האחרונים
      if ($e -and $e.rows.Count -gt 0 -and -not $needFull) {
        # רענון מצטבר: רק מהיום האחרון ששמור פחות 7 ימים (תיקון ערכים סופיים), ועד היום
        $last = $e.rows.Keys | Select-Object -Last 1
        $p1 = ([DateTimeOffset]([datetime]::ParseExact($last, 'yyyy-MM-dd', $inv))).AddDays(-7).ToUnixTimeSeconds()
        $url = "https://query1.finance.yahoo.com/v8/finance/chart/${sym}?period1=${p1}&period2=${p2}&interval=1d"; $mode = "חדשים בלבד (מ-$last)"
      } else {
        $url = "https://query1.finance.yahoo.com/v8/finance/chart/${sym}?range=5y&interval=1d"; $mode = '5 שנים (פעם ראשונה)'
      }
      Write-Host "[$i/$($script:Ticks.Count)] $name ($sym) - $mode"
      $r = (Invoke-RestMethod $url -UserAgent $ua).chart.result[0]
      $div = if ($r.meta.currency -eq 'ILA') { 100 } else { 1 }   # יאהו מחזיר אגורות
      $t = @($r.timestamp); $c = @($r.indicators.quote[0].close); $v = @($r.indicators.quote[0].volume)
      $op = @($r.indicators.quote[0].open); $hi = @($r.indicators.quote[0].high); $lo = @($r.indicators.quote[0].low)
      if (-not $e) { $e = @{ sym = $sym; rows = (New-Object 'System.Collections.Generic.SortedDictionary[string,string]') }; $script:H[$name] = $e }
      for ($k = 0; $k -lt $t.Count; $k++) {
        if ($null -ne $c[$k]) {
          $d = [DateTimeOffset]::FromUnixTimeSeconds($t[$k]).ToLocalTime().ToString('yyyy-MM-dd')
          $row = ([math]::Round($c[$k] / $div, 2).ToString($inv)) + ',' + ([long]$v[$k]).ToString($inv)
          if ($null -ne $op[$k] -and $null -ne $hi[$k] -and $null -ne $lo[$k]) {
            $row += ',' + ([math]::Round($op[$k] / $div, 2).ToString($inv)) + ',' + ([math]::Round($hi[$k] / $div, 2).ToString($inv)) + ',' + ([math]::Round($lo[$k] / $div, 2).ToString($inv))
          }
          $e.rows[$d] = $row
        }
      }
      # מכפיל רווח ודוחות כספיים (הדוחות מתרעננים רק פעם בשבוע)
      $f = $script:FIN[$sym]
      $peV = if ($pe.ContainsKey($sym)) { if ($pe[$sym].trailingPE) { ([double]$pe[$sym].trailingPE).ToString('0.##', $inv) } else { 'null' } } elseif ($f) { $f.pe } else { 'null' }
      $fj = if ($f) { $f.j } else { '{"q":[],"a":[]}' }; $fd = if ($f) { $f.d } else { '2000-01-01' }
      if (((Get-Date) - [datetime]::ParseExact($fd, 'yyyy-MM-dd', $inv)).TotalDays -ge 7) {
        try {
          $types = 'quarterlyTotalRevenue,quarterlyNetIncome,quarterlyBasicEPS,annualTotalRevenue,annualNetIncome,annualBasicEPS'
          $ts = (Invoke-RestMethod "https://query1.finance.yahoo.com/ws/fundamentals-timeseries/v1/finance/timeseries/${sym}?symbol=${sym}&type=${types}&merge=false&period1=1451606400&period2=${p2}" -UserAgent $ua).timeseries.result
          $fj = Get-Fin $ts; $fd = Get-Date -Format 'yyyy-MM-dd'
        } catch { Write-Warning "דוחות כספיים לא זמינים עבור ${name}: $($_.Exception.Message)" }
      }
      $script:FIN[$sym] = @{ d = $fd; pe = $peV; j = $fj }
      $ynames[$name] = [string]$r.meta.shortName
      $ok++
    } catch { $failed.Add($name); Write-Warning "דילוג על $name ($sym): $($_.Exception.Message)" }
    Start-Sleep -Milliseconds 300
  }

  if ($ok -eq 0) { throw 'לא נטענה אף מניה. בדוק חיבור לאינטרנט.' }
  # שער הדולר-שקל (לבדיקת מכפיל החברות שמדווחות בדולר)
  try {
    $fr = (Invoke-RestMethod "https://query1.finance.yahoo.com/v8/finance/chart/USDILS=X?range=5d&interval=1d" -UserAgent $ua).chart.result[0]
    $fc = @($fr.indicators.quote[0].close) | Where-Object { $null -ne $_ } | Select-Object -Last 1
    if ($fc) { $script:fx = ([double]$fc).ToString('0.####', $inv) }
  } catch { Write-Warning "שער דולר לא זמין: $($_.Exception.Message)" }
  $script:fullAt = Get-Date -Format 's'; [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'meta.txt'), $script:fullAt + "`n" + $script:fx, $utf8nb)
  $unres = @($tickers.Keys | Where-Object { -not $script:Ticks.Contains($_) })
  $rep = New-Object Text.StringBuilder
  [void]$rep.AppendLine("# דוח משיכה אחרון: " + (Get-Date -Format 's')); [void]$rep.AppendLine("# עודכנו $ok מתוך $($tickers.Count). שם | סימול ב-Yahoo | שם ב-Yahoo (לבדיקה שהחברה נכונה)")
  if ($unres.Count) { [void]$rep.AppendLine("# לא נמצא סימול: " + ($unres -join ', ')) }
  if ($failed.Count) { [void]$rep.AppendLine("# נכשלה משיכת מחירים: " + ($failed -join ', ')) }
  foreach ($n in $script:Ticks.Keys) { [void]$rep.AppendLine($n + ' | ' + $script:Ticks[$n] + ' | ' + $ynames[$n]) }
  [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'tickers_report.txt'), $rep.ToString(), $utf8nb)
  Save-History; Save-Fin; Write-DataJs
  Write-Host "הסתיים: עודכנו $ok מניות. הנתונים נשמרו ב-history.tsv וב-data.js" -ForegroundColor Green
  try { $null = Update-Intraday -MaxNew 15 } catch { Write-Warning "נרות תוך-יומיים: $($_.Exception.Message)" }   # צבירה: משלים מניות קיימות, ועד 15 מניות חדשות בכל רענון
  return [int]$ok
}

# ---- נרות של 30 דקות (בסיס ל-Market Profile): קובץ לכל מניה, intraday\<סימול>.tsv ----
# שורה: זמן תחילת הנר (UTC) <TAB> פתיחה <TAB> גבוה <TAB> נמוך <TAB> סגירה <TAB> נפח
# Yahoo נותן נרות 15 דקות עד כ-58 ימים אחורה (בבקשות של עד שבוע); מצרפים אותם לנרות 30 דקות.
function Get-Chart15($sym, $p1, $p2) {
  $url = "https://query1.finance.yahoo.com/v8/finance/chart/${sym}?period1=${p1}&period2=${p2}&interval=15m"
  for ($a = 0; $a -lt 3; $a++) {
    try { $res = (Invoke-RestMethod $url -UserAgent $ua).chart.result; if ($res) { return $res[0] } else { return $null } }
    catch { if ($_.Exception.Message -match '422|400|404') { return $null }; Start-Sleep -Seconds (2 + 4 * $a) }
  }
  throw "נכשלה משיכת נתונים תוך-יומיים עבור $sym"
}
function Merge-Bars15($bars, $r) {
  if (-not $r -or -not $r.timestamp) { return 0 }
  $div = if ($r.meta.currency -eq 'ILA') { 100 } else { 1 }
  $q = $r.indicators.quote[0]; $t = @($r.timestamp); $o = @($q.open); $h = @($q.high); $l = @($q.low); $c = @($q.close); $v = @($q.volume)
  $acc = @{}
  for ($k = 0; $k -lt $t.Count; $k++) {
    if ($null -eq $c[$k] -or $null -eq $o[$k] -or $null -eq $h[$k] -or $null -eq $l[$k]) { continue }
    $b = [string]([long]([math]::Floor($t[$k] / 1800) * 1800))
    $oo = [double]$o[$k] / $div; $hh = [double]$h[$k] / $div; $ll = [double]$l[$k] / $div; $cc = [double]$c[$k] / $div; $vv = [long]$v[$k]
    if (-not $acc.ContainsKey($b)) { $acc[$b] = @{ o = $oo; h = $hh; l = $ll; c = $cc; v = $vv } }
    else { $x = $acc[$b]; if ($hh -gt $x.h) { $x.h = $hh }; if ($ll -lt $x.l) { $x.l = $ll }; $x.c = $cc; $x.v += $vv }
  }
  foreach ($b in $acc.Keys) {
    $x = $acc[$b]; $key = [DateTimeOffset]::FromUnixTimeSeconds([long]$b).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm'Z'", $inv)
    $bars[$key] = (([math]::Round($x.o, 2)).ToString($inv)) + "`t" + (([math]::Round($x.h, 2)).ToString($inv)) + "`t" + (([math]::Round($x.l, 2)).ToString($inv)) + "`t" + (([math]::Round($x.c, 2)).ToString($inv)) + "`t" + ([long]$x.v).ToString($inv)
  }
  return $acc.Count
}
# -Quick: רק מניות שכבר יש להן קובץ (השלמה). -MaxNew: כמה מניות חדשות (ללא קובץ) להוריד להן היסטוריה בהרצה הזו.
function Update-Intraday {
  param([switch]$Quick, [int]$MaxNew = 100000)
  Ensure-Ticks
  $dir = Join-Path $PSScriptRoot 'intraday'; if (-not (Test-Path $dir)) { [void](New-Item -ItemType Directory -Path $dir) }
  $now = [DateTimeOffset]::UtcNow; $newSyms = 0; $ok = 0; $fail = 0; $skip = 0; $i = 0
  $rep = New-Object Text.StringBuilder
  [void]$rep.AppendLine("# דוח נרות 30 דקות: " + (Get-Date -Format 's') + "  (מניה | סימול | נרות | מתאריך | עד תאריך)")
  foreach ($name in $script:Ticks.Keys) {
    $sym = $script:Ticks[$name]; $i++
    $file = Join-Path $dir (($sym -replace '[^A-Za-z0-9\.\-]', '_') + '.tsv')
    $bars = New-Object 'System.Collections.Generic.SortedDictionary[string,string]'
    $have = Test-Path $file
    if ($have) { foreach ($ln in [IO.File]::ReadAllLines($file, $utf8nb)) { $p = $ln.Split("`t", 2); if ($p.Count -eq 2) { $bars[$p[0]] = $p[1] } } }
    if (-not $have) { if ($Quick -or $newSyms -ge $MaxNew) { $skip++; continue }; $newSyms++ }
    if ($bars.Count -gt 0) {
      $lastKey = $bars.Keys | Select-Object -Last 1
      $from = [DateTimeOffset]::ParseExact($lastKey, "yyyy-MM-dd'T'HH:mm'Z'", $inv, [Globalization.DateTimeStyles]::AssumeUniversal).AddDays(-1)
    } else { $from = $now.AddDays(-58) }
    try {
      $s0 = [DateTimeOffset]::new($from.UtcDateTime.Date, [TimeSpan]::Zero); $added = 0
      while ($s0 -lt $now) {
        $e0 = $s0.AddDays(7); if ($e0 -gt $now) { $e0 = $now }
        $added += (Merge-Bars15 $bars (Get-Chart15 $sym $s0.ToUnixTimeSeconds() $e0.ToUnixTimeSeconds()))
        $s0 = $s0.AddDays(7); Start-Sleep -Milliseconds 250
      }
      $sb = New-Object Text.StringBuilder
      foreach ($k in $bars.Keys) { [void]$sb.Append($k).Append("`t").Append($bars[$k]).Append("`n") }
      [IO.File]::WriteAllText($file, $sb.ToString(), $utf8nb)
      Write-Host "[$i/$($script:Ticks.Count)] $name ($sym): $($bars.Count) נרות 30 דקות"
      if ($bars.Count) { [void]$rep.AppendLine($name + ' | ' + $sym + ' | ' + $bars.Count + ' | ' + ($bars.Keys | Select-Object -First 1) + ' | ' + ($bars.Keys | Select-Object -Last 1)) }
      $ok++
    } catch { $fail++; Write-Warning "דילוג על $name ($sym): $($_.Exception.Message)" }
  }
  [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'intraday_report.txt'), $rep.ToString(), $utf8nb)
  Write-Host "נרות 30 דקות: עודכנו $ok מניות, נכשלו $fail, דולגו $skip" -ForegroundColor Green
  return [int]$ok
}

# הרצה ישירה (run.bat / תזמון). כשמטעינים את הקובץ משרת, הפונקציה רק נטענת.
if ($MyInvocation.InvocationName -ne '.') { $null = Update-TaseData }
