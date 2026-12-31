$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$runId = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$resultDir = Join-Path $root "Testing\$runId"
$output = Join-Path $root "Testing\.pending\$runId"
$core = Join-Path $root 'Testing\pio-core'
$nativeDir = Join-Path $output 'native-build'
$pio = "$HOME\.platformio\penv\Scripts\pio.exe"
$reasonKey = [object]::new()

function New-Stage($log) {
    [pscustomobject]@{
        status = 'ERROR'
        exitCode = $null
        elapsedMs = $null
        log = $log
        error = $null
        stdoutChars = $null
        stderrChars = $null
    }
}

function Stop-Evaluation([string]$reason) {
    # Only harness-defined diagnostics may cross the exception boundary as text.
    $failure = [InvalidOperationException]::new()
    $failure.Data[$reasonKey] = $reason
    throw $failure
}

function Assert-Dependencies($packages, $files) {
    # Check the local installation before PlatformIO can try to fetch missing packages.
    foreach ($package in $packages) {
        $metadata = Join-Path $core "$package\.piopm"
        if (!(Test-Path -LiteralPath $metadata -PathType Leaf)) {
            Stop-Evaluation "Missing PlatformIO package: $package"
        }
    }
    foreach ($file in $files) {
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) {
            Stop-Evaluation "Missing dependency: $([IO.Path]::GetFileName($file))"
        }
    }
}

function Format-EvaluationError([System.Exception]$exception, [string]$file) {
    if ($exception.Data.Contains($reasonKey)) { return $exception.Data[$reasonKey] }
    $details = @("Timestamp=$([DateTimeOffset]::Now.ToString('o'))")
    if ($file) {
        # Do not include profile names, absolute paths or command arguments.
        $target = if ($file -eq $pio) { '<profile>\.platformio\penv\Scripts\pio.exe' }
                  elseif ($file -eq "$nativeDir\native\program.exe") { 'native-build\native\program.exe' }
                  else { '[redacted]' }
        $details += 'Process.Start failed', "FilePath=$target"
    }
    $label = 'Exception'
    while ($exception) {
        $details += "$label.Type=$($exception.GetType().FullName)"
        $details += ('{0}.HResult=0x{1:X8}' -f $label, $exception.HResult)

        # Exception text can contain arguments or credentials. Use only trusted messages.
        $message = '[redacted]'
        if ($exception -is [System.ComponentModel.Win32Exception]) {
            $code = $exception.NativeErrorCode
            $details += "$label.NativeErrorCode=$code"
            $message = [System.ComponentModel.Win32Exception]::new($code).Message
        } elseif ($file -and $exception.Message -ceq 'Process.Start returned false.') {
            $message = 'Process.Start returned false.'
        } elseif ($file -and $exception -is [System.Management.Automation.MethodInvocationException]) {
            $message = 'Process.Start() invocation failed.'
        }
        $details += "$label.Message=$message"
        $exception = $exception.InnerException
        $label += '.InnerException'
    }
    return $details -join ' | '
}

function Set-EvaluationEnvironment($envVars, $directory, $buildDir) {
    # Rebuild only the child's environment. PlatformIO passes it on to SCons and GCC.
    $envVars.Clear()
    $system = [Environment]::SystemDirectory
    $envVars['SystemRoot'] = [IO.Path]::GetDirectoryName($system)
    $envVars['WINDIR'] = $envVars['SystemRoot']
    $envVars['COMSPEC'] = "$system\cmd.exe"
    $envVars['PATHEXT'] = '.COM;.EXE;.BAT;.CMD'
    $envVars['PATH'] = "C:\msys64\ucrt64\bin;$system;$($envVars['SystemRoot'])"
    $envVars['USERPROFILE'] = $output
    $envVars['PLATFORMIO_SRC_DIR'] = "$directory\src"
    $envVars['PLATFORMIO_INCLUDE_DIR'] = "$directory\include"
    $envVars['PLATFORMIO_TEST_DIR'] = "$directory\test"
    $envVars['PLATFORMIO_CORE_DIR'] = $core
    $envVars['PLATFORMIO_PLATFORMS_DIR'] = "$core\platforms"
    $envVars['PLATFORMIO_PACKAGES_DIR'] = "$core\packages"
    $envVars['PLATFORMIO_LIBDEPS_DIR'] = "$core\libdeps"
    $envVars['PLATFORMIO_BUILD_DIR'] = $buildDir
    $envVars['PLATFORMIO_DISABLE_UPGRADE_CHECK'] = 'true'
    $envVars['PLATFORMIO_SETTING_ENABLE_TELEMETRY'] = 'false'
    $envVars['PYTHONDONTWRITEBYTECODE'] = '1'
    $envVars['PYTHONNOUSERSITE'] = '1'
    $envVars['TEMP'] = $output
    $envVars['TMP'] = $output
    $envVars['TMPDIR'] = $output
    $envVars['HTTP_PROXY'] = 'http://127.0.0.1:1'
    $envVars['HTTPS_PROXY'] = $envVars['HTTP_PROXY']
    $envVars['ALL_PROXY'] = $envVars['HTTP_PROXY']
    $envVars['NO_PROXY'] = ''
}

