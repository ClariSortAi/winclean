#requires -Version 5.1
<#
winclean apply. Executes an approved plan. THE ONLY SCRIPT THAT CHANGES THE MACHINE.

  powershell.exe -NoProfile -ExecutionPolicy Bypass -File apply.ps1 -Plan <runDir>\plan.json -DryRun
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File apply.ps1 -Plan <runDir>\plan.json

- Actions that need admin run in ONE elevated child process (one UAC prompt), first.
- Every action is checked against the protection lists in common.ps1 and REFUSED if it
  targets an OS component, runtime, driver companion, security tool or Microsoft service.
- Reversible actions write an inverse action to undo.json (see undo.ps1).
- "tweak" actions name a catalog id from common.ps1 ($WcTweaks); the registry values,
  Microsoft services and Windows tasks they change come only from that catalog.
- Uninstalls are skipped when the plan has a restore-point action that did not succeed.
- Writes results.json next to the plan and prints one line per action.

Plan: { "actions": [ { "type": "...", ... }, ... ] }   (action shapes: see SKILL.md)
#>
param(
  [Parameter(Mandatory = $true)][string]$Plan,
  [switch]$DryRun,
  [switch]$ElevatedPass
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'common.ps1')

$Plan = (Resolve-Path -LiteralPath $Plan).Path
$RunDir = Split-Path $Plan -Parent
$isAdmin = Test-WcAdmin
if ($ElevatedPass) { try { Start-Transcript -Path (Join-Path $RunDir 'apply-admin.log') -Force | Out-Null } catch { Write-Output "transcript unavailable: $($_.Exception.Message)" } }

$planObj = Read-WcJson $Plan
$actions = @($planObj.actions)
for ($i = 0; $i -lt $actions.Count; $i++) { if (-not $actions[$i].PSObject.Properties['id']) { $actions[$i] | Add-Member -NotePropertyName id -NotePropertyValue ("a{0}" -f ($i + 1)) } }

$adminCleanups = 'windows-temp', 'system-dumps', 'delivery-optimization', 'component-store', 'windows-old'
$knownCleanups = $adminCleanups + @('user-temp', 'crash-dumps', 'recycle-bin', 'npm-cache', 'pip-cache', 'uv-cache', 'yarn-cache', 'pnpm-store')

function Test-NeedsAdmin($a) {
  switch ($a.type) {
    'restore-point' { return $true }
    'startup-disable' { return ($a.hive -eq 'HKLM') }
    'startup-restore' { return ($a.hive -eq 'HKLM') }
    'service-manual' { return $true }
    'service-restore' { return $true }
    'task-disable' { return $true }
    'task-enable' { return $true }
    'uninstall-win32' { return ("$($a.keyPath)" -notmatch 'HKEY_CURRENT_USER|^HKCU:') }
    'cleanup' { return ($adminCleanups -contains $a.target) }
    'tweak' { $tw = Get-WcTweak $a.tweak; return [bool]($tw -and $tw.admin) }
    'tweak-restore' { $tw = Get-WcTweak $a.tweak; return [bool]($tw -and $tw.admin) }
    default { return $false }
  }
}

function New-Result([string]$status, [string]$detail, $undo = $null, [int64]$freed = 0) {
  [pscustomobject]@{ status = $status; detail = $detail; undo = $undo; freedBytes = $freed }
}

function Get-Label($a) {
  switch ($a.type) {
    'startup-disable' { "$($a.hive) $($a.approvedKey) : $($a.name)" }
    'startup-restore' { "$($a.hive) $($a.approvedKey) : $($a.name)" }
    'appx-startup-disable' { "$($a.pfn) / $($a.taskId)" }
    'appx-startup-restore' { "$($a.pfn) / $($a.taskId)" }
    'service-manual' { "$($a.name)" }
    'service-restore' { "$($a.name) -> $($a.startMode)" }
    'task-disable' { "$($a.taskPath)$($a.taskName)" }
    'task-enable' { "$($a.taskPath)$($a.taskName)" }
    'uninstall-win32' { "$($a.name)" }
    'uninstall-appx' { "$($a.name)" }
    'cleanup' { "$($a.target)" }
    'tweak' { "$($a.tweak)" }
    'tweak-restore' { "$($a.tweak)" }
    'appx-background-deny' { "$($a.pfn)" }
    'appx-background-restore' { "$($a.pfn)" }
    default { '' }
  }
}

# ---- Startup entries (same switch Task Manager flips) -------------------------------
function Get-ApprovedKeyPath($a) {
  if (@('HKCU', 'HKLM') -notcontains $a.hive) { throw "bad hive '$($a.hive)'" }
  if (@('Run', 'Run32', 'StartupFolder') -notcontains $a.approvedKey) { throw "bad approvedKey '$($a.approvedKey)'" }
  if (-not $a.name) { throw 'missing name' }
  "$($a.hive):\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\$($a.approvedKey)"
}

