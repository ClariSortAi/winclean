#requires -Version 5.1
<#
winclean undo. Reverts the reversible changes of one run: startup entries, app startup
tasks, service start modes, scheduled tasks. Uninstalled software is NOT reinstalled
(results.json lists what was removed; reinstall from the vendor, winget or the Store).

  powershell.exe -NoProfile -ExecutionPolicy Bypass -File undo.ps1 -RunDir <runDir> [-DryRun]
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File undo.ps1 -Latest [-DryRun]
#>
param([string]$RunDir, [switch]$Latest, [switch]$DryRun)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
if ($Latest -and -not $RunDir) {
  $runs = Join-Path $env:LOCALAPPDATA 'winclean\runs'
  $d = Get-ChildItem -LiteralPath $runs -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'undo.json') } | Sort-Object Name -Descending | Select-Object -First 1
  if (-not $d) { Write-Output 'No run with undo records found.'; exit 1 }
  $RunDir = $d.FullName
}
$undoFile = Join-Path $RunDir 'undo.json'
if (-not (Test-Path -LiteralPath $undoFile)) { Write-Output "No undo.json in $RunDir"; exit 1 }
$acts = @((Read-WcJson $undoFile).actions)
if ($acts.Count -eq 0) { Write-Output 'Nothing to undo.'; exit 0 }
[array]::Reverse($acts)
$undoDir = Join-Path $RunDir ('undo-' + (Get-Date -Format 'HHmmss'))
New-Item -ItemType Directory -Force -Path $undoDir | Out-Null
$planPath = Join-Path $undoDir 'plan.json'
Write-WcJson ([ordered]@{ actions = $acts }) $planPath 6
Write-Output "Undoing $($acts.Count) changes from $RunDir"
$apply = Join-Path $PSScriptRoot 'apply.ps1'
if ($DryRun) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $apply -Plan $planPath -DryRun }
else { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $apply -Plan $planPath }