function Invoke-EvaluationProcess($stage, $file, $arguments, $directory, $buildDir, $timeoutMs = 0) {
    $process = [System.Diagnostics.Process]::new()
    $start = $process.StartInfo
    $start.FileName = $file
    $start.Arguments = $arguments
    $start.WorkingDirectory = $directory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    Set-EvaluationEnvironment $start.EnvironmentVariables $directory $buildDir

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        try {
            if (!$process.Start()) { throw 'Process.Start returned false.' }
        } catch {
            Stop-Evaluation (Format-EvaluationError $_.Exception $start.FileName)
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $timedOut = $false
        if ($timeoutMs -gt 0) {
            $remaining = [Math]::Max(0, $timeoutMs - [int]$timer.ElapsedMilliseconds)
            $timedOut = !$process.WaitForExit($remaining)
            if ($timedOut -and !$process.HasExited) { $process.Kill() }
        }
        $process.WaitForExit()
        $timer.Stop()
        $stage.exitCode = $process.ExitCode
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $stage.stdoutChars = $stdout.Length
        $stage.stderrChars = $stderr.Length
        if ($timedOut) { Stop-Evaluation "Test timed out after $timeoutMs ms" }
        if ($timeoutMs -gt 0 -and $stderr.Trim()) { Stop-Evaluation 'Unexpected test stderr. See unit.log.' }
        # Keep raw streams in memory for classification only.
        return [pscustomobject]@{ stdout = $stdout; stderr = $stderr }
    } finally {
        $stage.elapsedMs = $timer.ElapsedMilliseconds
        $process.Dispose()
    }
}

function Get-BuildError($streams) {
    # Apply the original compiler/linker rules to both raw streams, without logging the lines.
    foreach ($text in $streams.stdout, $streams.stderr) {
        if ($text -match '(?<source>(?:test_)?main\.cpp|remaining_time\.h|umbrella\.h):(?<line>\d+)[^\r\n]*error:|(?<link>undefined reference|multiple definition)') {
            if ($Matches.link) { return "Link error: $($Matches.link)" }
            $location = $Matches.source
            $number = $Matches.line
            if ($number -cmatch '\A[0-9]{1,7}\z') { $location += ":$number" }
            return "Compile error in $location"
        }
    }
}

function Read-UnityResults($stdout, $unit) {
    $lines = @($stdout -split '\r?\n' | Where-Object { $_.Trim() })
    $expected = [hashtable]::new([StringComparer]::Ordinal)
    foreach ($case in $unit.cases) { $expected.Add($case.case_id, $case) }

    # Match the case ID after the source path and line number, including Windows drive letters.
    $casePattern = '^(?:[A-Za-z]:)?[^:]+:\d+:(?<id>[^:]+):(?<status>PASS|FAIL|IGNORE)(?::(?<message>.*))?$'
    $index = 0
    while ($index -lt $lines.Count -and $lines[$index] -cmatch $casePattern) {
        $id = $Matches.id
        if (!$expected.ContainsKey($id)) { Stop-Evaluation "Unexpected case at result $($index + 1)." }
        $case = $expected[$id]
        if ($case.status -ne 'NOT_RUN') { Stop-Evaluation "Duplicate case at result $($index + 1)." }
        if ($Matches.status -eq 'IGNORE') { Stop-Evaluation "Ignored case at result $($index + 1)." }
        $case.status = $Matches.status
        $case.message = $Matches.message
        $unit.executed++
        if ($case.status -eq 'PASS') { $unit.passed++ }
        $index++
    }

    if ($unit.executed -eq 0) { Stop-Evaluation 'No Unity test results.' }
    $missing = @($unit.cases | Where-Object status -eq 'NOT_RUN')
    if ($missing.Count) { Stop-Evaluation "Missing cases: $($missing.Count). See NOT_RUN entries." }
    if ($lines.Count -ne $index + 3 -or $lines[$index] -cnotmatch '^-+$' -or
        $lines[$index + 1] -cnotmatch '^(\d+) Tests (\d+) Failures (\d+) Ignored\s*$') {
        Stop-Evaluation 'Invalid or incomplete Unity summary.'
    }
    $failures = $unit.executed - $unit.passed
    $verdict = if ($failures) { 'FAIL' } else { 'OK' }
    # UnityEnd returns the number of failures.
    if ([int]$Matches[1] -ne $unit.executed -or [int]$Matches[2] -ne $failures -or
        [int]$Matches[3] -ne 0 -or $lines[$index + 2] -cne $verdict -or $unit.exitCode -ne $failures) {
        Stop-Evaluation 'Inconsistent Unity results, summary or exit code.'
    }
    if ($failures) { return 'FAIL' }
    return 'PASS'
}

