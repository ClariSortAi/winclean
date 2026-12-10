#requires -Version 5.1
<#
winclean inventory. READ ONLY: changes nothing on the machine.
Collects installed programs, Store apps, startup items, non-Microsoft services and
scheduled tasks, launch evidence, and reclaimable disk space.
Writes inventory.json and candidates.txt to the run directory and prints that directory.

Run with Windows PowerShell 5.1:
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File inventory.ps1 [-RunDir <dir>]
#>
param(
  [string]$RunDir,
  [int]$TempAgeDays = 7
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not $RunDir) { $RunDir = Join-Path $env:LOCALAPPDATA ('winclean\runs\' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
$notes = New-Object System.Collections.Generic.List[string]
$now = Get-Date
$totalTimer = [Diagnostics.Stopwatch]::StartNew()

function Invoke-Section([string]$name, [scriptblock]$body) {
  try { & $body } catch { $notes.Add("${name}: $($_.Exception.Message) [line $($_.InvocationInfo.ScriptLineNumber)]") }
}

# Normalize any path flavour (C:\x, \Device\HarddiskVolume3\x) to lower-case, no drive.
function Get-NormPath([string]$p) {
  if (-not $p) { return $null }
  $x = $p.Trim().Trim('"').ToLower()
  $x = $x -replace '^\\device\\harddiskvolume\d+', ''
  $x = $x -replace '^[a-z]:', ''
  return $x
}

# ---- System ------------------------------------------------------------------------
$system = $null
Invoke-Section 'system' {
  $os = Get-CimInstance Win32_OperatingSystem
  $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
  $script:system = [ordered]@{
    os              = $os.Caption
    build           = $os.BuildNumber
    lastBoot        = ConvertTo-WcIso $os.LastBootUpTime
    uptimeHours     = [math]::Round(($now - $os.LastBootUpTime).TotalHours, 1)
    isAdmin         = (Test-WcAdmin)
    ramGB           = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    systemDrive     = $env:SystemDrive
    diskSizeGB      = [math]::Round($disk.Size / 1GB, 1)
    diskFreeGB      = [math]::Round($disk.FreeSpace / 1GB, 1)
    diskFreePct     = [math]::Round(100 * $disk.FreeSpace / $disk.Size, 1)
    pendingReboot   = (Test-WcPendingReboot)
    cleanmgrPresent = (Test-Path "$env:SystemRoot\System32\cleanmgr.exe")
    wingetPresent   = [bool](Get-Command winget.exe -ErrorAction SilentlyContinue)
  }
}

# ---- Boot signals readable without admin --------------------------------------------
$bootSignals = [ordered]@{ uncleanShutdowns30d = $null; firmwareSecRecent = @() }
Invoke-Section 'boot-signals' {
  # Kernel-Power 41 = the previous shutdown was not clean (freeze, forced power-off, hung restart).
  $bootSignals.uncleanShutdowns30d = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $now.AddDays(-30) } -ErrorAction SilentlyContinue).Count
  # Kernel-Boot 30: LoadOSImageStart is roughly the time spent in firmware before Windows starts (ms).
  $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Boot'; Id = 30 } -MaxEvents 8 -ErrorAction SilentlyContinue)
  $bootSignals.firmwareSecRecent = @(foreach ($e in $ev) { $x = [xml]$e.ToXml(); $v = ($x.Event.EventData.Data | Where-Object { $_.Name -eq 'LoadOSImageStart' }).'#text'; if ($v) { [math]::Round([int64]$v / 1000, 1) } })
}

# ---- Boot performance (may need admin; noted when unreadable) ----------------------
$boot = @()
$bootDegraders = @()
$adminEv = $null
$adminEvPath = Join-Path $RunDir 'admin-evidence.json'
if (Test-Path -LiteralPath $adminEvPath) { try { $adminEv = Read-WcJson $adminEvPath } catch { $notes.Add("admin-evidence: $($_.Exception.Message)") } }
$hint = 'not readable without admin (Windows may report this as no events / access denied); run admin-evidence.ps1 elevated first'
Invoke-Section 'boot-events' {
  if ($adminEv -and @($adminEv.boot).Count) { $script:boot = @($adminEv.boot) }
  else { try { $script:boot = Get-WcBootEvents } catch { throw "$hint ($($_.Exception.Message))" } }
}
Invoke-Section 'boot-degraders' {
  if ($adminEv) { $script:bootDegraders = @($adminEv.bootDegraders) }
  else { try { $script:bootDegraders = Get-WcBootDegraders } catch { throw "$hint ($($_.Exception.Message))" } }
}

