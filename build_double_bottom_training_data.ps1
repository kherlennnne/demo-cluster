[CmdletBinding()]
param(
    [string]$InputCsv = "bitcoin.csv",
    [string]$OutputCsv = "double_bottom_training_windows.csv",
    [int]$WindowSize = 50,
    [int]$StepSize = 5,
    [double]$MinPatternScore = 70.0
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
                EndDate             = $Data[$b2].Date
                BottomDifferencePct = [Math]::Round($diffPct * 100, 2)
                ReboundPct          = [Math]::Round($reboundPct * 100, 2)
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

function Get-WindowFeatureRow([object[]]$Data, [int]$StartIndex, [int]$WindowSize, [object[]]$Patterns, [double]$MinPatternScore) {
    $endIndex = $StartIndex + $WindowSize - 1
    $window = $Data[$StartIndex..$endIndex]
    $closes = @($window | ForEach-Object { [double]$_.Close })
    $volumes = @($window | ForEach-Object { [double]$_.Volume })
    $minClose = ($closes | Measure-Object -Minimum).Minimum
    $maxClose = ($closes | Measure-Object -Maximum).Maximum
    $range = $maxClose - $minClose
    if ($range -eq 0) { $range = 1.0 }

    $norm = foreach ($value in $closes) {
        [Math]::Round(($value - $minClose) / $range, 6)
    }

    $returns = for ($i = 1; $i -lt $closes.Count; $i++) {
        ($closes[$i] / $closes[$i - 1]) - 1
    }

    $avgReturn = if ($returns.Count -gt 0) { ($returns | Measure-Object -Average).Average } else { 0.0 }
    $returnVar = 0.0
    foreach ($ret in $returns) {
        $returnVar += [Math]::Pow($ret - $avgReturn, 2)
    }
    $volatility = if ($returns.Count -gt 1) { [Math]::Sqrt($returnVar / ($returns.Count - 1)) } else { 0.0 }

    $firstHalf = @($closes[0..([Math]::Floor(($closes.Count - 1) / 2))])
    $secondHalfStart = [Math]::Floor($closes.Count / 2)
    $secondHalf = @($closes[$secondHalfStart..($closes.Count - 1)])
    $firstHalfMin = ($firstHalf | Measure-Object -Minimum).Minimum
    $secondHalfMin = ($secondHalf | Measure-Object -Minimum).Minimum
    $symmetryPct = [Math]::Abs($firstHalfMin - $secondHalfMin) / [Math]::Max($firstHalfMin, $secondHalfMin)
    $drawdownPct = ($closes[0] - $minClose) / $closes[0]
    $reboundPct = ($closes[-1] - $minClose) / $minClose
    $netReturnPct = ($closes[-1] - $closes[0]) / $closes[0]
    $volumeTrendPct = if ($volumes[0] -eq 0) { 0.0 } else { ($volumes[-1] - $volumes[0]) / $volumes[0] }

    $matchingPatterns = @($Patterns | Where-Object {
        $_.Score -ge $MinPatternScore -and
        $_.FirstBottomIndex -ge ($StartIndex + 3) -and
        $_.SecondBottomIndex -le ($endIndex - 3)
    })
    $label = if ($matchingPatterns.Count -gt 0) { 1 } else { 0 }
    $bestPattern = $matchingPatterns | Sort-Object Score -Descending | Select-Object -First 1

    $row = [ordered]@{
        window_start_date = $window[0].Date.ToString("yyyy-MM-dd")
        window_end_date = $window[-1].Date.ToString("yyyy-MM-dd")
        start_index = $StartIndex
        end_index = $endIndex
        label = $label
        best_pattern_score = if ($bestPattern) { $bestPattern.Score } else { 0 }
        best_pattern_start_date = if ($bestPattern) { $bestPattern.StartDate.ToString("yyyy-MM-dd") } else { "" }
        best_pattern_end_date = if ($bestPattern) { $bestPattern.EndDate.ToString("yyyy-MM-dd") } else { "" }
        min_close = [Math]::Round($minClose, 4)
        max_close = [Math]::Round($maxClose, 4)
        close_range = [Math]::Round($maxClose - $minClose, 4)
        net_return_pct = [Math]::Round($netReturnPct * 100, 4)
        drawdown_pct = [Math]::Round($drawdownPct * 100, 4)
        rebound_from_min_pct = [Math]::Round($reboundPct * 100, 4)
        half_min_symmetry_pct = [Math]::Round($symmetryPct * 100, 4)
        return_volatility = [Math]::Round($volatility, 6)
        avg_daily_return = [Math]::Round($avgReturn, 6)
        volume_trend_pct = [Math]::Round($volumeTrendPct * 100, 4)
    }

    for ($i = 0; $i -lt $norm.Count; $i++) {
        $row["feat_close_$('{0:d2}' -f $i)"] = $norm[$i]
    }

    [pscustomobject]$row
}

$data = Import-MarketCsv $InputCsv
$smoothed = Get-RollingAverage ([double[]]@($data | ForEach-Object { [double]$_.Close })) 5
$extrema = Get-Extrema $smoothed 2
$patterns = Find-DoubleBottoms -Data $data -Minima $extrema.Minima -Maxima $extrema.Maxima

$rows = New-Object System.Collections.Generic.List[object]
for ($start = 0; $start -le ($data.Count - $WindowSize); $start += $StepSize) {
    $rows.Add((Get-WindowFeatureRow -Data $data -StartIndex $start -WindowSize $WindowSize -Patterns $patterns -MinPatternScore $MinPatternScore))
}

$rows | Export-Csv -Path $OutputCsv -NoTypeInformation -Encoding UTF8

$positives = @($rows | Where-Object label -eq 1).Count
$negatives = $rows.Count - $positives

Write-Host "Training windows: $($rows.Count)"
Write-Host "Positive windows: $positives"
Write-Host "Negative windows: $negatives"
Write-Host "Output CSV: $OutputCsv"
