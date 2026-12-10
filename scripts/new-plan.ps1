#requires -Version 5.1
<#
winclean new-plan. READ ONLY apart from writing plan.json into the run directory.
Turns a short list of approved names into a plan.json with the exact registry keys,
package names and startup locations copied from inventory.json, so nothing is retyped.

  powershell.exe -NoProfile -ExecutionPolicy Bypass -File new-plan.ps1 -RunDir <runDir> -Spec <runDir>\spec.json

spec.json (every key optional; names are exact, case-insensitive):
{
  "restorePoint": true,
  "startup":  ["Grammarly", "MSTeams_8wekyb3d8bbwe / TeamsTfwStartupTask"],   // the "entry" column of STARTUP ITEMS
  "services": ["Apple Mobile Device Service"],                                  // service name
  "tasks":    ["\\GoogleUserPEH\\RunPlatformExperienceHelper_Metrics"],         // full path as listed
  "win32":    ["Blender", { "name": "DbSchema 10.3.0", "interactive": true }],
  "appx":     ["Microsoft.BingNews"],                                           // package name, not the friendly name
  "cleanup":  ["user-temp", { "target": "windows-temp", "ageDays": 2 }],
  "tweaks":   ["suggestions-off", "edge-resident-off"],                         // ids from common.ps1 $WcTweaks
  "backgroundApps": ["Microsoft.YourPhone"]                                     // package name: background permission -> Never
}
Prints UNRESOLVED / AMBIGUOUS lines for names it could not place; those are left out.
#>
param([Parameter(Mandatory = $true)][string]$RunDir, [Parameter(Mandatory = $true)][string]$Spec, [string]$Out)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$inv = Read-WcJson (Join-Path $RunDir 'inventory.json')
$sp = Read-WcJson $Spec
if (-not $Out) { $Out = Join-Path $RunDir 'plan.json' }
$actions = New-Object System.Collections.Generic.List[object]
$problems = 0
function Get-Name($item) { if ($item -is [string]) { $item } elseif ($item.PSObject.Properties['name']) { $item.name } else { $item.target } }
function Copy-Extras($item, $action) { if ($item -isnot [string]) { foreach ($p in $item.PSObject.Properties) { if (@('name', 'target') -notcontains $p.Name) { $action[$p.Name] = $p.Value } } } }

if ($sp.restorePoint) { $o = [ordered]@{ type = 'restore-point' }; [void]$actions.Add($o) }

foreach ($item in @($sp.startup)) {
  if (-not $item) { continue }
  $n = Get-Name $item
  $m = @($inv.startup | Where-Object { $_.name -eq $n -and $_.enabled })
  if ($m.Count -eq 0) { Write-Output "UNRESOLVED startup: $n (not found, or already off)"; $problems++; continue }
  foreach ($s in $m) {
    if ($s.type -eq 'appx-task') { $o = [ordered]@{ type = 'appx-startup-disable'; pfn = $s.pfn; taskId = $s.taskId } }
    else { $o = [ordered]@{ type = 'startup-disable'; hive = $s.hive; approvedKey = $s.approvedKey; name = $s.name } }
    Copy-Extras $item $o; [void]$actions.Add($o)
  }
}
foreach ($item in @($sp.services)) {
  if (-not $item) { continue }
  $n = Get-Name $item
  $m = @($inv.services | Where-Object { $_.name -eq $n })
  if ($m.Count -ne 1) { Write-Output "UNRESOLVED service: $n"; $problems++; continue }
  $o = [ordered]@{ type = 'service-manual'; name = $m[0].name }; Copy-Extras $item $o; [void]$actions.Add($o)
}
foreach ($item in @($sp.tasks)) {
  if (-not $item) { continue }
  $n = Get-Name $item
  $m = @($inv.tasks | Where-Object { ("$($_.taskPath)$($_.taskName)") -eq $n })
  if ($m.Count -ne 1) { Write-Output "UNRESOLVED task: $n"; $problems++; continue }
  $o = [ordered]@{ type = 'task-disable'; taskPath = $m[0].taskPath; taskName = $m[0].taskName }; Copy-Extras $item $o; [void]$actions.Add($o)
}
foreach ($item in @($sp.win32)) {
  if (-not $item) { continue }
  $n = Get-Name $item
  $all = @($inv.win32 | Where-Object { $_.name -eq $n })
  $m = @($all | Where-Object { $_.class -ne 'system-component' })
  if ($m.Count -eq 0) { Write-Output "UNRESOLVED program: $n"; $problems++; continue }
  if ($m.Count -gt 1) { Write-Output "AMBIGUOUS program: $n has $($m.Count) entries ($((@($m | ForEach-Object { "$($_.scope) $($_.version)" })) -join '; ')). Planning the first; re-run inventory afterwards and judge what remains." }
  $w = $m[0]
  if ($w.orphan) { Write-Output "ORPHAN program: $n - its files are already gone; left out"; $problems++; continue }
  $o = [ordered]@{ type = 'uninstall-win32'; name = $w.name; keyPath = $w.keyPath }; Copy-Extras $item $o; [void]$actions.Add($o)
}
foreach ($item in @($sp.appx)) {
  if (-not $item) { continue }
  $n = Get-Name $item
  $m = @($inv.appx | Where-Object { $_.name -eq $n })
  if ($m.Count -eq 0) { Write-Output "UNRESOLVED app: $n (use the package name, e.g. Microsoft.BingNews)"; $problems++; continue }
  $o = [ordered]@{ type = 'uninstall-appx'; name = $m[0].name; packageFullName = $m[0].packageFullName; packageFamilyName = $m[0].packageFamilyName }; Copy-Extras $item $o; [void]$actions.Add($o)
}
foreach ($item in @($sp.tweaks)) {
  if (-not $item) { continue }
  $n = Get-Name $item
  if (-not (Get-WcTweak $n)) { Write-Output "UNRESOLVED tweak: $n (ids are listed in background.txt / common.ps1 `$WcTweaks)"; $problems++; continue }
  $o = [ordered]@{ type = 'tweak'; tweak = $n }; Copy-Extras $item $o; [void]$actions.Add($o)
}
foreach ($item in @($sp.backgroundApps)) {
  if (-not $item) { continue }
  $n = Get-Name $item
  $m = @($inv.appx | Where-Object { $_.name -eq $n -or $_.packageFamilyName -eq $n })
  if ($m.Count -eq 0) { Write-Output "UNRESOLVED background app: $n (use the package name, e.g. Microsoft.YourPhone)"; $problems++; continue }
  $o = [ordered]@{ type = 'appx-background-deny'; pfn = $m[0].packageFamilyName }; Copy-Extras $item $o; [void]$actions.Add($o)
}
foreach ($item in @($sp.cleanup)) {
  if (-not $item) { continue }
  $o = [ordered]@{ type = 'cleanup'; target = (Get-Name $item) }; Copy-Extras $item $o; [void]$actions.Add($o)
}
Write-WcJson ([ordered]@{ actions = $actions.ToArray() }) $Out 5
Write-Output "PLAN=$Out actions=$($actions.Count) problems=$problems"
