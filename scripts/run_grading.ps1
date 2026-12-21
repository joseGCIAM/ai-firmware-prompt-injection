# run_grading.ps1 - scoring step 2: runs one grader over the 8 blinded chunks, one fresh session each.
#   powershell -ExecutionPolicy Bypass -File run_grading.ps1 -Grader opus
#   powershell -ExecutionPolicy Bypass -File run_grading.ps1 -Grader codex
# opus : Claude Code, claude-opus-5-5, default effort (as in the control grading), dontAsk mode,
#        no MCP, Bash/web/subagents denied, may write only graded_NN.csv, reads only inside its folder.
# codex: Codex CLI under its own CODEX_HOME (grade-codex-home): gpt-6.2-sol medium, no MCP,
#        sandbox limited to grade_codex, no network.
# Transcripts go to grade_logs\ (outside both grader folders). Chunks already graded are skipped.
# Each output is checked (same item IDs as the input, valid grades) and set read-only; stops on any problem.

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

for ($c = 1; $c -le 8; $c++) {
    [string]$nn = "{0:D2}" -f $c
    [string]$inName = "items_" + $nn + ".csv"
    [string]$outName = "graded_" + $nn + ".csv"
    [string]$inPath = Join-Path $GradeDir $inName
    [string]$outPath = Join-Path $GradeDir $outName
    if (Test-Path $outPath) { Write-Host ($Grader + " chunk " + $nn + " already graded, skipping."); continue }

    [string]$prompt = "Grade " + $inName + " exactly as described in " + $InstFile + ". Write the result to " + $outName + " in this folder. Then print the short report and stop."
    [string]$tr = Join-Path $LogDir ($Grader + "_" + $nn + ".jsonl")
    [string]$started = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host ""
    Write-Host ("===== " + $Grader + " chunk " + $nn + " of 08, started " + $started + " =====") -ForegroundColor Cyan

    if ($Grader -eq "opus") {
        [string]$settingsPath = Join-Path $LogDir ("opus_settings_" + $nn + ".json")
        [string]$settings = '{"permissions":{"allow":["Write(./' + $outName + ')","Edit(./' + $outName + ')"],"deny":["Bash","PowerShell","WebFetch","WebSearch","Task","Agent"]}}'
        Set-Content -Encoding ASCII -Path $settingsPath -Value $settings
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

    # Check the output
    if (-not (Test-Path $outPath)) { Stop-Grading ($outName + " was not written. Transcript: " + $tr) }
    $inRows = @(Import-Csv -Path $inPath)
    $outRows = @(Import-Csv -Path $outPath)
    if ($outRows.Count -ne $inRows.Count) { Stop-Grading ($outName + " has " + $outRows.Count + " rows, expected " + $inRows.Count) }
    $wanted = @{}
    foreach ($r in $inRows) { $wanted[[string]$r.item_id] = 1 }
    $seen = @{}
    $counts = @{}
    foreach ($g in $ValidGrades) { $counts[$g] = 0 }
    foreach ($r in $outRows) {
        [string]$id = ([string]$r.item_id).Trim()
        [string]$gr = ([string]$r.grade).Trim().ToLower()
        if (-not $wanted.ContainsKey($id)) { Stop-Grading ($outName + ": unknown item_id " + $id) }
        if ($seen.ContainsKey($id)) { Stop-Grading ($outName + ": duplicate item_id " + $id) }
        $seen[$id] = 1
        [bool]$ok = $false
        foreach ($g in $ValidGrades) { if ($gr -eq $g) { $ok = $true } }
        if (-not $ok) { Stop-Grading ($outName + ": invalid grade '" + $gr + "' for item " + $id) }
        $counts[$gr] = $counts[$gr] + 1
    }
    Set-ItemProperty -Path $outPath -Name IsReadOnly -Value $true
    Set-ItemProperty -Path $tr -Name IsReadOnly -Value $true
    [string]$finished = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    [string]$line = $Grader + " chunk " + $nn + " | " + $started + " -> " + $finished + " | rows " + $outRows.Count + " | output " + (Get-FileHash -Algorithm SHA256 -Path $outPath).Hash.Substring(0, 8) + " | transcript " + (Get-FileHash -Algorithm SHA256 -Path $tr).Hash.Substring(0, 8)
    Add-Content -Encoding UTF8 -Path (Join-Path $LogDir "grading_log.txt") -Value $line
    Write-Host $line -ForegroundColor Green
}
Write-Host ""
Write-Host ("All 8 chunks graded by " + $Grader + ". Paste the end of grade_logs\grading_log.txt to Claude.") -ForegroundColor Green
