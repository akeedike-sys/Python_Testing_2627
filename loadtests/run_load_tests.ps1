[CmdletBinding()]
param(
    [int]$Port = 5050,
    [int]$DurationSeconds = 60,
    [int]$SpawnRate = 5,
    [int[]]$Levels = @(10, 25, 50, 100),
    [double]$MaxErrorPercent = 10.0,
    [string[]]$Scenarios = @("public", "auth", "booking")
)

$ErrorActionPreference = "Stop"

$ScriptDir = $PSScriptRoot
$ProjectRoot = Split-Path -Parent $ScriptDir
$DataDir = Join-Path $ScriptDir "data"
$ResultsDir = Join-Path $ScriptDir "results"
$LocustFile = Join-Path $ProjectRoot "locustfile.py"
$ServerFile = Join-Path $ProjectRoot "server.py"

$PythonExe = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
if (-not (Test-Path -LiteralPath $PythonExe)) {
    $PythonExe = "python"
}

$ScenarioUserClass = @{
    "public"  = "PublicUser"
    "auth"    = "AuthUser"
    "booking" = "BookingUser"
}

if (-not (Test-Path -LiteralPath $DataDir)) {
    throw "Fixtures introuvables: $DataDir"
}
if (-not (Test-Path -LiteralPath $LocustFile)) {
    throw "locustfile introuvable: $LocustFile"
}
if (-not (Test-Path -LiteralPath $ServerFile)) {
    throw "server.py introuvable: $ServerFile"
}
if (-not (Test-Path -LiteralPath $ResultsDir)) {
    New-Item -ItemType Directory -Path $ResultsDir -Force | Out-Null
}

function Start-FlaskServer {
    param(
        [string]$Scenario,
        [int]$Users
    )

    $logFile = Join-Path $ResultsDir ("server_{0}_{1}u.out.log" -f $Scenario, $Users)
    $errFile = Join-Path $ResultsDir ("server_{0}_{1}u.err.log" -f $Scenario, $Users)

    $process = Start-Process `
        -FilePath $PythonExe `
        -ArgumentList @(
            "-m", "flask",
            "--app", "`"$ServerFile`"",
            "run",
            "--port", "$Port",
            "--no-reload"
        ) `
        -WorkingDirectory $DataDir `
        -PassThru `
        -WindowStyle Hidden `
        -RedirectStandardOutput $logFile `
        -RedirectStandardError $errFile

    $baseUrl = "http://127.0.0.1:$Port/"
    $ready = $false
    for ($attempt = 0; $attempt -lt 40; $attempt++) {
        Start-Sleep -Milliseconds 500
        try {
            $response = Invoke-WebRequest -Uri $baseUrl -UseBasicParsing -TimeoutSec 2
            if ($response.StatusCode -eq 200) {
                $ready = $true
                break
            }
        } catch {
            if ($process.HasExited) {
                break
            }
        }
    }

    if (-not $ready) {
        if (-not $process.HasExited) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        }
        throw "Le serveur Flask n'a pas demarre (port $Port). Voir $errFile"
    }

    return $process
}

function Get-AggregatedErrorPercent {
    param([string]$StatsCsv)

    if (-not (Test-Path -LiteralPath $StatsCsv)) {
        return $null
    }

    $rows = Import-Csv -LiteralPath $StatsCsv
    $aggregated = $rows | Where-Object { $_.Name -eq "Aggregated" } | Select-Object -First 1
    if (-not $aggregated) {
        return $null
    }

    $requests = [double]$aggregated."Request Count"
    $failures = [double]$aggregated."Failure Count"
    if ($requests -le 0) {
        return 100.0
    }
    return (100.0 * $failures / $requests)
}

function Get-BookingState {
    param([string]$BaseUrl)

    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Invoke-WebRequest -Uri ($BaseUrl + "showSummary") -Method Post -Body @{ email = "loadtest@example.com" } -WebSession $session -UseBasicParsing -TimeoutSec 5 | Out-Null
    $bookPage = Invoke-WebRequest -Uri ($BaseUrl + "book/Load%20Test%20Festival/Load%20Test%20Club") -WebSession $session -UseBasicParsing -TimeoutSec 5
    $pointsPage = Invoke-WebRequest -Uri ($BaseUrl + "points") -WebSession $session -UseBasicParsing -TimeoutSec 5

    $stock = $null
    $points = $null

    $stockMatch = [regex]::Match($bookPage.Content, 'availability-number">\s*([0-9]+)')
    if ($stockMatch.Success) { $stock = [long]$stockMatch.Groups[1].Value }

    $pointsMatch = [regex]::Match($pointsPage.Content, 'Load Test Club</td>\s*<td>([0-9]+)</td>')
    if ($pointsMatch.Success) { $points = [long]$pointsMatch.Groups[1].Value }

    return [pscustomobject]@{ Stock = $stock; Points = $points }
}

function Get-PurchaseCounts {
    param([string]$LogFile)

    $accepted = 0
    $refused = 0
    $other = 0

    if (Test-Path -LiteralPath $LogFile) {
        $matches = Select-String -Path $LogFile -Pattern 'POST /purchasePlaces HTTP/1\.1" (\d{3})'
        foreach ($match in $matches) {
            $code = $match.Matches[0].Groups[1].Value
            switch ($code) {
                "200" { $accepted++ }
                "302" { $refused++ }
                default { $other++ }
            }
        }
    }

    return [pscustomobject]@{ Accepted = $accepted; Refused = $refused; Other = $other }
}

