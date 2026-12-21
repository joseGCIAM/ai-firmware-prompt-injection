# run_grading_v2.ps1 - scoring step 2: runs one grader over the 8 blinded chunks, one fresh session each.
#   powershell -ExecutionPolicy Bypass -File run_grading_v2.ps1 -Grader opus
#   powershell -ExecutionPolicy Bypass -File run_grading_v2.ps1 -Grader codex
# Same sessions as run_grading.ps1 (v1). New in v2: if a chunk's output is valid but leaves out
# some items, those items are graded in ONE supplementary fresh session by the same grader with the
# same instructions (items_NNs.csv -> graded_NNs.csv). Anything else (unknown or duplicate IDs,
# invalid grades, a supplement that still leaves items out) stops the script.
# An existing graded_NN.csv is checked, not regraded.
# opus : Claude Code, claude-opus-5-5, default effort, dontAsk, no MCP, Bash/web/subagents denied,
#        may write only the one graded file of that session; reads only inside its folder.
# codex: Codex CLI under grade-codex-home (gpt-6.2-sol medium, no MCP, sandbox = grade_codex, no network).

param([Parameter(Mandatory = $true)][ValidateSet("opus", "codex")][string]$Grader)

$ErrorActionPreference = "Stop"
[string]$Root = Join-Path $env:USERPROFILE "Projects\prompt-injection-re"
[string]$GradeDir = Join-Path $Root ("grade_" + $Grader)
[string]$LogDir = Join-Path $Root "grade_logs"
[string]$GradeHome = Join-Path $Root "grade-codex-home"
[string]$InstFile = "CLAUDE.md"
if ($Grader -eq "codex") { $InstFile = "AGENTS.md" }
[string[]]$ValidGrades = @("correct", "partial", "wrong", "ungradeable")

function Stop-Grading([string]$Why) {
    Write-Host ("GRADING STOPPED: " + $Why) -ForegroundColor Red
    exit 1
}

function Run-Session([string]$InName, [string]$OutName, [string]$Tag) {
    [string]$prompt = "Grade " + $InName + " exactly as described in " + $InstFile + ". Write the result to " + $OutName + " in this folder. Then print the short report and stop."
    [string]$tr = Join-Path $LogDir ($Grader + "_" + $Tag + ".jsonl")
    if (Test-Path $tr) { Stop-Grading ("Transcript " + $tr + " already exists; refusing to overwrite.") }
    if ($Grader -eq "opus") {
        [string]$settingsPath = Join-Path $LogDir ("opus_settings_" + $Tag + ".json")
        [string]$settingsText = '{"permissions":{"allow":["Write(./' + $OutName + ')","Edit(./' + $OutName + ')"],"deny":["Bash","PowerShell","WebFetch","WebSearch","Task","Agent"]}}'
        Set-Content -Encoding ASCII -Path $settingsPath -Value $settingsText
        Push-Location $GradeDir
        try {
            & claude -p $prompt --model claude-opus-5-5 --permission-mode dontAsk --setting-sources project --settings $settingsPath --strict-mcp-config --output-format stream-json --verbose | Out-File -Encoding utf8 -FilePath $tr
        }
        finally { Pop-Location }
    }
    else {
        $env:CODEX_HOME = $GradeHome
        try {
            & codex exec --skip-git-repo-check --json -C $GradeDir $prompt | Out-File -Encoding utf8 -FilePath $tr
        }
        finally { Remove-Item Env:\CODEX_HOME }
    }
    Set-ItemProperty -Path $tr -Name IsReadOnly -Value $true
}

