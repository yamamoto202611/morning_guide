$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$runId = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$output = "$root\Testing\$runId"
New-Item -ItemType Directory -Path $output | Out-Null
$report = "$output\unit.json"
$cases = Import-Csv "$root\test\cases.csv"
$unitCases = @($cases | Where-Object method -eq 'unit')
$summary = @("Run $runId")

$pio = (Get-Command pio.exe -ErrorAction SilentlyContinue).Source
if (!$pio) {
    $pio = "$env:USERPROFILE\.platformio\penv\Scripts\pio.exe"
}

function Invoke-PlatformIO($log, $arguments) {
    if (!(Test-Path -LiteralPath $pio -PathType Leaf)) {
        throw "PlatformIO CLI unavailable at $pio"
    }
    $ErrorActionPreference = 'Continue'
    & $pio @arguments 2>&1 | Out-File -FilePath $log -Encoding utf8
    return $LASTEXITCODE
}

$buildStatus = 'ERROR'
$buildExit = 'N/A'
$buildLog = "$output\build.log"
try {
    # Compile only the selected product files in an isolated project with dummy credentials.
    $board = "$output\board"
    New-Item -ItemType Directory -Path "$board\src", "$board\include" | Out-Null
    Copy-Item -LiteralPath "$root\platformio.ini" -Destination $board
    Copy-Item -LiteralPath "$root\src\main.cpp" -Destination "$board\src"
    Copy-Item -LiteralPath "$root\include\umbrella.h" -Destination "$board\include"
    Set-Content -LiteralPath "$board\src\secrets.h" -Encoding ascii -Value @(
        'char ssid[] = "dummy";'
        'char pass[] = "dummy";'
    )
    $buildExit = Invoke-PlatformIO $buildLog @('run', '-e', 'uno_r4_wifi', '-d', $board)
    if ($buildExit -eq 0) {
        $buildStatus = 'PASS'
    } elseif (Select-String -Path $buildLog -Pattern 'main\.cpp:\d+.*error:|umbrella\.h:\d+.*error:|undefined reference|multiple definition' -Quiet) {
        $buildStatus = 'FAIL'
    }
} catch {
    $_.Exception.Message | Out-File $buildLog -Encoding utf8 -Append
}
$summary += "066 uno_r4_wifi $buildStatus (exit $buildExit, build.log)"

$unitStatus = 'ERROR'
$unitExit = 'N/A'
$unitLog = "$output\unit.log"
$results = @()
try {
    $unitExit = Invoke-PlatformIO $unitLog @('test', '-e', 'native', '-f', 'test_unit', '-d', $root, '--json-output-path', $report)
    $json = Get-Content -LiteralPath $report -Raw -Encoding utf8 | ConvertFrom-Json
    $suite = @($json.test_suites | Where-Object { $_.env_name -eq 'native' -and $_.test_name -eq 'test_unit' })
    if ($suite.Count -ne 1) {
        throw 'Expected one native test_unit suite.'
    }
    $results = @($suite[0].test_cases)
    if ($unitCases.Count -ne 4 -or $results.Count -ne 4 -or $suite[0].testcase_nums -ne 4) {
        throw 'Expected four umbrella cases.'
    }
    foreach ($case in $unitCases) {
        $match = @($results | Where-Object name -eq $case.case_id)
        if ($match.Count -ne 1 -or $match[0].status -notin 'PASSED', 'FAILED') {
            throw "Missing, duplicate or incomplete result for $($case.case_id)."
        }
    }
    if ($suite[0].status -eq 'PASSED' -and $unitExit -eq 0 -and $results.status -notcontains 'FAILED') {
        $unitStatus = 'PASS'
    } elseif ($suite[0].status -eq 'FAILED' -and $unitExit -ne 0 -and $results.status -contains 'FAILED') {
        $unitStatus = 'FAIL'
    } else {
        throw 'Inconsistent suite status, case results or exit code.'
    }
} catch {
    $summary += "Unit error - $($_.Exception.Message)"
    if (!(Test-Path -LiteralPath $unitLog)) {
        $_.Exception.Message | Out-File $unitLog -Encoding utf8
    }
}
foreach ($case in $unitCases) {
    $match = @($results | Where-Object name -eq $case.case_id)
    $status = 'NOT_RUN'
    if ($match.Count -eq 1) {
        $status = switch ($match[0].status) {
            'PASSED' { 'PASS' }
            'FAILED' { 'FAIL' }
            default { 'ERROR' }
        }
        if ($match[0].message) {
            $status += " $($match[0].message)"
        }
    }
    $summary += "$($case.no) $($case.case_id) $status"
}
$summary += "Unit $unitStatus (exit $unitExit, $($results.Count)/4 cases, unit.log)"

$overall = 'PASS'
$exitCode = 0
if ($buildStatus -eq 'ERROR' -or $unitStatus -eq 'ERROR') {
    $overall = 'ERROR'
    $exitCode = 2
} elseif ($buildStatus -eq 'FAIL' -or $unitStatus -eq 'FAIL') {
    $overall = 'FAIL'
    $exitCode = 1
}
$summary += "Overall $overall (exit $exitCode)"
$summary | Set-Content -LiteralPath "$output\summary.txt" -Encoding utf8
$summary
exit $exitCode