function Invoke-StartupDisable($a, [bool]$dry) {
  $kp = Get-ApprovedKeyPath $a
  $cmd = ''
  if ($a.approvedKey -ne 'StartupFolder') {
    $runPath = "$($a.hive):\Software\Microsoft\Windows\CurrentVersion\Run"
    if ($a.approvedKey -eq 'Run32') { $runPath = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' }
    $rk = Get-Item -LiteralPath $runPath -ErrorAction SilentlyContinue
    if (-not $rk -or ($rk.GetValueNames() -notcontains $a.name)) { return (New-Result 'not-found' "no Run value named '$($a.name)' in $runPath") }
    $cmd = "$($rk.GetValue($a.name))"
  }
  $company = ''
  $exe = Get-WcExePath $cmd
  try { if ($exe -and (Test-Path -LiteralPath $exe)) { $company = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).CompanyName } } catch { $company = '' }
  $text = "$($a.name) $cmd $company"
  if ($text -match '(?i)SecurityHealth|Windows Security|Defender|MsMpEng') { return (New-Result 'refused' 'security component') }
  # DriverStore = the entry was installed by a driver package (audio service, touchpad helper...).
  if (($text -match $script:WcHardwareRegex -or $cmd -match '(?i)\\DriverStore\\') -and -not $a.allowHardware) { return (New-Result 'refused' 'driver/hardware companion; needs allowHardware=true after an explicit user yes') }
  $before = $null
  $key = Get-Item -LiteralPath $kp -ErrorAction SilentlyContinue
  if ($key) { $before = $key.GetValue($a.name) }
  if ($before -is [byte[]] -and $before.Length -gt 0 -and (($before[0] % 2) -eq 1)) { return (New-Result 'no-change' 'already disabled') }
  if ($dry) { return (New-Result 'would-do' "disable startup entry (reversible)") }
  if (-not (Test-Path -LiteralPath $kp)) { New-Item -Path $kp -Force | Out-Null }
  $bytes = [byte[]](3, 0, 0, 0) + [BitConverter]::GetBytes((Get-Date).ToFileTime())
  Set-ItemProperty -LiteralPath $kp -Name $a.name -Value $bytes -Type Binary
  $b64 = $null; if ($before -is [byte[]]) { $b64 = [Convert]::ToBase64String($before) }
  $undo = [ordered]@{ type = 'startup-restore'; hive = $a.hive; approvedKey = $a.approvedKey; name = $a.name; before = $b64 }
  New-Result 'ok' 'startup entry disabled' $undo
}

function Invoke-StartupRestore($a, [bool]$dry) {
  $kp = Get-ApprovedKeyPath $a
  if ($dry) { return (New-Result 'would-do' 'restore startup entry state') }
  if ($a.before) { Set-ItemProperty -LiteralPath $kp -Name $a.name -Value ([Convert]::FromBase64String($a.before)) -Type Binary }
  else { Remove-ItemProperty -LiteralPath $kp -Name $a.name -ErrorAction Stop }
  New-Result 'ok' 'startup entry restored'
}

function Get-AppxTaskKey($a) {
  if (-not $a.pfn -or -not $a.taskId) { throw 'missing pfn/taskId' }
  "HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData\$($a.pfn)\$($a.taskId)"
}

function Invoke-AppxStartupDisable($a, [bool]$dry) {
  $kp = Get-AppxTaskKey $a
  $key = Get-Item -LiteralPath $kp -ErrorAction SilentlyContinue
  if (-not $key -or $null -eq $key.GetValue('State')) { return (New-Result 'not-found' 'no such app startup task') }
  $before = [int]$key.GetValue('State')
  if ($before -eq 0 -or $before -eq 1) { return (New-Result 'no-change' 'already disabled') }
  if ($before -ne 2) { return (New-Result 'refused' "state $before is set by policy") }
  if ("$($a.pfn) $($a.taskId)" -cmatch 'NVIDIA|Realtek|Dolby|DTS|AdvancedMicroDevices|SystemEventUtility|OMENCommandCenter|myHP|AudioSwitch|Hotkey|Touchpad' -and -not $a.allowHardware) { return (New-Result 'refused' 'driver/hardware companion; needs allowHardware=true after an explicit user yes') }
  if ($dry) { return (New-Result 'would-do' 'disable app startup task (reversible)') }
  Set-ItemProperty -LiteralPath $kp -Name State -Value 1 -Type DWord
  New-Result 'ok' 'app startup task disabled' ([ordered]@{ type = 'appx-startup-restore'; pfn = $a.pfn; taskId = $a.taskId; state = $before })
}

function Invoke-AppxStartupRestore($a, [bool]$dry) {
  $kp = Get-AppxTaskKey $a
  if ($dry) { return (New-Result 'would-do' "set State=$($a.state)") }
  Set-ItemProperty -LiteralPath $kp -Name State -Value ([int]$a.state) -Type DWord
  New-Result 'ok' 'app startup task restored'
}