# ---- Launch evidence ---------------------------------------------------------------
# evidence: list of {key (normalized path or AUMID, lower), last (DateTime), src}
$evidence = New-Object System.Collections.Generic.List[object]
$userAssist = @()
Invoke-Section 'userassist' {
  $known = @{
    '{6D809377-6AF0-444B-8957-A3773F02200E}' = $env:ProgramFiles
    '{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}' = ${env:ProgramFiles(x86)}
    '{F38BF404-1D43-42F2-9305-67DE0B28FC23}' = $env:SystemRoot
    '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}' = "$env:SystemRoot\System32"
    '{D65231B0-B2F1-4857-A4CE-A8E7C6EA7D27}' = "$env:SystemRoot\SysWOW64"
    '{0139D44E-6AFE-49F2-8690-3DAFCAE6FFB8}' = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs"
    '{A77F5D77-2E2B-44C3-A6A2-ABA601054A51}' = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs"
    '{9E3995AB-1F9C-4F13-B827-48B24B6C7174}' = "$env:APPDATA\Microsoft\Internet Explorer\Quick Launch\User Pinned"
  }
  $rot = { param($s) $sb = New-Object Text.StringBuilder; foreach ($c in $s.ToCharArray()) { $i = [int]$c; if (($i -ge 65 -and $i -le 77) -or ($i -ge 97 -and $i -le 109)) { [void]$sb.Append([char]($i + 13)) } elseif (($i -ge 78 -and $i -le 90) -or ($i -ge 110 -and $i -le 122)) { [void]$sb.Append([char]($i - 13)) } else { [void]$sb.Append($c) } }; $sb.ToString() }
  $rows = foreach ($k in Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\UserAssist') {
    $ck = $k.OpenSubKey('Count'); if (-not $ck) { continue }
    foreach ($vn in $ck.GetValueNames()) {
      $d = $ck.GetValue($vn)
      if ($d -isnot [byte[]] -or $d.Length -lt 68) { continue }
      $ft = [BitConverter]::ToInt64($d, 60)
      if ($ft -le 0 -or $ft -gt 2650467743999999999) { continue }
      $name = & $rot $vn
      foreach ($g in $known.Keys) { if ($name.StartsWith($g)) { $name = $known[$g] + $name.Substring($g.Length) } }
      [pscustomobject]@{ Name = $name; Runs = [BitConverter]::ToInt32($d, 4); FocusMin = [math]::Round([BitConverter]::ToInt32($d, 12) / 60000, 1); Last = [DateTime]::FromFileTime($ft) }
    }
  }
  $script:userAssist = @($rows | Where-Object { $_.Name -notmatch '^UEME_' })
  foreach ($r in $script:userAssist) { $evidence.Add([pscustomobject]@{ key = (Get-NormPath $r.Name); last = $r.Last; src = 'userassist' }) }
}
Invoke-Section 'bam' {
  $rows = $null
  if ($adminEv -and @($adminEv.bam).Count) { $rows = @($adminEv.bam) }
  else { try { $rows = Get-WcBam ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value) } catch { throw "$hint ($($_.Exception.Message))" } }
  foreach ($r in $rows) { $evidence.Add([pscustomobject]@{ key = (Get-NormPath $r.path); last = [DateTime]$r.last; src = 'bam' }) }
}
Invoke-Section 'pca' {
  # Program Compatibility Assistant launch log: readable without admin, timestamps in UTC.
  $pcaFile = "$env:SystemRoot\appcompat\pca\PcaAppLaunchDic.txt"
  if (Test-Path -LiteralPath $pcaFile) {
    foreach ($line in Get-Content -LiteralPath $pcaFile -ErrorAction Stop) {
      $i = $line.LastIndexOf('|'); if ($i -lt 1) { continue }
      $dt = [DateTime]::MinValue
      if ([DateTime]::TryParse($line.Substring($i + 1), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$dt)) {
        $evidence.Add([pscustomobject]@{ key = (Get-NormPath $line.Substring(0, $i)); last = $dt; src = 'pca' })
      }
    }
  }
}
$prefetch = @{}
Invoke-Section 'prefetch' {
  $rows = $null
  if ($adminEv -and @($adminEv.prefetch).Count) { $rows = @($adminEv.prefetch) }
  else { try { $rows = Get-WcPrefetch } catch { throw "$hint ($($_.Exception.Message))" } }
  foreach ($r in $rows) { $prefetch[$r.exe] = [DateTime]$r.last }
}
$running = @()
Invoke-Section 'running' {
  $script:running = @(Get-Process | Where-Object { $_.Path } | ForEach-Object { Get-NormPath $_.Path } | Sort-Object -Unique)
}
$pathDirs = @(($env:Path -split ';') | Where-Object { $_ } | ForEach-Object { (Get-NormPath $_).TrimEnd('\') + '\' })

$genericRoots = @(
  $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:SystemRoot, "$env:SystemRoot\System32", "$env:SystemRoot\SysWOW64",
  $env:ProgramData, $env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA, "$env:LOCALAPPDATA\Programs", "$env:SystemDrive\",
  "$env:SystemRoot\Installer", "$env:ProgramFiles\Common Files", "${env:ProgramFiles(x86)}\Common Files", "$env:ProgramFiles\WindowsApps"
) | Where-Object { $_ } | ForEach-Object { (Get-NormPath $_).TrimEnd('\') + '\' }

function Get-Usage([string]$location, [string]$aumidKey) {
  $last = $null; $src = @(); $isRunning = $false; $onPath = $false
  $loc = $null
  if ($location) {
    $loc = (Get-NormPath $location).TrimEnd('\') + '\'
    if ($loc.Length -lt 4 -or $genericRoots -contains $loc -or $loc -like '\windows\installer\*' -or $loc -like '*\package cache\*' -or $loc -like '*\installshield installation information\*' -or $loc -like '*\downloaded installations\*') { $loc = $null }
  }
  if ($loc) {
    foreach ($e in $evidence) { if ($e.key -and $e.key.StartsWith($loc)) { if (-not $last -or $e.last -gt $last) { $last = $e.last }; if ($src -notcontains $e.src) { $src += $e.src } } }
    foreach ($p in $running) { if ($p.StartsWith($loc)) { $isRunning = $true; break } }
    foreach ($p in $pathDirs) { if ($p.StartsWith($loc)) { $onPath = $true; break } }
    if ($prefetch.Count -gt 0 -and (Test-Path -LiteralPath $location)) {
      $exes = @(Get-ChildItem -LiteralPath $location -Filter *.exe -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 150)
      foreach ($x in $exes) { $n = $x.Name.ToLower(); if ($prefetch.ContainsKey($n)) { if (-not $last -or $prefetch[$n] -gt $last) { $last = $prefetch[$n] }; if ($src -notcontains 'prefetch') { $src += 'prefetch' } } }
    }
  }
  if ($aumidKey) {
    $k = $aumidKey.ToLower()
    foreach ($e in $evidence) { if ($e.key -and $e.key.Contains($k)) { if (-not $last -or $e.last -gt $last) { $last = $e.last }; if ($src -notcontains $e.src) { $src += $e.src } } }
  }
  $days = $null; if ($last) { $days = [int]($now - $last).TotalDays }
  $bucket = 'no-evidence'
  if ($isRunning) { $bucket = 'running' }
  elseif ($null -ne $days) { if ($days -le 30) { $bucket = 'recent' } elseif ($days -le 180) { $bucket = 'stale' } else { $bucket = 'dormant' } }
  [ordered]@{ bucket = $bucket; lastUsed = (ConvertTo-WcIso $last); daysSince = $days; evidence = ($src -join ','); runningNow = $isRunning; onPath = $onPath; matchable = [bool]($loc -or $aumidKey) }
}

# ---- Win32 programs ----------------------------------------------------------------
$win32 = @()
Invoke-Section 'win32' {
  $roots = @(
    @{ p = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'; scope = 'machine' },
    @{ p = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'; scope = 'machine' },
    @{ p = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'; scope = 'user' }
  )
  $script:win32 = @(foreach ($r in $roots) {
    if (-not (Test-Path $r.p)) { continue }
    foreach ($k in Get-ChildItem $r.p -ErrorAction SilentlyContinue) {
      $v = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
      if (-not $v -or -not $v.DisplayName) { continue }
      if ($v.ParentKeyName -or $v.ReleaseType -match 'Update|Hotfix') { continue }
      $loc = $v.InstallLocation
      if (-not $loc -and $v.DisplayIcon) { $ic = ("$($v.DisplayIcon)" -replace ',\s*-?\d+$', '').Trim('"'); if ($ic -match '\\') { $loc = Split-Path $ic -Parent } }
      if (-not $loc -and $v.UninstallString -and $v.UninstallString -notmatch '(?i)msiexec') { $ux = Get-WcExePath $v.UninstallString; if ($ux -match '\\') { $loc = Split-Path $ux -Parent } }
      $class = Get-WcWin32Class "$($v.DisplayName)" "$($v.Publisher)" $v.SystemComponent
      $u = Get-Usage $loc $null
      # Orphan: the program folder is gone and so is the uninstaller. Nothing left to remove.
      $orphan = $false
      if ($v.InstallLocation -and -not (Test-Path -LiteralPath $v.InstallLocation) -and $v.WindowsInstaller -ne 1) {
        $ux2 = Get-WcExePath "$($v.UninstallString)"
        if (-not $ux2 -or ($ux2 -match "\\" -and -not (Test-Path -LiteralPath $ux2))) { $orphan = $true }
      }
      [ordered]@{
        name = "$($v.DisplayName)".Trim(); publisher = "$($v.Publisher)"; version = "$($v.DisplayVersion)"
        installDate = "$($v.InstallDate)"; sizeMB = $(if ($v.EstimatedSize) { [math]::Round($v.EstimatedSize / 1024, 0) } else { $null })
        class = $class; scope = $r.scope; keyPath = ($k.PSPath -replace '^Microsoft\.PowerShell\.Core\\Registry::', 'Registry::')
        isMsi = ($v.WindowsInstaller -eq 1 -and $k.PSChildName -match '^\{[0-9A-Fa-f-]{36}\}$')
        hasQuietUninstall = [bool]$v.QuietUninstallString; hasUninstall = [bool]$v.UninstallString; orphan = $orphan
        location = $loc; usage = $u
      }
    }
  })
}

# ---- Appx --------------------------------------------------------------------------
$appx = @()
Invoke-Section 'appx' {
  $friendly = @{}
  try { foreach ($s in Get-StartApps) { $pfn = ($s.AppID -split '!')[0]; if ($pfn -match '_' -and -not $friendly.ContainsKey($pfn)) { $friendly[$pfn] = $s.Name } } } catch { $notes.Add("start-apps: $($_.Exception.Message)") }
  $script:appx = @(foreach ($p in Get-AppxPackage) {
    $class = Get-WcAppxClass $p
    $u = Get-Usage $p.InstallLocation $p.PackageFamilyName
    [ordered]@{
      name = $p.Name; friendlyName = $friendly[$p.PackageFamilyName]; packageFullName = $p.PackageFullName; packageFamilyName = $p.PackageFamilyName
      publisher = ($p.Publisher -replace '^CN=([^,]+).*$', '$1'); version = "$($p.Version)"; class = $class
      signature = "$($p.SignatureKind)"; isFramework = [bool]$p.IsFramework; nonRemovable = [bool]$p.NonRemovable; usage = $u
    }
  })
}

# ---- Startup items -----------------------------------------------------------------
$startup = @()
Invoke-Section 'startup' {
  function Get-Approved([string]$hive, [string]$approvedKey, [string]$valueName) {
    $kp = "${hive}:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\$approvedKey"
    try { $b = (Get-ItemProperty -LiteralPath $kp -Name $valueName -ErrorAction Stop).$valueName; if ($b -is [byte[]] -and $b.Length -gt 0) { return (($b[0] % 2) -eq 0) } } catch { }
    return $true
  }
  $items = New-Object System.Collections.Generic.List[object]
  $runKeys = @(
    @{ hive = 'HKCU'; path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; approved = 'Run'; source = 'HKCU-Run' },
    @{ hive = 'HKLM'; path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; approved = 'Run'; source = 'HKLM-Run' },
    @{ hive = 'HKLM'; path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; approved = 'Run32'; source = 'HKLM-Run32' }
  )
  foreach ($rk in $runKeys) {
    if (-not (Test-Path $rk.path)) { continue }
    $key = Get-Item $rk.path
    foreach ($vn in $key.GetValueNames()) {
      if (-not $vn) { continue }
      $cmd = "$($key.GetValue($vn))"
      $exe = Get-WcExePath $cmd
      $company = $null; try { if ($exe -and (Test-Path -LiteralPath $exe)) { $company = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).CompanyName } } catch { }
      $o = [ordered]@{ type = 'run'; source = $rk.source; hive = $rk.hive; approvedKey = $rk.approved; name = $vn; command = $cmd; company = $company; enabled = (Get-Approved $rk.hive $rk.approved $vn); needsAdmin = ($rk.hive -eq 'HKLM') }; [void]$items.Add($o)
    }
  }
  $folders = @(
    @{ hive = 'HKCU'; dir = [Environment]::GetFolderPath('Startup'); source = 'UserStartupFolder' },
    @{ hive = 'HKLM'; dir = [Environment]::GetFolderPath('CommonStartup'); source = 'CommonStartupFolder' }
  )
  foreach ($f in $folders) {
    if (-not $f.dir -or -not (Test-Path -LiteralPath $f.dir)) { continue }
    foreach ($file in Get-ChildItem -LiteralPath $f.dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' }) {
      $target = $file.FullName
      if ($file.Extension -eq '.lnk') { try { $target = (New-Object -ComObject WScript.Shell).CreateShortcut($file.FullName).TargetPath } catch { } }
      $o = [ordered]@{ type = 'run'; source = $f.source; hive = $f.hive; approvedKey = 'StartupFolder'; name = $file.Name; command = $target; company = $null; enabled = (Get-Approved $f.hive 'StartupFolder' $file.Name); needsAdmin = ($f.hive -eq 'HKLM') }; [void]$items.Add($o)
    }
  }
  $appData = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
  if (Test-Path $appData) {
    foreach ($pk in Get-ChildItem $appData -ErrorAction SilentlyContinue) {
      foreach ($tk in Get-ChildItem $pk.PSPath -ErrorAction SilentlyContinue) {
        $st = $tk.GetValue('State')
        if ($null -eq $st -or $st -isnot [int]) { continue }
        $o = [ordered]@{ type = 'appx-task'; source = 'AppxStartupTask'; pfn = $pk.PSChildName; taskId = $tk.PSChildName; name = "$($pk.PSChildName) / $($tk.PSChildName)"; command = $null; company = $null; state = [int]$st; enabled = ([int]$st -eq 2 -or [int]$st -eq 4); needsAdmin = $false }; [void]$items.Add($o)
      }
    }
  }
  # Attach the owning app and its usage bucket so "switch off what you do not use" needs no manual join.
  foreach ($it in $items) {
    $owner = $null; $ownerUsage = $null
    if ($it.type -eq "appx-task") {
      $ap = $appx | Where-Object { $_.packageFamilyName -eq $it.pfn } | Select-Object -First 1
      if ($ap) { $owner = $ap.friendlyName; if (-not $owner) { $owner = $ap.name }; $ownerUsage = $ap.usage.bucket; if ($null -ne $ap.usage.daysSince) { $ownerUsage += " ($($ap.usage.daysSince)d ago)" } }
    } else {
      $exeN = Get-NormPath (Get-WcExePath "$($it.command)")
      if ($exeN) {
        $best = $null
        foreach ($w in $win32) { if (-not $w.location) { continue }; $wl = (Get-NormPath $w.location).TrimEnd("\") + "\"; if ($wl.Length -gt 8 -and $genericRoots -notcontains $wl -and $exeN.StartsWith($wl)) { if (-not $best -or $wl.Length -gt $best.len) { $best = @{ len = $wl.Length; app = $w } } } }
        if ($best) { $owner = $best.app.name; $ownerUsage = $best.app.usage.bucket; if ($null -ne $best.app.usage.daysSince) { $ownerUsage += " ($($best.app.usage.daysSince)d ago)" } }
      }
    }
    $it["owner"] = $owner; $it["ownerUsage"] = $ownerUsage
  }
  $script:startup = $items.ToArray()   # @($list) throws "Argument types do not match" in PS 5.1   # @($list) throws "Argument types do not match" in PS 5.1
}

# ---- Services (non-Microsoft only) -------------------------------------------------
$services = @(); $serviceCounts = $null
Invoke-Section 'services' {
  $all = Get-CimInstance Win32_Service
  $script:serviceCounts = [ordered]@{ total = @($all).Count; running = @($all | Where-Object State -eq 'Running').Count; auto = @($all | Where-Object StartMode -eq 'Auto').Count }
  $script:services = @(foreach ($s in $all) {
    $exe = Get-WcExePath $s.PathName
    $company = $null; try { if ($exe -and (Test-Path -LiteralPath $exe)) { $company = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).CompanyName } } catch { }
    $class = Get-WcServiceClass $s.Name $s.DisplayName "$($s.PathName)" "$company"
    if ($class -eq 'microsoft') { continue }
    $delayed = $false; try { $delayed = ((Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($s.Name)" -Name DelayedAutostart -ErrorAction Stop).DelayedAutostart -eq 1) } catch { }
    [ordered]@{ name = $s.Name; displayName = $s.DisplayName; startMode = $s.StartMode; delayedAuto = $delayed; state = $s.State; class = $class; company = $company; path = $s.PathName }
  })
}

# ---- Scheduled tasks (outside \Microsoft\) -----------------------------------------
$tasks = @()
Invoke-Section 'tasks' {
  $script:tasks = @(foreach ($t in Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and $_.TaskPath -notlike '\SoftLanding\*' }) {
    $info = $null; try { $info = $t | Get-ScheduledTaskInfo -ErrorAction Stop } catch { }
    $trig = @($t.Triggers | ForEach-Object { $_.CimClass.CimClassName -replace '^MSFT_Task', '' -replace 'Trigger$', '' }) -join ','
    $act = @($t.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)".Trim() }) -join ' | '
    $lr = $null; if ($info -and $info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { $lr = ConvertTo-WcIso $info.LastRunTime }
    [ordered]@{ taskPath = $t.TaskPath; taskName = $t.TaskName; state = "$($t.State)"; author = $t.Author; triggers = $trig; action = $act; lastRun = $lr }
  })
}

# ---- Reclaimable disk ----------------------------------------------------------------
$disk = @()
Invoke-Section 'disk' {
  $targets = @(
    @{ target = 'user-temp'; path = $env:TEMP; days = $TempAgeDays; exclude = @('claude'); admin = $false; note = "files older than $TempAgeDays days; never the claude scratch folder" },
    @{ target = 'windows-temp'; path = "$env:SystemRoot\Temp"; days = $TempAgeDays; exclude = @(); admin = $true; note = "files older than $TempAgeDays days" },
    @{ target = 'crash-dumps'; path = "$env:LOCALAPPDATA\CrashDumps"; days = 0; exclude = @(); admin = $false; note = 'app crash dumps' },
    @{ target = 'system-dumps'; path = "$env:SystemRoot\Minidump"; days = 0; exclude = @(); admin = $true; note = 'blue-screen minidumps' },
    @{ target = 'update-downloads'; path = "$env:SystemRoot\SoftwareDistribution\Download"; days = 0; exclude = @(); admin = $true; note = 'report only; component-store cleanup handles superseded updates' },
    @{ target = 'delivery-optimization'; path = "$env:SystemRoot\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache"; days = 0; exclude = @(); admin = $true; note = 'peer-to-peer update cache' },
    @{ target = 'npm-cache'; path = "$env:LOCALAPPDATA\npm-cache"; days = 0; exclude = @(); admin = $false; note = 'dev cache, re-downloads on demand' },
    @{ target = 'pip-cache'; path = "$env:LOCALAPPDATA\pip\Cache"; days = 0; exclude = @(); admin = $false; note = 'dev cache' },
    @{ target = 'uv-cache'; path = "$env:LOCALAPPDATA\uv\cache"; days = 0; exclude = @(); admin = $false; note = 'dev cache; uv cache prune frees only the unused part, so this is an upper bound' },
    @{ target = 'yarn-cache'; path = "$env:LOCALAPPDATA\Yarn\Cache"; days = 0; exclude = @(); admin = $false; note = 'dev cache' },
    @{ target = 'pnpm-store'; path = "$env:LOCALAPPDATA\pnpm\store"; days = 0; exclude = @(); admin = $false; note = 'dev cache' },
    @{ target = 'report:nuget-cache'; path = "$env:USERPROFILE\.nuget\packages"; days = 0; exclude = @(); admin = $false; note = 'dev cache' },
    @{ target = 'report:gradle-cache'; path = "$env:USERPROFILE\.gradle\caches"; days = 0; exclude = @(); admin = $false; note = 'report only' },
    @{ target = 'report:cargo-registry'; path = "$env:USERPROFILE\.cargo\registry"; days = 0; exclude = @(); admin = $false; note = 'report only' },
    @{ target = 'report:playwright-browsers'; path = "$env:LOCALAPPDATA\ms-playwright"; days = 0; exclude = @(); admin = $false; note = 'report only; reinstall with npx playwright install' },
    @{ target = 'report:huggingface-cache'; path = "$env:USERPROFILE\.cache\huggingface"; days = 0; exclude = @(); admin = $false; note = 'report only; downloaded models' },
    @{ target = 'report:downloads-folder'; path = "$env:USERPROFILE\Downloads"; days = 0; exclude = @(); admin = $false; note = 'REPORT ONLY - personal files, never deleted by winclean' }
  )
  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($t in $targets) {
    $s = $null
    try { $s = Get-WcDirSize $t.path $t.days $t.exclude 20 } catch { $notes.Add("disk $($t.target): $($_.Exception.Message)"); continue }
    if (-not $s.Exists) { continue }
    $o = [ordered]@{ target = $t.target; path = $t.path; bytes = $s.Bytes; size = (Format-WcSize $s.Bytes); files = $s.Files; partial = $s.Partial; denied = $s.Denied; needsAdmin = $t.admin; note = $t.note }; [void]$rows.Add($o)
  }
  $rb = [int64]0; $rbPartial = $false
  $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  foreach ($d in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3') {
    try { $s = Get-WcDirSize (Join-Path "$($d.DeviceID)\" "`$Recycle.Bin\$sid") 0 @() 15; $rb += $s.Bytes; if ($s.Partial) { $rbPartial = $true } }
    catch { $notes.Add("disk recycle-bin $($d.DeviceID): $($_.Exception.Message)") }
  }
  $o = [ordered]@{ target = 'recycle-bin'; path = '$Recycle.Bin'; bytes = $rb; size = (Format-WcSize $rb); files = $null; partial = $rbPartial; denied = 0; needsAdmin = $false; note = 'ask first; deleted files become unrecoverable' }; [void]$rows.Add($o)
  $hasOld = $false; try { $hasOld = Test-Path "$env:SystemDrive\Windows.old" } catch { $notes.Add("disk windows-old: $($_.Exception.Message)") }
  $hasDump = $false; try { $hasDump = Test-Path "$env:SystemRoot\MEMORY.DMP" } catch { $notes.Add("disk memory-dump: $($_.Exception.Message)") }
  if ($hasOld) { $o = [ordered]@{ target = 'windows-old'; path = "$env:SystemDrive\Windows.old"; bytes = $null; size = 'usually 10-30 GB'; files = $null; partial = $false; denied = 0; needsAdmin = $true; note = 'ask first; removes the option to roll back the last Windows upgrade' }; [void]$rows.Add($o) }
  if ($hasDump) { $m = [int64]0; try { $m = (Get-Item "$env:SystemRoot\MEMORY.DMP" -Force -ErrorAction Stop).Length } catch { $notes.Add("disk memory-dump size: $($_.Exception.Message)") }; $o = [ordered]@{ target = 'system-dumps'; path = "$env:SystemRoot\MEMORY.DMP"; bytes = $m; size = (Format-WcSize $m); files = 1; partial = $false; denied = 0; needsAdmin = $true; note = 'full memory dump from a blue screen' }; [void]$rows.Add($o) }
  $o = [ordered]@{ target = 'component-store'; path = "$env:SystemRoot\WinSxS"; bytes = $null; size = 'typically 1-6 GB'; files = $null; partial = $false; denied = 0; needsAdmin = $true; note = 'DISM StartComponentCleanup; 5-20 minutes; skipped while a reboot is pending' }; [void]$rows.Add($o)
  $script:disk = $rows.ToArray()
}

# ---- OneDrive known-folder redirection (decides any OneDrive question) ---------------
$oneDrive = $null
Invoke-Section 'onedrive' {
  $usf = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction Stop
  $redir = @()
  foreach ($pair in @(@('Desktop', 'Desktop'), @('Personal', 'Documents'), @('My Pictures', 'Pictures'))) {
    $val = [Environment]::ExpandEnvironmentVariables("$($usf.($pair[0]))")
    if ($val -match '(?i)\\OneDrive') { $redir += $pair[1] }
  }
  $accounts = 0
  if (Test-Path 'HKCU:\Software\Microsoft\OneDrive\Accounts') { $accounts = @(Get-ChildItem 'HKCU:\Software\Microsoft\OneDrive\Accounts' -ErrorAction SilentlyContinue | Where-Object { $_.GetValue('UserFolder') }).Count }
  $script:oneDrive = [ordered]@{ redirectedFolders = $redir; accounts = $accounts }
}

# ---- Largest consumers (REPORT ONLY; never a cleanup target) --------------------------
$consumers = @()
Invoke-Section 'consumers' {
  $rows = New-Object System.Collections.Generic.List[object]
  $budget = [Diagnostics.Stopwatch]::StartNew()
  function Add-Consumer([string]$label, [string]$path, [int64]$bytes, [bool]$partial, [string]$hint) {
    $o = [ordered]@{ label = $label; path = $path; bytes = $bytes; size = (Format-WcSize $bytes); partial = $partial; hint = $hint }
    [void]$rows.Add($o)
  }
  # Virtual disks: WSL distros and Docker Desktop.
  foreach ($root in "$env:LOCALAPPDATA\wsl", "$env:LOCALAPPDATA\Docker", "$env:LOCALAPPDATA\Packages") {
    if (-not (Test-Path -LiteralPath $root)) { continue }
    $depth = 3; if ($root -like '*\Packages') { $depth = 2 }
    foreach ($v in Get-ChildItem -LiteralPath $root -Filter *.vhdx -Recurse -Depth $depth -File -ErrorAction SilentlyContinue) {
      Add-Consumer 'virtual disk' $v.FullName $v.Length $false 'WSL/Docker disk; shrinks only via the tool itself (docker system prune, wsl --manage <distro> --set-sparse true)'
    }
  }
  try { foreach ($pf in Get-CimInstance Win32_PageFileUsage) { Add-Consumer 'pagefile' $pf.Name ([int64]$pf.AllocatedBaseSize * 1MB) $false 'managed by Windows; leave it' } } catch { $notes.Add("consumers pagefile: $($_.Exception.Message)") }
  $named = @(
    @("$env:USERPROFILE\.ollama", 'Ollama models: ollama list / ollama rm <model>'),
    @("$env:USERPROFILE\.lmstudio", 'LM Studio models: delete from the app'),
    @("$env:USERPROFILE\.cache", 'tool caches (huggingface, puppeteer, ...)'),
    @("$env:USERPROFILE\.docker", 'Docker config and cache')
  )
  $seen = @{}
  foreach ($n in $named) { if (Test-Path -LiteralPath $n[0]) { $s = Get-WcDirSize $n[0] 0 @() 8; Add-Consumer 'folder' $n[0] $s.Bytes $s.Partial $n[1]; $seen[$n[0].ToLower()] = $true } }
  # Top-level folders of the profile and of the system drive, each capped, whole pass capped at 100 s.
  $skip = 'windows', 'program files', 'program files (x86)', 'programdata', 'users', '$recycle.bin', 'system volume information', 'recovery', 'appdata'
  $tops = @()
  foreach ($base in $env:USERPROFILE, "$env:SystemDrive\") {
    try { $tops += @(Get-ChildItem -LiteralPath $base -Directory -Force -ErrorAction Stop | Where-Object { $skip -notcontains $_.Name.ToLower() -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) }) } catch { $notes.Add("consumers ${base}: $($_.Exception.Message)") }
  }
  $unscanned = 0
  foreach ($d in $tops) {
    if ($seen.ContainsKey($d.FullName.ToLower())) { continue }
    if ($budget.Elapsed.TotalSeconds -gt 100) { $unscanned++; continue }
    $s = Get-WcDirSize $d.FullName 0 @() 5
    if ($s.Bytes -ge 1GB -or $s.Partial) { Add-Consumer 'folder' $d.FullName $s.Bytes $s.Partial '' }
  }
  if ($unscanned) { $notes.Add("consumers: $unscanned top-level folders not sized (time budget)") }
  $script:consumers = @($rows.ToArray() | Sort-Object { -[int64]$_.bytes } | Select-Object -First 30)
}

# ---- Write outputs -----------------------------------------------------------------
$inventory = [ordered]@{
  generated = (ConvertTo-WcIso $now); runDir = $RunDir; system = $system
  boot = $boot; bootSignals = $bootSignals; bootDegraders = $bootDegraders; serviceCounts = $serviceCounts
  win32 = $win32; appx = $appx; startup = $startup; services = $services; tasks = $tasks; disk = $disk; oneDrive = $oneDrive; largestConsumers = $consumers
  notes = @($notes)
}
Write-WcJson $inventory (Join-Path $RunDir 'inventory.json') 6

# candidates.txt: compact, one line per item, for the model to read in one pass.
$L = New-Object System.Collections.Generic.List[string]
function U($u) { $s = $u.bucket; if ($null -ne $u.daysSince) { $s += " ($($u.daysSince)d ago)" }; if ($u.onPath) { $s += ' on-PATH' }; if (-not $u.matchable) { $s += ' unmatchable' }; $s }
$L.Add("# winclean candidates  $($inventory.generated)")
$L.Add("# run dir: $RunDir")
if ($system) { $L.Add("# $($system.os) build $($system.build) | up $($system.uptimeHours) h | disk $($system.diskFreeGB)/$($system.diskSizeGB) GB free ($($system.diskFreePct)%) | admin=$($system.isAdmin) | pendingReboot=$($system.pendingReboot)") }
if ($serviceCounts) { $L.Add("# services: $($serviceCounts.running) running, $($serviceCounts.auto) auto-start, $($serviceCounts.total) total") }
$L.Add('')
$L.Add('## BOOT (last boots, seconds)')
$L.Add("unclean shutdowns in the last 30 days: $($bootSignals.uncleanShutdowns30d) | firmware phase before Windows starts, recent boots (s, approximate): $(@($bootSignals.firmwareSecRecent) -join ', ')")
if (@($boot).Count) { foreach ($b in $boot) { $L.Add("$($b.time)  total=$($b.bootSec)  main=$($b.mainPathSec)  postboot=$($b.postBootSec)") } } else { $L.Add('(boot events unreadable without admin, or none logged)') }
if (@($bootDegraders).Count) { $L.Add('## BOOT DEGRADERS flagged by Windows in the last 60 days'); foreach ($b in $bootDegraders) { $L.Add("[$($b.kind)] $($b.name)  avg=$($b.avgSec)s  x$($b.times)  $($b.file)") } }
$L.Add('')
$L.Add('## STARTUP ITEMS (enabled first)  [state] source | entry | owning app [its usage] | company | command')
foreach ($s in ($startup | Sort-Object { -[int]$_.enabled }, { $_.source })) { $L.Add(("[{0}] {1} | {2} | app: {3} {4} | {5} | {6}" -f $(if ($s.enabled) { 'ON ' } else { 'off' }), $s.source, $s.name, $(if ($s.owner) { $s.owner } else { '?' }), $(if ($s.ownerUsage) { "[$($s.ownerUsage)]" } else { '' }), $s.company, $s.command)) }
$L.Add('')
$L.Add('## NON-MICROSOFT SERVICES (auto-start or running)')
foreach ($s in ($services | Where-Object { $_.startMode -eq 'Auto' -or $_.state -eq 'Running' } | Sort-Object { $_.class }, { $_.name })) { $L.Add(("[{0}] {1} | {2} | {3}{4} | {5} | {6}" -f $s.class, $s.name, $s.displayName, $s.startMode, $(if ($s.delayedAuto) { '-delayed' } else { '' }), $s.state, $s.company)) }
$L.Add("(plus $(@($services | Where-Object { $_.startMode -ne 'Auto' -and $_.state -ne 'Running' }).Count) non-Microsoft services that are manual/disabled and stopped: no action needed)")
$L.Add('')
$L.Add('## SCHEDULED TASKS outside \Microsoft\ (enabled)')
foreach ($t in ($tasks | Where-Object { $_.state -ne 'Disabled' } | Sort-Object { $_.taskPath }, { $_.taskName })) { $L.Add("$($t.taskPath)$($t.taskName) | $($t.triggers) | last=$($t.lastRun) | $($t.action)") }
$L.Add('')
$L.Add('## WIN32 PROGRAMS  [class] name | publisher | size | usage | scope')
foreach ($a in ($win32 | Where-Object { $_.class -ne 'system-component' } | Sort-Object { $_.class }, { $_.usage.bucket }, { -[int]$_.sizeMB })) { $L.Add(("[{0}] {1} | {2} | {3} | {4} | {5}" -f $a.class, $a.name, $a.publisher, $(if ($a.sizeMB) { "$($a.sizeMB) MB" } else { '?' }), $(if ($a.orphan) { 'ORPHAN ENTRY (program files already gone)' } else { (U $a.usage) }), $a.scope)) }
$L.Add("(plus $(@($win32 | Where-Object { $_.class -eq 'system-component' }).Count) hidden system components: never touched)")
$L.Add('')
$L.Add('## STORE / INBOX APPS  [class] name (friendly) | usage')
foreach ($a in ($appx | Where-Object { $_.class -ne 'protected' } | Sort-Object { $_.class }, { $_.usage.bucket }, { $_.name })) { $L.Add(("[{0}] {1} ({2}) | {3}" -f $a.class, $a.name, $a.friendlyName, (U $a.usage))) }
$L.Add("(plus $(@($appx | Where-Object { $_.class -eq 'protected' }).Count) protected packages: frameworks, OS components, codecs, Store)")
$L.Add('')
$L.Add('## RECLAIMABLE DISK  target | size | admin | note')
foreach ($d in $disk) { $L.Add(("{0} | {1}{2} | admin={3} | {4}" -f $d.target, $(if ($d.denied -gt 0 -and -not $d.bytes) { 'unreadable without admin' } else { $d.size }), $(if ($d.partial) { '+ (partial scan)' } else { '' }), $d.needsAdmin, $d.note)) }
$safeT = 'user-temp', 'windows-temp', 'crash-dumps', 'system-dumps', 'delivery-optimization'
$askT = 'recycle-bin', 'npm-cache', 'pip-cache', 'uv-cache', 'yarn-cache', 'pnpm-store'
$safeSum = [int64](($disk | Where-Object { $safeT -contains $_.target -and $_.bytes } | ForEach-Object { [int64]$_.bytes } | Measure-Object -Sum).Sum)
$askSum = [int64](($disk | Where-Object { $askT -contains $_.target -and $_.bytes } | ForEach-Object { [int64]$_.bytes } | Measure-Object -Sum).Sum)
$L.Add("SUBTOTALS (measured only): safe set $(Format-WcSize $safeSum) + component-store (unmeasured) | ask-first set up to $(Format-WcSize $askSum)")
$L.Add('')
$L.Add('## LARGEST CONSUMERS (report only; where the disk actually went; "+" = scan capped, real size is larger)')
foreach ($c in $consumers) { $L.Add(("{0}{1} | {2} | {3} | {4}" -f $c.size, $(if ($c.partial) { '+' } else { '' }), $c.label, $c.path, $c.hint)) }
$L.Add('')
if ($oneDrive) { $L.Add("## ONEDRIVE: accounts=$($oneDrive.accounts); folders redirected into OneDrive: $(if (@($oneDrive.redirectedFolders).Count) { @($oneDrive.redirectedFolders) -join ', ' } else { 'none' })"); $L.Add('') }
if ($notes.Count) { $L.Add('## NOTES (sections that could not be read)'); foreach ($n in $notes) { $L.Add("- $n") } }
[IO.File]::WriteAllLines((Join-Path $RunDir 'candidates.txt'), $L, (New-Object Text.UTF8Encoding($false)))

Write-Output "RUNDIR=$RunDir"
Write-Output ("win32={0} appx={1} startup={2} services(non-MS)={3} tasks={4} notes={5} seconds={6}" -f @($win32).Count, @($appx).Count, @($startup).Count, @($services).Count, @($tasks).Count, $notes.Count, [int]$totalTimer.Elapsed.TotalSeconds)