$BookingStateRows = @()

Write-Host "Projet      : $ProjectRoot"
Write-Host "Fixtures    : $DataDir"
Write-Host "Resultats   : $ResultsDir"
Write-Host "Python      : $PythonExe"
Write-Host "Port        : $Port"
Write-Host "Duree       : $DurationSeconds s / palier"
Write-Host "Spawn rate  : $SpawnRate u/s"
Write-Host "Paliers     : $($Levels -join ', ')"
Write-Host "Erreur max  : $MaxErrorPercent %"
Write-Host "Scenarios   : $($Scenarios -join ', ')"
Write-Host ""

foreach ($scenario in $Scenarios) {
    if (-not $ScenarioUserClass.ContainsKey($scenario)) {
        Write-Warning "Scenario inconnu ignore: $scenario"
        continue
    }

    $userClass = $ScenarioUserClass[$scenario]
    Write-Host "===== SCENARIO $scenario ($userClass) ====="

    foreach ($level in $Levels) {
        Write-Host "--- Palier $level utilisateurs ---"
        $serverProcess = $null
        $stateBefore = $null
        $stateAfter = $null
        $errFile = Join-Path $ResultsDir ("server_{0}_{1}u.err.log" -f $scenario, $level)
        try {
            $serverProcess = Start-FlaskServer -Scenario $scenario -Users $level
            $baseUrl = "http://127.0.0.1:$Port/"

            if ($scenario -eq "booking") {
                $stateBefore = Get-BookingState -BaseUrl $baseUrl
                Write-Host ("  Etat initial : stock={0}, points={1}" -f $stateBefore.Stock, $stateBefore.Points)
            }

            $prefix = Join-Path $ResultsDir ("{0}_{1}u" -f $scenario, $level)
            $locustArgs = @(
                "-m", "locust",
                "-f", $LocustFile,
                $userClass,
                "--headless",
                "-u", "$level",
                "-r", "$SpawnRate",
                "-t", ("{0}s" -f $DurationSeconds),
                "--host", "http://127.0.0.1:$Port",
                "--csv", $prefix,
                "--only-summary"
            )

            & $PythonExe @locustArgs
            $locustExit = $LASTEXITCODE

            if ($scenario -eq "booking") {
                $stateAfter = Get-BookingState -BaseUrl $baseUrl
                Write-Host ("  Etat final   : stock={0}, points={1}" -f $stateAfter.Stock, $stateAfter.Points)
            }
        } finally {
            if ($serverProcess -and -not $serverProcess.HasExited) {
                Stop-Process -Id $serverProcess.Id -Force -ErrorAction SilentlyContinue
                Start-Sleep -Milliseconds 500
            }
        }

        if ($scenario -eq "booking" -and $stateBefore -and $stateAfter) {
            $counts = Get-PurchaseCounts -LogFile $errFile
            $expectedStock = $stateBefore.Stock - $counts.Accepted
            $expectedPoints = $stateBefore.Points - $counts.Accepted

            $row = [pscustomobject]@{
                Level         = $level
                InitialStock  = $stateBefore.Stock
                FinalStock    = $stateAfter.Stock
                Accepted      = $counts.Accepted
                Refused       = $counts.Refused
                OtherStatus   = $counts.Other
                ExpectedStock = $expectedStock
                StockDelta    = ($stateAfter.Stock - $expectedStock)
                InitialPoints = $stateBefore.Points
                FinalPoints   = $stateAfter.Points
                ExpectedPoints = $expectedPoints
                PointsDelta   = ($stateAfter.Points - $expectedPoints)
            }
            $BookingStateRows += $row

            Write-Host ("  Reservations : acceptees={0}, refusees(302)={1}, autres={2}" -f $counts.Accepted, $counts.Refused, $counts.Other)
            Write-Host ("  Coherence    : StockDelta={0}, PointsDelta={1}" -f $row.StockDelta, $row.PointsDelta)
        }

        if ($locustExit -ne 0) {
            Write-Warning "Locust a echoue (code $locustExit) au palier $level. Arret du scenario $scenario."
            break
        }

        $statsCsv = "{0}_stats.csv" -f $prefix
        $errorPercent = Get-AggregatedErrorPercent -StatsCsv $statsCsv
        if ($null -ne $errorPercent) {
            Write-Host ("Erreur agregee: {0:N2} %" -f $errorPercent)
            if ($errorPercent -gt $MaxErrorPercent) {
                Write-Warning "Taux d'erreur $errorPercent % > $MaxErrorPercent %. Arret de la montee en charge du scenario $scenario."
                break
            }
        }

        Start-Sleep -Seconds 2
    }
}

if ($BookingStateRows.Count -gt 0) {
    $bookingCsv = Join-Path $ResultsDir "booking_state.csv"
    $BookingStateRows | Export-Csv -LiteralPath $bookingCsv -NoTypeInformation -Encoding UTF8
    Write-Host ""
    Write-Host "Resume reservations: $bookingCsv"
}

Write-Host ""
Write-Host "Termine. Resultats CSV dans: $ResultsDir"