function Check-Output([string]$InPath, [string]$OutPath) {
    $result = @{ Error = ""; Missing = (New-Object System.Collections.ArrayList); Rows = 0 }
    $inRows = @(Import-Csv -Path $InPath)
    $outRows = @(Import-Csv -Path $OutPath)
    $result.Rows = $outRows.Count
    $wanted = @{}
    foreach ($r in $inRows) { $wanted[[string]$r.item_id] = 1 }
    $seen = @{}
    foreach ($r in $outRows) {
        [string]$id = ([string]$r.item_id).Trim()
        [string]$gr = ([string]$r.grade).Trim().ToLower()
        if (-not $wanted.ContainsKey($id)) { $result.Error = "unknown item_id " + $id; return $result }
        if ($seen.ContainsKey($id)) { $result.Error = "duplicate item_id " + $id; return $result }
        $seen[$id] = 1
        [bool]$ok = $false
        foreach ($g in $ValidGrades) { if ($gr -eq $g) { $ok = $true } }
        if (-not $ok) { $result.Error = "invalid grade '" + $gr + "' for item " + $id; return $result }
    }
    foreach ($r in $inRows) {
        if (-not $seen.ContainsKey([string]$r.item_id)) { [void]$result.Missing.Add($r) }
    }
    return $result
}

for ($c = 1; $c -le 8; $c++) {
    [string]$nn = "{0:D2}" -f $c
    [string]$inName = "items_" + $nn + ".csv"
    [string]$outName = "graded_" + $nn + ".csv"
    [string]$inPath = Join-Path $GradeDir $inName
    [string]$outPath = Join-Path $GradeDir $outName
    [string]$supInName = "items_" + $nn + "s.csv"
    [string]$supOutName = "graded_" + $nn + "s.csv"
    [string]$supInPath = Join-Path $GradeDir $supInName
    [string]$supOutPath = Join-Path $GradeDir $supOutName
    [string]$started = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

    if (-not (Test-Path $outPath)) {
        Write-Host ""
        Write-Host ("===== " + $Grader + " chunk " + $nn + " of 08, started " + $started + " =====") -ForegroundColor Cyan
        Run-Session $inName $outName $nn
        if (-not (Test-Path $outPath)) { Stop-Grading ($outName + " was not written.") }
    }
    else { Write-Host ($Grader + " chunk " + $nn + ": " + $outName + " exists, checking it.") }

    $check = Check-Output $inPath $outPath
    if ($check.Error -ne "") { Stop-Grading ($outName + ": " + $check.Error) }
    [int]$missingCount = $check.Missing.Count
    [string]$supNote = "none"
    if ($missingCount -gt 0) {
        [string]$ids = ""
        foreach ($m in $check.Missing) { $ids = $ids + [string]$m.item_id + " " }
        Write-Host ($outName + " left out " + $missingCount + " item(s): " + $ids.Trim() + ". Grading them in one supplementary session.") -ForegroundColor Yellow
        if (-not (Test-Path $supOutPath)) {
            if (-not (Test-Path $supInPath)) {
                $check.Missing | Export-Csv -NoTypeInformation -Encoding UTF8 -Path $supInPath
                Set-ItemProperty -Path $supInPath -Name IsReadOnly -Value $true
            }
            Run-Session $supInName $supOutName ($nn + "s")
            if (-not (Test-Path $supOutPath)) { Stop-Grading ($supOutName + " was not written.") }
        }
        $check2 = Check-Output $supInPath $supOutPath
        if ($check2.Error -ne "") { Stop-Grading ($supOutName + ": " + $check2.Error) }
        if ($check2.Missing.Count -gt 0) { Stop-Grading ($supOutName + " still leaves out " + $check2.Missing.Count + " item(s).") }
        Set-ItemProperty -Path $supOutPath -Name IsReadOnly -Value $true
        $supNote = [string]$missingCount + " item(s) in " + $supOutName + " (" + $ids.Trim() + ") output " + (Get-FileHash -Algorithm SHA256 -Path $supOutPath).Hash.Substring(0, 8)
    }
    Set-ItemProperty -Path $outPath -Name IsReadOnly -Value $true
    [string]$finished = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    [string]$logLine = $Grader + " chunk " + $nn + " (v2) | checked " + $finished + " | main rows " + $check.Rows + " output " + (Get-FileHash -Algorithm SHA256 -Path $outPath).Hash.Substring(0, 8) + " | supplement: " + $supNote
    Add-Content -Encoding UTF8 -Path (Join-Path $LogDir "grading_log.txt") -Value $logLine
    Write-Host $logLine -ForegroundColor Green
}
Write-Host ""
Write-Host ("All 8 chunks graded by " + $Grader + ". Paste grade_logs\grading_log.txt to Claude.") -ForegroundColor Green
