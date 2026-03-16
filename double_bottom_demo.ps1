[CmdletBinding()]
param(
    [string]$InputCsv = "bitcoin.csv",
    [string]$OutputJson = "double_bottom_patterns.json",
    [string]$OutputHtml = "double_bottom_report.html"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Parse-Num([string]$Value) {
    [double]::Parse($Value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Import-MarketCsv([string]$Path) {
    $rows = Get-Content $Path | Select-Object -Skip 3 | ConvertFrom-Csv -Header Date,Close,High,Low,Open,Volume
    @(
        foreach ($row in $rows) {
            if ([string]::IsNullOrWhiteSpace($row.Date)) { continue }
            [pscustomobject]@{
                Date   = [datetime]::Parse($row.Date, [System.Globalization.CultureInfo]::InvariantCulture)
                Close  = Parse-Num $row.Close
                High   = Parse-Num $row.High
                Low    = Parse-Num $row.Low
                Open   = Parse-Num $row.Open
                Volume = Parse-Num $row.Volume
            }
        }
    )
}

function Get-RollingAverage([double[]]$Values, [int]$Window = 5) {
    $result = [double[]]::new($Values.Count)
    $half = [Math]::Floor($Window / 2)
    for ($i = 0; $i -lt $Values.Count; $i++) {
        $start = [Math]::Max(0, $i - $half)
        $end = [Math]::Min($Values.Count - 1, $i + $half)
        $sum = 0.0
        for ($j = $start; $j -le $end; $j++) { $sum += $Values[$j] }
        $result[$i] = $sum / ($end - $start + 1)
    }
    $result
}

function Get-Extrema([double[]]$Series, [int]$Radius = 2) {
    $mins = New-Object System.Collections.Generic.List[int]
    $maxs = New-Object System.Collections.Generic.List[int]
    for ($i = $Radius; $i -lt ($Series.Count - $Radius); $i++) {
        $isMin = $true
        $isMax = $true
        for ($k = 1; $k -le $Radius; $k++) {
            if ($Series[$i] -gt $Series[$i - $k] -or $Series[$i] -ge $Series[$i + $k]) { $isMin = $false }
            if ($Series[$i] -lt $Series[$i - $k] -or $Series[$i] -le $Series[$i + $k]) { $isMax = $false }
        }
        if ($isMin) { $mins.Add($i) }
        if ($isMax) { $maxs.Add($i) }
    }
    @{ Minima = @($mins); Maxima = @($maxs) }
}

function Find-DoubleBottoms([object[]]$Data, [int[]]$Minima, [int[]]$Maxima) {
    $raw = New-Object System.Collections.Generic.List[object]
    foreach ($b1 in $Minima) {
        foreach ($b2 in $Minima) {
            if ($b2 -le ($b1 + 8)) { continue }
            if ($b2 -gt ($b1 + 80)) { break }
            $peaks = @($Maxima | Where-Object { $_ -gt $b1 -and $_ -lt $b2 })
            if ($peaks.Count -eq 0) { continue }

            $neck = $peaks | Sort-Object { $Data[$_].Close } -Descending | Select-Object -First 1
            $p1 = [double]$Data[$b1].Close
            $p2 = [double]$Data[$b2].Close
            $pn = [double]$Data[$neck].Close
            $diffPct = [Math]::Abs($p1 - $p2) / [Math]::Max($p1, $p2)
            $reboundPct = ($pn - [Math]::Max($p1, $p2)) / $pn
            if ($diffPct -gt 0.06 -or $reboundPct -lt 0.06) { continue }

            $breakout = $null
            $limit = [Math]::Min($Data.Count - 1, $b2 + 60)
            for ($i = $b2 + 1; $i -le $limit; $i++) {
                if ($Data[$i].Close -gt $pn) { $breakout = $i; break }
            }

            $symmetry = 1 - [Math]::Min($diffPct / 0.06, 1)
            $rebound = [Math]::Min($reboundPct / 0.20, 1)
            $breakoutScore = if ($null -ne $breakout) { 1.0 } else { 0.0 }
            $score = (($symmetry * 0.45) + ($rebound * 0.35) + ($breakoutScore * 0.20)) * 100

            $raw.Add([pscustomobject]@{
                FirstBottomIndex    = $b1
                NecklineIndex       = $neck
                SecondBottomIndex   = $b2
                BreakoutIndex       = $breakout
                StartDate           = $Data[$b1].Date
                NecklineDate        = $Data[$neck].Date
                EndDate             = $Data[$b2].Date
                BreakoutDate        = if ($null -ne $breakout) { $Data[$breakout].Date } else { $null }
                FirstBottomPrice    = [Math]::Round($p1, 2)
                NecklinePrice       = [Math]::Round($pn, 2)
                SecondBottomPrice   = [Math]::Round($p2, 2)
                BottomDifferencePct = [Math]::Round($diffPct * 100, 2)
                ReboundPct          = [Math]::Round($reboundPct * 100, 2)
                DaysBetweenBottoms  = $b2 - $b1
                HasBreakout         = ($null -ne $breakout)
                Score               = [Math]::Round($score, 2)
            })
        }
    }

    $picked = New-Object System.Collections.Generic.List[object]
    foreach ($candidate in ($raw | Sort-Object -Property Score, StartDate -Descending)) {
        $overlap = @($picked | Where-Object {
            [Math]::Abs($_.FirstBottomIndex - $candidate.FirstBottomIndex) -le 15 -and
            [Math]::Abs($_.SecondBottomIndex - $candidate.SecondBottomIndex) -le 15
        })
        if ($overlap.Count -eq 0) { $picked.Add($candidate) }
    }
    @($picked | Sort-Object StartDate)
}

function Get-ChartData([object[]]$Data, [object]$Pattern, [int]$Pad = 30) {
    $width = 860
    $height = 300
    $endAnchor = if ($null -ne $Pattern.BreakoutIndex) { $Pattern.BreakoutIndex } else { $Pattern.SecondBottomIndex }
    $start = [Math]::Max(0, $Pattern.FirstBottomIndex - $Pad)
    $end = [Math]::Min($Data.Count - 1, $endAnchor + $Pad)
    $slice = $Data[$start..$end]
    $prices = @($slice | ForEach-Object { [double]$_.Close })
    $min = ($prices | Measure-Object -Minimum).Minimum
    $max = ($prices | Measure-Object -Maximum).Maximum
    if ($max -eq $min) { $max += 1 }

    $pts = for ($i = 0; $i -lt $slice.Count; $i++) {
        $x = if ($slice.Count -eq 1) { 0 } else { [Math]::Round(($i / ($slice.Count - 1)) * $width, 2) }
        $y = [Math]::Round($height - ((($prices[$i] - $min) / ($max - $min)) * $height), 2)
        "$x,$y"
    }

    $markers = foreach ($entry in @(
        @{ key = "first"; index = $Pattern.FirstBottomIndex }
        @{ key = "neck"; index = $Pattern.NecklineIndex }
        @{ key = "second"; index = $Pattern.SecondBottomIndex }
        @{ key = "breakout"; index = $Pattern.BreakoutIndex }
    )) {
        if ($null -eq $entry.index) { continue }
        $rel = $entry.index - $start
        $x = if (($end - $start) -eq 0) { 0 } else { [Math]::Round(($rel / ($end - $start)) * $width, 2) }
        $price = [double]$Data[$entry.index].Close
        $y = [Math]::Round($height - ((($price - $min) / ($max - $min)) * $height), 2)
        [pscustomobject]@{ key = $entry.key; x = $x; y = $y; date = $Data[$entry.index].Date.ToString("yyyy-MM-dd"); price = [Math]::Round($price, 2) }
    }

    [pscustomobject]@{
        width = $width; height = $height; min = [Math]::Round($min, 2); max = [Math]::Round($max, 2); points = ($pts -join " "); markers = $markers
    }
}

function Build-Html([object[]]$Data, [object[]]$Patterns, [string]$DatasetName) {
    $uiPatterns = for ($i = 0; $i -lt $Patterns.Count; $i++) {
        $pattern = $Patterns[$i]
        [pscustomobject]@{
            id = $i + 1
            startDate = $pattern.StartDate.ToString("yyyy-MM-dd")
            necklineDate = $pattern.NecklineDate.ToString("yyyy-MM-dd")
            endDate = $pattern.EndDate.ToString("yyyy-MM-dd")
            breakoutDate = if ($pattern.BreakoutDate) { $pattern.BreakoutDate.ToString("yyyy-MM-dd") } else { $null }
            firstBottomPrice = $pattern.FirstBottomPrice
            necklinePrice = $pattern.NecklinePrice
            secondBottomPrice = $pattern.SecondBottomPrice
            bottomDifferencePct = $pattern.BottomDifferencePct
            reboundPct = $pattern.ReboundPct
            daysBetweenBottoms = $pattern.DaysBetweenBottoms
            hasBreakout = $pattern.HasBreakout
            score = $pattern.Score
            chart = Get-ChartData -Data $Data -Pattern $pattern
        }
    }

    $payload = [pscustomobject]@{
        summary = [pscustomobject]@{
            dataset = $DatasetName
            rows = $Data.Count
            startDate = $Data[0].Date.ToString("yyyy-MM-dd")
            endDate = $Data[-1].Date.ToString("yyyy-MM-dd")
            matches = $Patterns.Count
            breakouts = @($Patterns | Where-Object HasBreakout).Count
            generatedOn = (Get-Date -Format "yyyy-MM-dd HH:mm:ss zzz")
        }
        patterns = $uiPatterns
    } | ConvertTo-Json -Depth 8 -Compress

    $template = @'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Bitcoin Double Bottom Demo</title>
<style>
body{margin:0;font-family:Georgia,serif;background:linear-gradient(180deg,#f8f2ea,#efe3d1);color:#1f2933} .wrap{max-width:1220px;margin:0 auto;padding:24px}
.hero,.panel{background:#fffaf2;border:1px solid #d9c8b4;border-radius:22px;box-shadow:0 18px 60px rgba(71,49,24,.12)} .hero{padding:24px} .hero h1{margin:0 0 12px;font-size:clamp(2rem,4vw,3.4rem)}
.hero p{margin:0 0 8px;color:#52606d;line-height:1.5} .stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:12px;margin-top:18px}
.stat,.metric{padding:14px;border:1px solid #d9c8b4;border-radius:16px;background:rgba(255,255,255,.72)} .stat strong{display:block;font-size:1.6rem;color:#ad6a2d}
.layout{display:grid;grid-template-columns:minmax(0,1.35fr) minmax(320px,.95fr);gap:18px;margin-top:18px} .head{padding:16px 18px 10px;border-bottom:1px solid #e6d9ca} .body{padding:16px 18px 18px}
.head h2{margin:0 0 6px;font-size:1.2rem} .head p,.foot{margin:0;color:#52606d}.table-wrap{max-height:780px;overflow:auto}
table{width:100%;border-collapse:collapse;font-size:.95rem} th,td{padding:11px 10px;border-bottom:1px solid #eee0cf;text-align:left;vertical-align:top} th{position:sticky;top:0;background:#fff8ee} tr.active,tr:hover{background:#f4e5d1} tr{cursor:pointer}
.badge{display:inline-block;padding:4px 8px;border-radius:999px;font-size:.8rem;font-weight:600;background:#efd9c0;color:#ad6a2d}.ok{background:rgba(31,122,92,.12);color:#1f7a5c}
.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px;margin-bottom:12px}.metric span{display:block;font-size:.78rem;color:#52606d;text-transform:uppercase;letter-spacing:.04em;margin-bottom:6px}
.chart{border:1px solid #d9c8b4;border-radius:16px;padding:10px;background:rgba(255,255,255,.55)} .axis,.legend{display:flex;justify-content:space-between;gap:8px;flex-wrap:wrap;color:#52606d;font-size:.85rem}
.legend{margin-top:10px}.dot{width:10px;height:10px;border-radius:50%;display:inline-block;margin-right:6px}@media (max-width:960px){.layout{grid-template-columns:1fr}}
</style></head><body><div class="wrap">
<section class="hero"><h1>Bitcoin Double Bottom Detector</h1><p>This demo cleans the raw Yahoo Finance export in <code>bitcoin.csv</code>, scans the full BTC history, and ranks every double-bottom-like setup.</p><p>Rule set: two local troughs 8 to 80 trading days apart, bottoms within 6%, with at least a 6% rebound into the neckline between them.</p><div class="stats" id="stats"></div></section>
<section class="layout"><div class="panel"><div class="head"><h2>Historical Matches</h2><p>Click a row to inspect the local price path.</p></div><div class="table-wrap"><table><thead><tr><th>#</th><th>Window</th><th>Bottoms</th><th>Neckline</th><th>Breakout</th><th>Score</th></tr></thead><tbody id="rows"></tbody></table></div></div>
<div class="panel"><div class="head"><h2>Pattern Detail</h2><p id="subtitle"></p></div><div class="body"><div class="grid" id="metrics"></div><div class="chart"><svg id="chart" viewBox="0 0 860 300" width="100%"></svg><div class="axis"><span id="min"></span><span id="max"></span></div></div><div class="legend"><span><i class="dot" style="background:#ad6a2d"></i>Price</span><span><i class="dot" style="background:#b34700"></i>First bottom</span><span><i class="dot" style="background:#1f7a5c"></i>Neckline</span><span><i class="dot" style="background:#8a4fff"></i>Second bottom</span><span><i class="dot" style="background:#0f4c81"></i>Breakout</span></div><p class="foot">Generated on <span id="generated"></span>. Structural scan only, not a trading recommendation.</p></div></div></section>
</div><script>
const data=__PAYLOAD__,stats=document.getElementById('stats'),rows=document.getElementById('rows'),subtitle=document.getElementById('subtitle'),metrics=document.getElementById('metrics'),chart=document.getElementById('chart'),min=document.getElementById('min'),max=document.getElementById('max');
document.getElementById('generated').textContent=data.summary.generatedOn;
stats.innerHTML=[['Rows cleaned',data.summary.rows],['History span',`${data.summary.startDate} to ${data.summary.endDate}`],['Matches kept',data.summary.matches],['Confirmed breakouts',data.summary.breakouts]].map(([k,v])=>`<div class="stat"><strong>${v}</strong><span>${k}</span></div>`).join('');
rows.innerHTML=data.patterns.map((p,i)=>`<tr data-id="${p.id}" class="${i===0?'active':''}"><td>${p.id}</td><td>${p.startDate}<br>${p.endDate}</td><td>${p.firstBottomPrice.toLocaleString()}<br>${p.secondBottomPrice.toLocaleString()}</td><td>${p.necklinePrice.toLocaleString()}</td><td>${p.hasBreakout?`<span class="badge ok">${p.breakoutDate}</span>`:'<span class="badge">Pending</span>'}</td><td>${p.score}%</td></tr>`).join('');
const colorMap={first:'#b34700',neck:'#1f7a5c',second:'#8a4fff',breakout:'#0f4c81'}; const labelMap={first:'First bottom',neck:'Neckline',second:'Second bottom',breakout:'Breakout'};
function show(id){ const p=data.patterns.find(x=>x.id===id); if(!p) return; [...rows.querySelectorAll('tr')].forEach(r=>r.classList.toggle('active',Number(r.dataset.id)===id)); subtitle.textContent=`${p.startDate} to ${p.endDate} (${p.daysBetweenBottoms} trading days between bottoms)`; metrics.innerHTML=[['Score',`${p.score}%`],['Bottom gap',`${p.bottomDifferencePct}%`],['Rebound',`${p.reboundPct}%`],['Breakout',p.hasBreakout?p.breakoutDate:'No confirmed breakout'],['First bottom',`${p.startDate} at ${p.firstBottomPrice.toLocaleString()}`],['Second bottom',`${p.endDate} at ${p.secondBottomPrice.toLocaleString()}`]].map(([k,v])=>`<div class="metric"><span>${k}</span><strong>${v}</strong></div>`).join(''); min.textContent=`Min: ${p.chart.min.toLocaleString()}`; max.textContent=`Max: ${p.chart.max.toLocaleString()}`;
const guides=[.25,.5,.75].map(level=>`<line x1="0" y1="${Math.round(p.chart.height*level)}" x2="${p.chart.width}" y2="${Math.round(p.chart.height*level)}" stroke="rgba(82,96,109,.18)" stroke-dasharray="5 5"/>`).join('');
const marks=p.chart.markers.map(m=>`<g><circle cx="${m.x}" cy="${m.y}" r="6" fill="${colorMap[m.key]}"></circle><text x="${m.x+8}" y="${m.y-10}" font-size="12" fill="#1f2933">${labelMap[m.key]}</text></g>`).join('');
chart.innerHTML=`${guides}<polyline fill="none" stroke="#ad6a2d" stroke-width="4" points="${p.chart.points}" stroke-linecap="round" stroke-linejoin="round"></polyline>${marks}`;}
[...rows.querySelectorAll('tr')].forEach(r=>r.addEventListener('click',()=>show(Number(r.dataset.id)))); if(data.patterns.length){show(data.patterns[0]);}
</script></body></html>
'@

    return $template.Replace('__PAYLOAD__', $payload)
}

$data = Import-MarketCsv $InputCsv
$smoothed = Get-RollingAverage ([double[]]@($data | ForEach-Object { [double]$_.Close })) 5
$extrema = Get-Extrema $smoothed 2
$patterns = Find-DoubleBottoms -Data $data -Minima $extrema.Minima -Maxima $extrema.Maxima

$jsonPatterns = foreach ($pattern in $patterns) {
    [pscustomobject]@{
        firstBottomIndex = $pattern.FirstBottomIndex
        necklineIndex = $pattern.NecklineIndex
        secondBottomIndex = $pattern.SecondBottomIndex
        breakoutIndex = $pattern.BreakoutIndex
        startDate = $pattern.StartDate.ToString("yyyy-MM-dd")
        necklineDate = $pattern.NecklineDate.ToString("yyyy-MM-dd")
        endDate = $pattern.EndDate.ToString("yyyy-MM-dd")
        breakoutDate = if ($pattern.BreakoutDate) { $pattern.BreakoutDate.ToString("yyyy-MM-dd") } else { $null }
        firstBottomPrice = $pattern.FirstBottomPrice
        necklinePrice = $pattern.NecklinePrice
        secondBottomPrice = $pattern.SecondBottomPrice
        bottomDifferencePct = $pattern.BottomDifferencePct
        reboundPct = $pattern.ReboundPct
        daysBetweenBottoms = $pattern.DaysBetweenBottoms
        hasBreakout = $pattern.HasBreakout
        score = $pattern.Score
    }
}

[pscustomobject]@{
    summary = [pscustomobject]@{
        dataset = $InputCsv
        rows = $data.Count
        startDate = $data[0].Date.ToString("yyyy-MM-dd")
        endDate = $data[-1].Date.ToString("yyyy-MM-dd")
        matches = $patterns.Count
        confirmedBreakouts = @($patterns | Where-Object HasBreakout).Count
    }
    patterns = $jsonPatterns
} | ConvertTo-Json -Depth 6 | Set-Content -Path $OutputJson -Encoding UTF8

Build-Html -Data $data -Patterns $patterns -DatasetName $InputCsv | Set-Content -Path $OutputHtml -Encoding UTF8

$top = $patterns | Sort-Object Score -Descending | Select-Object -First 1
Write-Host "Cleaned rows: $($data.Count)"
Write-Host "Matches kept: $($patterns.Count)"
Write-Host "Confirmed breakouts: $(@($patterns | Where-Object HasBreakout).Count)"
if ($top) { Write-Host ("Top match: {0} -> {1} ({2}%)" -f $top.StartDate.ToString("yyyy-MM-dd"), $top.EndDate.ToString("yyyy-MM-dd"), $top.Score) }
Write-Host "JSON report: $OutputJson"
Write-Host "HTML report: $OutputHtml"
