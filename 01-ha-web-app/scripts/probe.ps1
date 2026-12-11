# Calls the app once a second and records every response, so you can measure what users
# actually experienced during a test. Run it in its own window, start a test in another,
# then press Ctrl+C (or wait for -Seconds) to get the summary. Results are saved as CSV.
#
# Usage:  .\scripts\probe.ps1 -Url http://<alb-dns-name>/
param(
    [Parameter(Mandatory = $true)][string]$Url,
    [int]$Seconds = 900,
    [string]$OutFile = ''
)
$resultsDir = Join-Path $PSScriptRoot '..\results'
New-Item -ItemType Directory -Force $resultsDir | Out-Null
if (-not $OutFile) { $OutFile = Join-Path $resultsDir ("probe-{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss')) }

$rows = New-Object System.Collections.Generic.List[object]
$end = (Get-Date).AddSeconds($Seconds)
Write-Host "Probing $Url every second. Ctrl+C to stop." -ForegroundColor Cyan

try {
    while ((Get-Date) -lt $end) {
        $t0 = Get-Date
        $row = [ordered]@{ time = $t0; ok = $false; http = 0; instance = ''; az = ''; db_host = ''; ms = 0; error = '' }
        try {
            $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 3
            $j = $r.Content | ConvertFrom-Json
            $row.http = [int]$r.StatusCode
            $row.ok = ($j.status -eq 'ok')
            $row.instance = $j.instance_id; $row.az = $j.az; $row.db_host = $j.db_host
        } catch {
            if ($_.Exception.Response) { $row.http = [int]$_.Exception.Response.StatusCode }
            $row.error = $_.Exception.Message
        }
        $row.ms = [int]((Get-Date) - $t0).TotalMilliseconds
        $rows.Add([pscustomobject]$row)

        $line = "{0}  {1,-4} {2,3}  {3,-20} {4,-11} db={5,-16} {6,5} ms" -f $t0.ToString('HH:mm:ss'), $(if ($row.ok) { 'OK' } else { 'FAIL' }), $row.http, $row.instance, $row.az, $row.db_host, $row.ms
        Write-Host $line -ForegroundColor $(if ($row.ok) { 'Green' } else { 'Red' })

        $wait = 1000 - $row.ms
        if ($wait -gt 0) { Start-Sleep -Milliseconds $wait }
    }
} finally {
    if ($rows.Count -gt 0) {
        $rows | Select-Object @{n = 'time'; e = { $_.time.ToString('HH:mm:ss.fff') } }, ok, http, instance, az, db_host, ms, error |
            Export-Csv -Path $OutFile -NoTypeInformation

        # Longest run of consecutive failures = what a user would have experienced as an outage
        $longest = $null; $runStart = $null; $runEnd = $null
        foreach ($r in $rows) {
            if (-not $r.ok) {
                if (-not $runStart) { $runStart = $r.time }
                $runEnd = $r.time
            } elseif ($runStart) {
                $len = ($r.time - $runStart).TotalSeconds
                if (-not $longest -or $len -gt $longest.seconds) { $longest = @{ seconds = $len; from = $runStart; to = $r.time } }
                $runStart = $null
            }
        }
        if ($runStart) {
            $len = ($runEnd - $runStart).TotalSeconds + 1
            if (-not $longest -or $len -gt $longest.seconds) { $longest = @{ seconds = $len; from = $runStart; to = $null } }
        }

        $fails = @($rows | Where-Object { -not $_.ok }).Count
        $dbHosts = @($rows | Where-Object { $_.db_host } | Select-Object -ExpandProperty db_host -Unique)
        Write-Host "`n===== Summary =====" -ForegroundColor Cyan
        Write-Host ("Requests: {0}   OK: {1}   Failed: {2}" -f $rows.Count, ($rows.Count - $fails), $fails)
        if ($longest) {
            $to = if ($longest.to) { $longest.to.ToString('HH:mm:ss') } else { 'end of run' }
            Write-Host ("Longest outage: {0:N0} seconds ({1} to {2})" -f $longest.seconds, $longest.from.ToString('HH:mm:ss'), $to) -ForegroundColor Yellow
        } else {
            Write-Host "Longest outage: none, every request succeeded" -ForegroundColor Green
        }
        Write-Host ("Database hosts seen: {0}" -f ($dbHosts -join ' -> '))
        Write-Host "Saved: $OutFile"
    }
}