function Format-Stage($name, $stage) {
    $code = if ($null -eq $stage.exitCode) { 'N/A' } else { $stage.exitCode }
    $time = if ($null -eq $stage.elapsedMs) { 'N/A' } else { "$($stage.elapsedMs) ms" }
    $line = "$name $($stage.status) (exit $code, $time, $($stage.log))"
    if ($stage.error) { $line += " $($stage.error)" }
    return $line
}

function ConvertTo-ReportCase($case) {
    # IDs come from the managed CSV. Unity assertion text can contain actual input values.
    $no = if ($case.no -cmatch '\A[0-9]{1,6}\z') { $case.no } else { '[redacted]' }
    $id = if ($case.case_id -cmatch '\A[A-Za-z_][A-Za-z0-9_]{0,127}\z') { $case.case_id } else { '[redacted]' }
    $message = if ($case.message) {
        switch -CaseSensitive ($case.message.Trim()) {
            'Expected TRUE Was FALSE' { 'Expected TRUE Was FALSE' }
            'Expected FALSE Was TRUE' { 'Expected FALSE Was TRUE' }
            default { '[redacted]' }
        }
    }
    [pscustomobject]@{ no = $no; case_id = $id; status = $case.status; message = $message }
}

function Write-EvaluationFile([string]$name, [string[]]$lines) {
    try {
        [IO.File]::WriteAllLines("$output\$name", $lines, [Text.Encoding]::UTF8)
    } catch {
        Stop-Evaluation "Failed to save $name. $(Format-EvaluationError $_.Exception)"
    }
}

function Save-Evaluation($arduino, $native, $unit) {
    # Project raw Unity results into a separate report before serialization or display.
    $unit = $unit.PSObject.Copy()
    $unit.cases = @(foreach ($case in $unit.cases) { ConvertTo-ReportCase $case })
    $caseLines = @(foreach ($case in $unit.cases) {
        "$($case.no) $($case.case_id) $($case.status) $($case.message)".TrimEnd()
    })
    $stages = @($arduino, $native, $unit)
    $overall = 'PASS'
    $exitCode = 0
    if ($stages.status -contains 'ERROR') {
        $overall = 'ERROR'
        $exitCode = 2
    } elseif ($stages.status -contains 'FAIL') {
        $overall = 'FAIL'
        $exitCode = 1
    }
    $report = [ordered]@{
        runId = $runId
        arduino = $arduino
        nativeBuild = $native
        unit = $unit
        overall = $overall
        exitCode = $exitCode
    }
    $summary = @("Run $runId")
    $names = @('066 uno_r4_wifi', 'Native build', "Unit ($($unit.executed)/$($unit.planned) cases, $($unit.passed) passed)")
    for ($i = 0; $i -lt $stages.Count; $i++) {
        $stage = $stages[$i]
        $line = Format-Stage $names[$i] $stage
        $log = @($line)
        if ($null -ne $stage.stdoutChars) {
            $log += "stdoutChars=$($stage.stdoutChars) stderrChars=$($stage.stderrChars)"
        }
        if ($stage -eq $unit) {
            $log += $caseLines
            $summary += $caseLines
        }
        $summary += $line
        Write-EvaluationFile $stage.log $log
    }
    $summary += "Overall $overall (exit $exitCode)"
    Write-EvaluationFile 'unit.json' ($report | ConvertTo-Json -Depth 6)
    Write-EvaluationFile 'summary.txt' $summary

    # Publish all five files together on the same volume. Never expose a partial run as final.
    try {
        [IO.Directory]::Move($output, $resultDir)
    } catch {
        Stop-Evaluation "Failed to publish results. $(Format-EvaluationError $_.Exception)"
    }
    return [pscustomobject]@{ summary = $summary; exitCode = $exitCode }
}