# ---- Services: Auto -> Manual, never Disabled, never deleted ------------------------
function Invoke-ServiceManual($a, [bool]$dry) {
  $s = Get-CimInstance Win32_Service -Filter ("Name='{0}'" -f ("$($a.name)" -replace "'", "''"))
  if (-not $s) { return (New-Result 'not-found' 'no such service') }
  $exe = Get-WcExePath $s.PathName
  $company = ''; try { if ($exe -and (Test-Path -LiteralPath $exe)) { $company = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).CompanyName } } catch { $company = '' }
  $class = Get-WcServiceClass $s.Name $s.DisplayName "$($s.PathName)" "$company"
  if ($class -eq 'microsoft') { return (New-Result 'refused' 'Microsoft/Windows service') }
  if ($class -eq 'protected') { return (New-Result 'refused' 'security, VPN, backup or virtualization service') }
  if ($class -eq 'hardware' -and -not $a.allowHardware) { return (New-Result 'refused' 'driver/hardware service; needs allowHardware=true after an explicit user yes') }
  if ($s.StartMode -ne 'Auto') { return (New-Result 'no-change' "start mode is already $($s.StartMode)") }
  $delayed = $false; try { $delayed = ((Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($s.Name)" -Name DelayedAutostart -ErrorAction Stop).DelayedAutostart -eq 1) } catch { $delayed = $false }
  if ($dry) { return (New-Result 'would-do' 'set start mode Auto -> Manual (reversible; service keeps running until reboot)') }
  $out = & sc.exe config $s.Name start= demand 2>&1
  if ($LASTEXITCODE -ne 0) { return (New-Result 'failed' "sc config exit $LASTEXITCODE : $out") }
  $mode = 'auto'; if ($delayed) { $mode = 'delayed-auto' }
  New-Result 'ok' 'start mode set to Manual; takes effect next boot' ([ordered]@{ type = 'service-restore'; name = $s.Name; startMode = $mode })
}

function Invoke-ServiceRestore($a, [bool]$dry) {
  if (@('auto', 'delayed-auto', 'demand', 'disabled') -notcontains $a.startMode) { throw "bad startMode '$($a.startMode)'" }
  if ($dry) { return (New-Result 'would-do' "sc config start= $($a.startMode)") }
  $out = & sc.exe config $a.name start= $a.startMode 2>&1
  if ($LASTEXITCODE -ne 0) { return (New-Result 'failed' "sc config exit $LASTEXITCODE : $out") }
  New-Result 'ok' "start mode restored to $($a.startMode)"
}

# ---- Scheduled tasks ------------------------------------------------------------------
function Invoke-TaskToggle($a, [bool]$dry, [bool]$enable) {
  if ("$($a.taskPath)" -like '\Microsoft\*') { return (New-Result 'refused' 'Windows built-in task') }
  $t = Get-ScheduledTask -TaskPath $a.taskPath -TaskName $a.taskName -ErrorAction SilentlyContinue
  if (-not $t) { return (New-Result 'not-found' 'no such task') }
  if (-not $enable) {
    $taskText = "$($a.taskName) " + (@($t.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join " ")
    if ($taskText -match "(?i)Defender|SecurityHealth|antivirus|anti-malware") { return (New-Result 'refused' 'security task') }
    if ($taskText -match $script:WcHardwareRegex -and -not $a.allowHardware) { return (New-Result 'refused' 'driver/hardware vendor task; needs allowHardware=true after an explicit user yes') }
  }
  if ($enable) {
    if ($dry) { return (New-Result 'would-do' 'enable task') }
    $t | Enable-ScheduledTask | Out-Null
    return (New-Result 'ok' 'task enabled')
  }
  if ("$($t.State)" -eq 'Disabled') { return (New-Result 'no-change' 'already disabled') }
  if ($dry) { return (New-Result 'would-do' 'disable task (reversible)') }
  $t | Disable-ScheduledTask | Out-Null
  New-Result 'ok' 'task disabled' ([ordered]@{ type = 'task-enable'; taskPath = $a.taskPath; taskName = $a.taskName })
}

# ---- Tweaks (catalog in common.ps1; ops never come from the plan) ----------------------
function Split-WcTaskPath([string]$p) { @{ path = $p.Substring(0, $p.LastIndexOf('\') + 1); name = (Split-Path $p -Leaf) } }

function Invoke-Tweak($a, [bool]$dry) {
  $t = Get-WcTweak $a.tweak
  if (-not $t) { return (New-Result 'refused' "unknown tweak '$($a.tweak)' (only the catalog in common.ps1 is allowed)") }
  $st = Get-WcTweakState $t
  if ($st -eq 'n/a') { return (New-Result 'no-change' 'not applicable on this machine (component not installed)') }
  if ($st -eq 'applied') { return (New-Result 'no-change' 'already applied') }
  if ($dry) { return (New-Result 'would-do' "$($t.title) ($(@($t.ops).Count) settings; reversible)") }
  $prior = New-Object System.Collections.Generic.List[object]
  $errs = New-Object System.Collections.Generic.List[string]
  foreach ($op in $t.ops) {
    try {
      $s = Get-WcOpState $op
      if ($s.applied) { continue }
      switch ($op.k) {
        'reg' {
          $kind = $null; $val = $s.current
          if ($s.exists) { $kind = "$((Get-Item -LiteralPath $op.path).GetValueKind($op.name))"; if ($val -is [byte[]]) { $val = [Convert]::ToBase64String($val) } }
          if (-not (Test-Path -LiteralPath $op.path)) { New-Item -Path $op.path -Force | Out-Null }
          New-ItemProperty -LiteralPath $op.path -Name $op.name -Value $op.value -PropertyType $op.type -Force | Out-Null
          [void]$prior.Add([ordered]@{ k = 'reg'; path = $op.path; name = $op.name; exists = $s.exists; value = $val; kind = $kind })
        }
        'svc' {
          $svc = Get-CimInstance Win32_Service -Filter ("Name='{0}'" -f $op.name)
          $delayed = $false; try { $delayed = ((Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($op.name)" -Name DelayedAutostart -ErrorAction Stop).DelayedAutostart -eq 1) } catch { $delayed = $false }
          $mode = @{ Auto = 'auto'; Manual = 'demand'; Disabled = 'disabled' }["$($svc.StartMode)"]; if ($mode -eq 'auto' -and $delayed) { $mode = 'delayed-auto' }
          $out = & sc.exe config $op.name start= $op.start 2>&1
          if ($LASTEXITCODE -ne 0) { throw "sc config $($op.name) exit $LASTEXITCODE : $out" }
          $wasRunning = ($svc.State -eq 'Running')
          if ($op.start -eq 'disabled' -and $wasRunning) { try { Stop-Service -Name $op.name -Force -ErrorAction Stop } catch { $errs.Add("stop $($op.name): $($_.Exception.Message)") } }
          [void]$prior.Add([ordered]@{ k = 'svc'; name = $op.name; startMode = $mode; wasRunning = $wasRunning })
        }
        'task' {
          $sp = Split-WcTaskPath $op.path
          Get-ScheduledTask -TaskPath $sp.path -TaskName $sp.name | Disable-ScheduledTask | Out-Null
          [void]$prior.Add([ordered]@{ k = 'task'; path = $op.path; state = $s.current })
        }
      }
    } catch { $errs.Add("$($op.k) $($op.path)$($op.name): $($_.Exception.Message)") }
  }
  $undo = $null; if ($prior.Count) { $undo = [ordered]@{ type = 'tweak-restore'; tweak = $t.id; prior = $prior.ToArray() } }
  if ($errs.Count) { return (New-Result 'failed' ("partly applied ($($prior.Count) changed); " + ($errs -join ' | ')) $undo) }
  New-Result 'ok' "$($t.title): $($prior.Count) settings changed" $undo
}

function Invoke-TweakRestore($a, [bool]$dry) {
  $t = Get-WcTweak $a.tweak
  if (-not $t) { return (New-Result 'refused' "unknown tweak '$($a.tweak)'") }
  if ($dry) { return (New-Result 'would-do' "restore $(@($a.prior).Count) settings of '$($t.id)'") }
  $errs = New-Object System.Collections.Generic.List[string]
  foreach ($p in @($a.prior)) {
    # Only restore ops that the catalog actually owns for this tweak.
    $own = @($t.ops | Where-Object { $_.k -eq $p.k -and (($p.k -eq 'reg' -and $_.path -eq $p.path -and $_.name -eq $p.name) -or ($p.k -eq 'svc' -and $_.name -eq $p.name) -or ($p.k -eq 'task' -and $_.path -eq $p.path)) })
    if ($own.Count -eq 0) { $errs.Add("refused foreign op $($p.k) $($p.path)$($p.name)"); continue }
    try {
      switch ($p.k) {
        'reg' {
          if (-not $p.exists) { Remove-ItemProperty -LiteralPath $p.path -Name $p.name -ErrorAction Stop }
          else { $v = $p.value; if ($p.kind -eq 'Binary') { $v = [Convert]::FromBase64String($v) }; New-ItemProperty -LiteralPath $p.path -Name $p.name -Value $v -PropertyType $p.kind -Force | Out-Null }
        }
        'svc' {
          if (@('auto', 'delayed-auto', 'demand', 'disabled') -notcontains $p.startMode) { throw "bad startMode '$($p.startMode)'" }
          $out = & sc.exe config $p.name start= $p.startMode 2>&1
          if ($LASTEXITCODE -ne 0) { throw "sc config exit $LASTEXITCODE : $out" }
          if ($p.wasRunning) { Start-Service -Name $p.name -ErrorAction Stop }
        }
        'task' { $sp = Split-WcTaskPath $p.path; if ("$($p.state)" -ne 'Disabled') { Get-ScheduledTask -TaskPath $sp.path -TaskName $sp.name | Enable-ScheduledTask | Out-Null } }
      }
    } catch { $errs.Add("$($p.k) $($p.path)$($p.name): $($_.Exception.Message)") }
  }
  if ($errs.Count) { return (New-Result 'failed' ($errs -join ' | ')) }
  New-Result 'ok' "restored $(@($a.prior).Count) settings of '$($t.id)'"
}

# ---- Store app background permission (Settings > Apps > Background permission: Never) --
function Get-BgKey([string]$pfn) { "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications\$pfn" }

function Invoke-AppxBackgroundDeny($a, [bool]$dry) {
  if (-not $a.pfn) { throw 'missing pfn' }
  $pkg = Get-AppxPackage | Where-Object { $_.PackageFamilyName -eq $a.pfn } | Select-Object -First 1
  if (-not $pkg) { return (New-Result 'not-found' 'package not installed for this user') }
  $class = Get-WcAppxClass $pkg
  if ($class -eq 'protected') { return (New-Result 'refused' 'OS component, framework or Store') }
  if ($class -eq 'hardware' -and -not $a.allowHardware) { return (New-Result 'refused' 'driver companion app; needs allowHardware=true after an explicit user yes') }
  $kp = Get-BgKey $a.pfn
  $key = Get-Item -LiteralPath $kp -ErrorAction SilentlyContinue
  $prev = [ordered]@{}
  foreach ($n in 'Disabled', 'DisabledByUser') { $prev[$n] = $null; if ($key -and ($key.GetValueNames() -contains $n)) { $prev[$n] = [int]$key.GetValue($n) } }
  if ($prev.Disabled -eq 1 -and $prev.DisabledByUser -eq 1) { return (New-Result 'no-change' 'background permission already Never') }
  if ($dry) { return (New-Result 'would-do' 'set background permission to Never (reversible)') }
  if (-not $key) { New-Item -Path $kp -Force | Out-Null }
  foreach ($n in 'Disabled', 'DisabledByUser') { New-ItemProperty -LiteralPath $kp -Name $n -Value 1 -PropertyType DWord -Force | Out-Null }
  New-Result 'ok' 'background permission set to Never; takes full effect when the app next restarts' ([ordered]@{ type = 'appx-background-restore'; pfn = $a.pfn; disabled = $prev.Disabled; disabledByUser = $prev.DisabledByUser })
}

function Invoke-AppxBackgroundRestore($a, [bool]$dry) {
  $kp = Get-BgKey $a.pfn
  if ($dry) { return (New-Result 'would-do' 'restore background permission') }
  foreach ($pair in @(@('Disabled', $a.disabled), @('DisabledByUser', $a.disabledByUser))) {
    if ($null -eq $pair[1]) { Remove-ItemProperty -LiteralPath $kp -Name $pair[0] -ErrorAction SilentlyContinue }
    else { New-ItemProperty -LiteralPath $kp -Name $pair[0] -Value ([int]$pair[1]) -PropertyType DWord -Force | Out-Null }
  }
  New-Result 'ok' 'background permission restored'
}

# ---- Uninstall ---------------------------------------------------------------------
function Start-AndWait([string]$file, [string]$arguments, [int]$timeoutSec, [bool]$visible) {
  $style = 'Hidden'; if ($visible) { $style = 'Normal' }
  $p = Start-Process -FilePath $file -ArgumentList $arguments -PassThru -WindowStyle $style
  if (-not $p.WaitForExit($timeoutSec * 1000)) { return $null }
  return $p.ExitCode
}

function Invoke-UninstallWin32($a, [bool]$dry) {
  if (-not $a.keyPath -or "$($a.keyPath)" -notmatch '\\Uninstall\\[^\\]+$') { throw 'keyPath must be an Uninstall registry key' }
  $kp = "$($a.keyPath)"
  if (-not (Test-Path -LiteralPath $kp)) { return (New-Result 'not-found' 'uninstall entry no longer exists (already removed?)') }
  $v = Get-ItemProperty -LiteralPath $kp
  if ("$($v.DisplayName)".Trim() -ne "$($a.name)".Trim()) { return (New-Result 'refused' "registry entry is now '$($v.DisplayName)', plan says '$($a.name)'; re-run inventory") }
  $class = Get-WcWin32Class "$($v.DisplayName)" "$($v.Publisher)" $v.SystemComponent
  if ($class -eq 'protected') { return (New-Result 'refused' 'runtime, platform component or a tool this skill runs on') }
  if ($class -eq 'system-component') { return (New-Result 'refused' 'hidden system component') }
  if ($class -eq 'hardware' -and -not $a.allowHardware) { return (New-Result 'refused' 'driver/hardware software; needs allowHardware=true after an explicit user yes') }
  $sub = Split-Path $kp -Leaf
  if ($v.WindowsInstaller -ne 1 -and $v.UninstallString) {
    $uxe = Get-WcExePath "$($v.UninstallString)"
    if ($uxe -match "\\" -and -not (Test-Path -LiteralPath $uxe)) { return (New-Result 'orphan-entry' "its uninstaller ($uxe) no longer exists: the program is already gone and only a list entry remains. Leave it; it costs nothing.") }
    if ("$($v.UninstallString)" -match "steam://") { return (New-Result 'needs-store-client' 'Steam game: uninstall it from the Steam library') }
  }
  $method = $null; $file = $null; $argList = $null; $visible = $false
  if ($v.WindowsInstaller -eq 1 -and $sub -match '^\{[0-9A-Fa-f-]{36}\}$') { $method = 'msi'; $file = 'msiexec.exe'; $argList = "/x $sub /qn /norestart" }
  elseif ($v.QuietUninstallString) { $method = 'quiet-string'; $file = 'cmd.exe'; $argList = "/s /c `"$($v.QuietUninstallString)`"" }
  elseif ($v.UninstallString -and ((Split-Path (Get-WcExePath $v.UninstallString) -Leaf) -match '^unins\d{3}\.exe$')) { $method = 'inno-silent'; $file = (Get-WcExePath $v.UninstallString); $argList = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' }
  elseif ($v.UninstallString -and $a.interactive) { $method = 'interactive'; $file = 'cmd.exe'; $argList = "/s /c `"$($v.UninstallString)`""; $visible = $true }
  elseif ($v.UninstallString) { return (New-Result 'needs-interactive' 'no silent uninstall available; re-plan with interactive=true and tell the user a vendor uninstaller window will open') }
  else { return (New-Result 'failed' 'entry has no uninstall command; remove it from Settings > Apps') }
  if ($dry) { return (New-Result 'would-do' "uninstall via $method") }
  $timeout = 900; if ($visible) { $timeout = 1200 }
  $exit = Start-AndWait $file $argList $timeout $visible
  if ($null -eq $exit) { return (New-Result 'failed' "uninstaller still running after $timeout s (left running, not killed)") }
  # Many uninstallers hand off to a child process and return early: poll for the entry to vanish.
  $gone = $false
  for ($i = 0; $i -lt 60; $i++) { if (-not (Test-Path -LiteralPath $kp)) { $gone = $true; break }; Start-Sleep -Seconds 2 }
  $info = "method=$method exit=$exit version=$($v.DisplayVersion) publisher=$($v.Publisher)"
  if ($gone) { $st = 'ok'; if ($exit -eq 3010 -or $exit -eq 1641) { $info += ' reboot-required' }; return (New-Result $st "uninstalled; $info") }
  New-Result 'failed' "uninstall entry still present; $info"
}

function Invoke-UninstallAppx($a, [bool]$dry) {
  $pkg = $null
  if ($a.packageFullName) { $pkg = Get-AppxPackage | Where-Object { $_.PackageFullName -eq $a.packageFullName } | Select-Object -First 1 }
  if (-not $pkg -and $a.packageFamilyName) { $pkg = Get-AppxPackage | Where-Object { $_.PackageFamilyName -eq $a.packageFamilyName } | Select-Object -First 1 }
  if (-not $pkg) { return (New-Result 'not-found' 'package not installed for this user') }
  $class = Get-WcAppxClass $pkg
  if ($class -eq 'protected') { return (New-Result 'refused' 'OS component, framework, codec, Store or winget') }
  if ($class -eq 'hardware' -and -not $a.allowHardware) { return (New-Result 'refused' 'driver companion app; needs allowHardware=true after an explicit user yes') }
  if ($dry) { return (New-Result 'would-do' "remove $($pkg.PackageFullName) for the current user") }
  Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop
  if (Get-AppxPackage | Where-Object { $_.PackageFullName -eq $pkg.PackageFullName }) { return (New-Result 'failed' 'package still present') }
  New-Result 'ok' "removed $($pkg.Name) $($pkg.Version); reinstall from the Microsoft Store"
}

# ---- Cleanup ------------------------------------------------------------------------
# Deletes files whose newest timestamp is older than $days. Never follows junctions.
function Remove-WcOldFiles([string]$path, [int]$days, [string[]]$excludeTop) {
  $r = [pscustomobject]@{ Deleted = 0; Bytes = [int64]0; Locked = 0 }
  if (-not (Test-Path -LiteralPath $path)) { return $r }
  $cut = (Get-Date).AddDays(-$days)
  $root = New-Object IO.DirectoryInfo $path
  $stack = New-Object System.Collections.Stack; $stack.Push($root)
  $dirs = New-Object System.Collections.Generic.List[string]
  while ($stack.Count -gt 0) {
    $d = $stack.Pop()
    try {
      foreach ($e in $d.EnumerateFileSystemInfos()) {
        if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if ($e -is [IO.DirectoryInfo]) {
          if ($d.FullName -eq $root.FullName -and $excludeTop -contains $e.Name) { continue }
          $stack.Push($e); $dirs.Add($e.FullName)
        } else {
          $newest = $e.LastWriteTime; if ($e.CreationTime -gt $newest) { $newest = $e.CreationTime }
          if ($days -gt 0 -and $newest -ge $cut) { continue }
          $len = $e.Length
          try { $e.Attributes = 'Normal'; $e.Delete(); $r.Deleted++; $r.Bytes += $len } catch { $r.Locked++ }
        }
      }
    } catch { $r.Locked++ }
  }
  # Remove directories left empty, deepest first. Non-empty ones throw and are left alone.
  foreach ($dir in ($dirs | Sort-Object Length -Descending)) { try { [IO.Directory]::Delete($dir, $false) } catch { $null = $_ } }
  return $r
}

function Invoke-ToolCleanup([string]$tool, [string]$arguments) {
  $cmd = Get-Command $tool -ErrorAction SilentlyContinue
  if (-not $cmd) { return (New-Result 'skipped' "$tool not on PATH") }
  $out = & cmd.exe /c "$tool $arguments 2>&1"
  if ($LASTEXITCODE -ne 0) { return (New-Result 'failed' "$tool $arguments exit $LASTEXITCODE : $(@($out)[-1])") }
  New-Result 'ok' "$tool $arguments"
}

function Invoke-Cleanup($a, [bool]$dry) {
  if ($knownCleanups -notcontains $a.target) { return (New-Result 'refused' "unknown cleanup target '$($a.target)'") }
  $days = 7; if ($a.PSObject.Properties['ageDays'] -and [int]$a.ageDays -ge 2) { $days = [int]$a.ageDays }
  $drive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
  $freeBefore = [int64]$drive.FreeSpace
  $r = $null
  switch ($a.target) {
    'user-temp' {
      if ($dry) { $s = Get-WcDirSize $env:TEMP $days @('claude') 30; return (New-Result 'would-do' "delete $($s.Files) files older than $days days from $env:TEMP ($(Format-WcSize $s.Bytes)); claude scratch folder excluded") }
      $x = Remove-WcOldFiles $env:TEMP $days @('claude'); $r = New-Result 'ok' "deleted $($x.Deleted) files, $($x.Locked) in use and left"
    }
    'windows-temp' {
      $p = "$env:SystemRoot\Temp"
      if ($dry) { return (New-Result 'would-do' "delete files older than $days days from $p") }
      $x = Remove-WcOldFiles $p $days @(); $r = New-Result 'ok' "deleted $($x.Deleted) files, $($x.Locked) in use and left"
    }
    'crash-dumps' {
      $p = "$env:LOCALAPPDATA\CrashDumps"
      if ($dry) { $s = Get-WcDirSize $p 0 @() 20; return (New-Result 'would-do' "delete $($s.Files) crash dumps ($(Format-WcSize $s.Bytes))") }
      $x = Remove-WcOldFiles $p 0 @(); $r = New-Result 'ok' "deleted $($x.Deleted) dumps"
    }
    'system-dumps' {
      if ($dry) { return (New-Result 'would-do' 'delete C:\Windows\Minidump\* and MEMORY.DMP') }
      $x = Remove-WcOldFiles "$env:SystemRoot\Minidump" 0 @()
      $n = $x.Deleted
      if (Test-Path "$env:SystemRoot\MEMORY.DMP") { Remove-Item "$env:SystemRoot\MEMORY.DMP" -Force; $n++ }
      $r = New-Result 'ok' "deleted $n dump files"
    }
    'recycle-bin' {
      if ($dry) { return (New-Result 'would-do' 'empty the Recycle Bin on all drives') }
      Clear-RecycleBin -Force -ErrorAction Stop; $r = New-Result 'ok' 'Recycle Bin emptied'
    }
    'delivery-optimization' {
      if ($dry) { return (New-Result 'would-do' 'Delete-DeliveryOptimizationCache') }
      Delete-DeliveryOptimizationCache -Force -ErrorAction Stop; $r = New-Result 'ok' 'Delivery Optimization cache cleared'
    }
    'component-store' {
      if (Test-WcPendingReboot) { return (New-Result 'skipped' 'a reboot is pending; run after restarting') }
      if ($dry) { return (New-Result 'would-do' 'dism /Online /Cleanup-Image /StartComponentCleanup (no /ResetBase; 5-20 min)') }
      $exit = Start-AndWait 'dism.exe' '/Online /Cleanup-Image /StartComponentCleanup /NoRestart' 3600 $false
      if ($exit -ne 0) { return (New-Result 'failed' "dism exit $exit") }
      $r = New-Result 'ok' 'superseded Windows components removed'
    }
    'windows-old' {
      $cm = "$env:SystemRoot\System32\cleanmgr.exe"
      $handler = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches\Previous Installations'
      if (-not (Test-Path "$env:SystemDrive\Windows.old")) { return (New-Result 'no-change' 'no Windows.old folder') }
      if (-not (Test-Path $cm) -or -not (Test-Path $handler)) { return (New-Result 'skipped' 'Disk Cleanup not available; use Settings > System > Storage > Cleanup recommendations') }
      if ($dry) { return (New-Result 'would-do' 'remove previous Windows installation via Disk Cleanup (no rollback afterwards)') }
      Set-ItemProperty -LiteralPath $handler -Name StateFlags0611 -Value 2 -Type DWord
      try { $exit = Start-AndWait $cm '/sagerun:611' 3600 $true } finally { Remove-ItemProperty -LiteralPath $handler -Name StateFlags0611 -ErrorAction SilentlyContinue }
      $r = New-Result 'ok' "Disk Cleanup exit $exit"
    }
    'npm-cache' { if ($dry) { return (New-Result 'would-do' 'npm cache clean --force') }; $r = Invoke-ToolCleanup 'npm' 'cache clean --force' }
    'pip-cache' { if ($dry) { return (New-Result 'would-do' 'pip cache purge') }; $r = Invoke-ToolCleanup 'pip' 'cache purge' }
    'uv-cache' { if ($dry) { return (New-Result 'would-do' 'uv cache prune (unused entries only; running uvx tools keep working)') }; $r = Invoke-ToolCleanup 'uv' 'cache prune' }
    'yarn-cache' { if ($dry) { return (New-Result 'would-do' 'yarn cache clean') }; $r = Invoke-ToolCleanup 'yarn' 'cache clean' }
    'pnpm-store' { if ($dry) { return (New-Result 'would-do' 'pnpm store prune') }; $r = Invoke-ToolCleanup 'pnpm' 'store prune' }
  }
  $drive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
  $freed = [int64]$drive.FreeSpace - $freeBefore; if ($freed -lt 0) { $freed = 0 }
  $r.freedBytes = $freed
  $r.detail = "$($r.detail); freed about $(Format-WcSize $freed)"
  return $r
}

# ---- Restore point ---------------------------------------------------------------------
function Invoke-RestorePoint($a, [bool]$dry) {
  if ($dry) { return (New-Result 'would-do' 'create a System Restore point before any uninstall (whether System Restore is switched on is only known at the real run)') }
  $srKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
  $desc = "winclean $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
  $prev = $null; try { $prev = (Get-ItemProperty $srKey -Name SystemRestorePointCreationFrequency -ErrorAction Stop).SystemRestorePointCreationFrequency } catch { $prev = $null }
  $err = ''
  try {
    # Windows silently skips a second restore point within 24 h unless this is 0.
    Set-ItemProperty $srKey -Name SystemRestorePointCreationFrequency -Value 0 -Type DWord
    try { Checkpoint-Computer -Description $desc -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction SilentlyContinue }
    catch {
      $err = $_.Exception.Message
      if ($a.enableIfOff) {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
        # Cap restore-point storage: the Windows default (a % of the drive) can be tens of GB on a nearly full disk.
        $capGB = 5; if ($a.maxShadowGB) { $capGB = [int]$a.maxShadowGB }
        $vo = & vssadmin.exe resize shadowstorage /for=$env:SystemDrive /on=$env:SystemDrive /maxsize=${capGB}GB 2>&1
        if ($LASTEXITCODE -ne 0) { Write-Host "warning: could not cap shadow storage at $capGB GB: $($vo -join ' ')" }
        Checkpoint-Computer -Description $desc -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction SilentlyContinue; $err = '' }
    }
  } catch { $err = $_.Exception.Message }
  finally {
    if ($null -eq $prev) { Remove-ItemProperty $srKey -Name SystemRestorePointCreationFrequency -ErrorAction SilentlyContinue }
    else { Set-ItemProperty $srKey -Name SystemRestorePointCreationFrequency -Value $prev -Type DWord }
  }
  $rp = $null; try { $rp = Get-ComputerRestorePoint -ErrorAction Stop | Where-Object { $_.Description -eq $desc } } catch { if (-not $err) { $err = $_.Exception.Message } }
  if ($rp) { return (New-Result 'ok' "restore point '$desc' created") }
  New-Result 'failed' "no restore point created (System Restore may be off for $env:SystemDrive; re-plan with enableIfOff=true if the user agrees). $err"
}

function Invoke-Action($a, [bool]$dry) {
  try {
    switch ($a.type) {
      'restore-point' { return (Invoke-RestorePoint $a $dry) }
      'startup-disable' { return (Invoke-StartupDisable $a $dry) }
      'startup-restore' { return (Invoke-StartupRestore $a $dry) }
      'appx-startup-disable' { return (Invoke-AppxStartupDisable $a $dry) }
      'appx-startup-restore' { return (Invoke-AppxStartupRestore $a $dry) }
      'service-manual' { return (Invoke-ServiceManual $a $dry) }
      'service-restore' { return (Invoke-ServiceRestore $a $dry) }
      'task-disable' { return (Invoke-TaskToggle $a $dry $false) }
      'task-enable' { return (Invoke-TaskToggle $a $dry $true) }
      'uninstall-win32' { return (Invoke-UninstallWin32 $a $dry) }
      'uninstall-appx' { return (Invoke-UninstallAppx $a $dry) }
      'cleanup' { return (Invoke-Cleanup $a $dry) }
      'tweak' { return (Invoke-Tweak $a $dry) }
      'tweak-restore' { return (Invoke-TweakRestore $a $dry) }
      'appx-background-deny' { return (Invoke-AppxBackgroundDeny $a $dry) }
      'appx-background-restore' { return (Invoke-AppxBackgroundRestore $a $dry) }
      default { return (New-Result 'refused' "unknown action type '$($a.type)'") }
    }
  } catch { return (New-Result 'failed' $_.Exception.Message) }
}

# Runs a list of actions in order: restore point first, uninstalls gated on it.
function Invoke-Pass($list, [bool]$dry, $restoreOk) {
  $rows = New-Object System.Collections.Generic.List[object]
  $undo = New-Object System.Collections.Generic.List[object]
  $ordered = @($list | Where-Object { $_.type -eq 'restore-point' }) + @($list | Where-Object { $_.type -ne 'restore-point' })
  foreach ($a in $ordered) {
    if ($a.type -like 'uninstall-*' -and $restoreOk -eq $false -and -not $dry) { $r = New-Result 'skipped' 'restore point was not created, so nothing is uninstalled' }
    else { $r = Invoke-Action $a $dry }
    if ($a.type -eq 'restore-point' -and -not $dry) { $restoreOk = ($r.status -eq 'ok') }
    if ($r.undo) { [void]$undo.Add($r.undo) }
    $row = [pscustomobject]@{ id = $a.id; type = $a.type; target = (Get-Label $a); status = $r.status; detail = $r.detail; freedBytes = $r.freedBytes }
    [void]$rows.Add($row)
    Write-Host ("[{0}] {1} {2} | {3} | {4}" -f $r.status, $a.id, $a.type, $row.target, $r.detail)
  }
  [pscustomobject]@{ rows = $rows.ToArray(); undo = $undo.ToArray(); restoreOk = $restoreOk }
}

# ---- Main -----------------------------------------------------------------------------
$hasRestore = @($actions | Where-Object { $_.type -eq 'restore-point' }).Count -gt 0
$adminActions = @($actions | Where-Object { Test-NeedsAdmin $_ })
$userActions = @($actions | Where-Object { -not (Test-NeedsAdmin $_) })

if ($ElevatedPass) {
  if (-not $isAdmin) { Write-Output 'ElevatedPass requested but the process is not elevated.'; exit 3 }
  $res = Invoke-Pass $adminActions $false $(if ($hasRestore) { $null } else { $true })
  Write-WcJson ([ordered]@{ rows = $res.rows; undo = $res.undo; restoreOk = $res.restoreOk }) (Join-Path $RunDir 'results-admin.json') 6
  try { Stop-Transcript | Out-Null } catch { $null = $_ }
  exit 0
}

if ($DryRun) {
  Write-Output "DRY RUN - nothing is changed. $($actions.Count) actions ($($adminActions.Count) need admin)."
  $res = Invoke-Pass $actions $true $true
  Write-WcJson ([ordered]@{ dryRun = $true; rows = $res.rows }) (Join-Path $RunDir 'results-dryrun.json') 6
  $bad = @($res.rows | Where-Object { $_.status -notin 'would-do', 'no-change' })
  Write-Output "would-do=$(@($res.rows | Where-Object status -eq 'would-do').Count) no-change=$(@($res.rows | Where-Object status -eq 'no-change').Count) blocked=$($bad.Count)"
  exit 0
}

$allRows = @(); $allUndo = @(); $restoreOk = $(if ($hasRestore) { $null } else { $true })
if ($adminActions.Count -gt 0) {
  if ($isAdmin) {
    $res = Invoke-Pass $adminActions $false $restoreOk
    $allRows += $res.rows; $allUndo += $res.undo; $restoreOk = $res.restoreOk
  } else {
    $adminResult = Join-Path $RunDir 'results-admin.json'
    if (Test-Path -LiteralPath $adminResult) { Remove-Item -LiteralPath $adminResult -Force }
    Write-Output "Requesting elevation for $($adminActions.Count) actions (one UAC prompt)..."
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -Plan "{1}" -ElevatedPass' -f $PSCommandPath, $Plan
    $uac = ''
    try { Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -Verb RunAs -Wait -ErrorAction Stop } catch { $uac = $_.Exception.Message }
    if (Test-Path -LiteralPath $adminResult) {
      $ar = Read-WcJson $adminResult
      $allRows += @($ar.rows); $allUndo += @($ar.undo); $restoreOk = $ar.restoreOk
      foreach ($row in @($ar.rows)) { Write-Output ("[{0}] {1} {2} | {3} | {4}" -f $row.status, $row.id, $row.type, $row.target, $row.detail) }
    } else {
      Write-Output "Elevated pass did not run (UAC declined or failed): $uac"
      foreach ($a in $adminActions) { $allRows += [pscustomobject]@{ id = $a.id; type = $a.type; target = (Get-Label $a); status = 'uac-declined'; detail = 'needs admin; elevation was not granted'; freedBytes = 0 } }
      if ($hasRestore) { $restoreOk = $false }
    }
  }
}
$res = Invoke-Pass $userActions $false $restoreOk
$allRows += $res.rows; $allUndo += $res.undo

Write-WcJson ([ordered]@{ finished = (ConvertTo-WcIso (Get-Date)); rows = $allRows }) (Join-Path $RunDir 'results.json') 6
# Append to any undo records from an earlier apply in this run dir.
$undoFile = Join-Path $RunDir 'undo.json'
$prior = @(); if (Test-Path -LiteralPath $undoFile) { $prior = @((Read-WcJson $undoFile).actions) }
Write-WcJson ([ordered]@{ actions = @($prior + $allUndo) }) $undoFile 6
$freed = [int64](($allRows | Measure-Object freedBytes -Sum).Sum)
Write-Output ('SUMMARY ' + ((@($allRows) | Group-Object status | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' ') + " | freed about $(Format-WcSize $freed) | undo records: $(@($prior + $allUndo).Count)")