try {
    if (Test-Path -LiteralPath $resultDir) { Stop-Evaluation 'Result directory already exists.' }
    New-Item -ItemType Directory -Path $output | Out-Null
    $arduino = New-Stage 'build.log'
    $native = New-Stage 'native-build.log'
    $unit = New-Stage 'unit.log'
    $unit | Add-Member -NotePropertyMembers @{ planned = 0; executed = 0; passed = 0; cases = @() }

    try {
        # Compile only the selected product files in an isolated project with dummy credentials.
        $board = "$output\board"
        Assert-Dependencies @(
            'platforms\renesas-ra', 'packages\tool-scons', 'packages\tool-bossac'
            'packages\toolchain-gccarmnoneeabi', 'packages\framework-arduinorenesas-uno'
            'libdeps\uno_r4_wifi\NTPClient', 'libdeps\uno_r4_wifi\ArduinoHttpClient'
            'libdeps\uno_r4_wifi\ArduinoJson', 'libdeps\uno_r4_wifi\ArduinoBLE'
            'libdeps\uno_r4_wifi\Arduino_SpiNINA', 'libdeps\uno_r4_wifi\ArduinoGraphics'
        ) @(
            $pio, "$core\packages\tool-scons\scons.py", "$core\platforms\renesas-ra\builder\main.py"
            "$core\packages\toolchain-gccarmnoneeabi\bin\arm-none-eabi-g++.exe"
            "$core\packages\framework-arduinorenesas-uno\variants\UNOWIFIR4\libs\libfsp.a"
        )
        New-Item -ItemType Directory -Path "$board\src", "$board\include" | Out-Null
        Copy-Item -LiteralPath "$root\platformio.ini" -Destination $board
        Copy-Item -LiteralPath "$root\src\main.cpp" -Destination "$board\src"
        Copy-Item -LiteralPath "$root\include\remaining_time.h" -Destination "$board\include"
        Copy-Item -LiteralPath "$root\include\umbrella.h" -Destination "$board\include"
        Set-Content -LiteralPath "$board\src\secrets.h" -Encoding ascii -Value @(
            'char ssid[] = "dummy";'
            'char pass[] = "dummy";'
        )
        $boardBuild = "$board\.pio\build"
        $build = Invoke-EvaluationProcess $arduino $pio 'run -e uno_r4_wifi' $board $boardBuild
        if ($arduino.exitCode -eq 0) {
            if (!(Test-Path -LiteralPath "$boardBuild\uno_r4_wifi\firmware.elf" -PathType Leaf)) {
                Stop-Evaluation 'Arduino firmware was not generated.'
            }
            $arduino.status = 'PASS'
        } else {
            $arduino.error = Get-BuildError $build
            if (!$arduino.error) { Stop-Evaluation 'Arduino build failed without a recognized product error.' }
            $arduino.status = 'FAIL'
        }
    } catch {
        $arduino.error = Format-EvaluationError $_.Exception
    }

    try {
        $cases = @(Import-Csv -LiteralPath "$root\test\cases.csv" -Encoding UTF8 | Where-Object method -eq 'unit')
        $unit.planned = $cases.Count
        if (!$cases.Count) { Stop-Evaluation 'No unit cases in cases.csv.' }
        $ids = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $unit.cases = @(foreach ($case in $cases) {
            if (!$case.no -or [string]::IsNullOrWhiteSpace($case.case_id)) {
                Stop-Evaluation 'Missing unit number or case_id in cases.csv.'
            }
            if (!$ids.Add($case.case_id)) { Stop-Evaluation 'Duplicate case_id in cases.csv.' }
            [pscustomobject]@{ no = $case.no; case_id = $case.case_id; status = 'NOT_RUN'; message = $null }
        })

        Assert-Dependencies @('platforms\native', 'packages\tool-scons', 'libdeps\native\Unity') @(
            $pio, "$core\packages\tool-scons\scons.py", "$core\platforms\native\builder\main.py"
            "$core\libdeps\native\Unity\src\unity.c", "$core\libdeps\native\Unity\src\unity.h"
            'C:\msys64\ucrt64\bin\gcc.exe', 'C:\msys64\ucrt64\bin\g++.exe'
        )
        # A new directory prevents a stale executable from satisfying the build check.
        New-Item -ItemType Directory -Path $nativeDir | Out-Null
        $build = Invoke-EvaluationProcess $native $pio 'test -e native -f test_unit --without-testing' $root $nativeDir
        if ($native.exitCode -ne 0) {
            $diagnostic = Get-BuildError $build
            Stop-Evaluation "Native build failed. $diagnostic".TrimEnd()
        }
        $program = Get-Item -LiteralPath "$nativeDir\native\program.exe"
        if ($program.PSIsContainer -or !$program.Length -or $program.LinkType) {
            Stop-Evaluation 'Invalid native program.exe.'
        }
        $native.status = 'PASS'
    } catch {
        $native.error = Format-EvaluationError $_.Exception
        $unit.error = 'Tests not run because native preparation or build failed.'
    }

    if ($native.status -eq 'PASS') {
        try {
            $test = Invoke-EvaluationProcess $unit $program.FullName '' $root $nativeDir 60000
            $unit.status = Read-UnityResults $test.stdout $unit
        } catch {
            $unit.error = Format-EvaluationError $_.Exception
        }
    }

    $result = Save-Evaluation $arduino $native $unit
    $result.summary
    exit $result.exitCode
} catch {
    Write-Output "Run $runId - Overall ERROR (exit 2): $(Format-EvaluationError $_.Exception)"
    exit 2
}
