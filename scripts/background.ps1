#requires -Version 5.1
<#
winclean background snapshot. READ ONLY. Where the RAM and the network go while idle.

  powershell.exe -NoProfile -ExecutionPolicy Bypass -File background.ps1 -RunDir <runDir> [-SampleSec 20]
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File background.ps1 -RunDir <runDir> -Compare <older background.json>

- RAM per OWNER: child processes (WebView2, Electron/Chromium helpers) are folded into the
  app that started them; svchost processes are named by the services they host.
- "bg" = no process of that owner has a window: it runs whether or not you use it.
- Network: idle traffic on physical adapters over -SampleSec seconds, plus established TCP
  connections per owner. Per-process byte counts are not available without ETW; the
  connection count says who is talking, the adapter rate says how much in total.
- Tweak states for every entry of $WcTweaks (common.ps1).
Writes background.json + background.txt in RunDir. Uses inventory.json there if present.
Keep the machine idle during the sample (do not type, stream or download).
#>
param([Parameter(Mandatory = $true)][string]$RunDir, [int]$SampleSec = 20, [string]$Compare, [string]$Tag = 'background')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'common.ps1')
$notes = New-Object System.Collections.Generic.List[string]
function Try-Get([string]$name, [scriptblock]$body) { try { & $body } catch { $notes.Add("${name}: $($_.Exception.Message) [line $($_.InvocationInfo.ScriptLineNumber)]"); $null } }

$inv = $null; $invPath = Join-Path $RunDir 'inventory.json'
if (Test-Path -LiteralPath $invPath) { $inv = Try-Get 'inventory' { Read-WcJson $invPath } }

# ---- Known Windows / app background processes and the lever for each -------------------
# exe name (lowercase) -> @(category, hint). category: core = leave, optional = a lever exists.
$known = @{
  'widgets.exe'               = @('optional', 'Widgets board: tweak widgets-off')
  'widgetservice.exe'         = @('optional', 'Widgets board: tweak widgets-off')
  'phoneexperiencehost.exe'   = @('optional', 'Phone Link: background permission Never (backgroundApps Microsoft.YourPhone) or uninstall')
  'crossdeviceservice.exe'    = @('optional', 'Cross-device (phone) service: Settings > Bluetooth & devices > Mobile devices > off')
  'crossdeviceresume.exe'     = @('optional', 'Cross-device resume: Settings > Bluetooth & devices > Mobile devices > off')
  'msedge.exe'                = @('optional', 'Edge running with no window = Startup Boost / background mode: tweak edge-resident-off')
  'chrome.exe'                = @('optional', 'Chrome running with no window = background mode: tweak chrome-background-off')
  'onedrive.exe'              = @('optional', 'one instance per signed-in OneDrive account; sign out of accounts you do not sync')
  'onedrive.sync.service.exe' = @('optional', 'OneDrive sync service')
  'vmmem'                     = @('optional', 'WSL/Docker VM: cap it in %USERPROFILE%\.wslconfig ([wsl2] memory=8GB, [experimental] autoMemoryReclaim=gradual) or run wsl --shutdown when idle')
  'vmmemwsl'                  = @('optional', 'WSL/Docker VM: cap it in %USERPROFILE%\.wslconfig ([wsl2] memory=8GB, [experimental] autoMemoryReclaim=gradual) or run wsl --shutdown when idle')
  'ollama.exe'                = @('optional', 'Ollama keeps a model loaded for OLLAMA_KEEP_ALIVE (default 5m); ollama ps / ollama stop <model>')
  'ollama app.exe'            = @('optional', 'Ollama tray app')
  'msmpeng.exe'               = @('core', 'Defender antivirus')
  'mpdefendercoreservice.exe' = @('core', 'Defender')
  'searchhost.exe'            = @('core', 'Start search UI')
  'startmenuexperiencehost.exe' = @('core', 'Start menu')
  'shellexperiencehost.exe'   = @('core', 'taskbar / notifications UI')
  'textinputhost.exe'         = @('core', 'touch keyboard, emoji panel, IME')
  'explorer.exe'              = @('core', 'desktop and taskbar')
  'dwm.exe'                   = @('core', 'Desktop Window Manager (if it grows past ~1 GB, /freeram can restart it)')
  'memory compression'        = @('core', 'compressed RAM: this SAVES memory; never disable it')
  'system'                    = @('core', 'kernel')
  'secure system'             = @('core', 'virtualization-based security (Core isolation)')
  'wmiprvse.exe'              = @('core', 'WMI provider host (busy while tools like this one query the system)')
  'taskmgr.exe'               = @('core', 'Task Manager')
  'registry'                  = @('core', 'kernel registry cache')
  'csrss.exe' = @('core', ''); 'lsass.exe' = @('core', ''); 'services.exe' = @('core', ''); 'wininit.exe' = @('core', ''); 'winlogon.exe' = @('core', ''); 'smss.exe' = @('core', ''); 'fontdrvhost.exe' = @('core', ''); 'sihost.exe' = @('core', ''); 'ctfmon.exe' = @('core', ''); 'audiodg.exe' = @('core', 'audio engine'); 'spoolsv.exe' = @('core', 'print spooler')
}
# svchost-hosted services worth naming, with their lever
$knownSvc = @{
  'DiagTrack' = 'telemetry: tweak diagtrack-off'; 'dmwappushservice' = 'telemetry push: tweak diagtrack-off'
  'MapsBroker' = 'offline maps: tweak maps-updates-off'; 'DoSvc' = 'Delivery Optimization: tweak update-p2p-off stops peer uploads (keep the service)'
  'WSearch' = 'Windows Search index: keep'; 'SysMain' = 'SysMain prefetcher: keep'
}

# ---- Processes ------------------------------------------------------------------------
$procs = @(Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId, Name, ExecutablePath)
$byPid = @{}; foreach ($p in $procs) { $byPid[[int]$p.ProcessId] = $p }
$priv = @{}
Try-Get 'perf' { foreach ($r in Get-CimInstance Win32_PerfFormattedData_PerfProc_Process) { if ($r.IDProcess -gt 0 -or $r.Name -eq 'Idle') { $priv[[int]$r.IDProcess] = [int64]$r.WorkingSetPrivate } } } | Out-Null
$win = @{}; $cpu0 = @{}
foreach ($gp in Get-Process) { try { if ($gp.MainWindowHandle -ne [IntPtr]::Zero) { $win[$gp.Id] = $true }; $cpu0[$gp.Id] = $gp.TotalProcessorTime.TotalSeconds } catch { $null = $_ } }
$svcByPid = @{}
Try-Get 'services' { foreach ($s in Get-CimInstance Win32_Service -Filter 'ProcessId > 0') { $k = [int]$s.ProcessId; if (-not $svcByPid.ContainsKey($k)) { $svcByPid[$k] = New-Object System.Collections.Generic.List[string] }; $svcByPid[$k].Add($s.Name) } } | Out-Null

# ---- Network sample (start) -------------------------------------------------------------
function Get-PhysBytes { $rx = [int64]0; $tx = [int64]0; foreach ($s in Get-NetAdapter -Physical | Where-Object Status -eq 'Up' | Get-NetAdapterStatistics) { $rx += $s.ReceivedBytes; $tx += $s.SentBytes }; @($rx, $tx) }
function Get-Tcp { @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $_.RemoteAddress -notmatch '^(127\.|::1$|0\.0\.0\.0)' -and $_.RemoteAddress -ne $_.LocalAddress }) }
$net0 = Try-Get 'net-start' { Get-PhysBytes }
$tcp0 = Try-Get 'tcp-start' { Get-Tcp }
$t0 = Get-Date
Start-Sleep -Seconds ([Math]::Max(5, $SampleSec))
$elapsed = ((Get-Date) - $t0).TotalSeconds
$net1 = Try-Get 'net-end' { Get-PhysBytes }
$tcp1 = Try-Get 'tcp-end' { Get-Tcp }
$cpu1 = @{}; foreach ($gp in Get-Process) { try { $cpu1[$gp.Id] = $gp.TotalProcessorTime.TotalSeconds } catch { $null = $_ } }
$tcpAll = @(@($tcp0) + @($tcp1) | Where-Object { $_ })
$tcpByPid = @{}; $remByPid = @{}
foreach ($c in $tcpAll) {
  $k = [int]$c.OwningProcess; $id = "$($c.LocalPort)>$($c.RemoteAddress):$($c.RemotePort)"
  if (-not $tcpByPid.ContainsKey($k)) { $tcpByPid[$k] = @{}; $remByPid[$k] = @{} }
  $tcpByPid[$k][$id] = 1; $remByPid[$k]["$($c.RemoteAddress)"] = 1
}

# ---- Attribution: fold helpers into the app that launched them -------------------------
$wvNames = @('msedgewebview2.exe')
function Get-RootPid([int]$procId) {
  $cur = $byPid[$procId]; $guard = 0
  while ($cur -and $guard -lt 12) {
    $par = $byPid[[int]$cur.ParentProcessId]
    if (-not $par) { break }
    $sameExe = ($cur.ExecutablePath -and $par.ExecutablePath -and $cur.ExecutablePath -eq $par.ExecutablePath)
    $isWv = ($wvNames -contains "$($cur.Name)".ToLower())
    if (-not ($sameExe -or $isWv)) { break }
    if ("$($par.Name)" -match '^(explorer|svchost|services|wininit|winlogon|sihost|RuntimeBroker)\.exe$') { break }
    $cur = $par; $guard++
  }
  if ($cur) { [int]$cur.ProcessId } else { $procId }
}
# A CLI started from a terminal or IDE has no window of its own but is not "background".
$userHosts = @('windowsterminal.exe', 'openconsole.exe', 'code.exe', 'cursor.exe', 'windsurf.exe', 'idea64.exe', 'pycharm64.exe')
function Test-FromTerminal([int]$procId) {
  $cur = $byPid[$procId]; $guard = 0
  while ($cur -and $guard -lt 20) { if ($userHosts -contains "$($cur.Name)".ToLower()) { return $true }; $cur = $byPid[[int]$cur.ParentProcessId]; $guard++ }
  $false
}
$appxFriendly = @{}; $startupByExe = @{}
if ($inv) {
  foreach ($a in @($inv.appx)) { if ($a.packageFullName) { $appxFriendly["$($a.packageFullName)".ToLower()] = @("$($a.friendlyName)", "$($a.name)", "$($a.packageFamilyName)") } }
  foreach ($s in @($inv.startup)) { $exe = Get-WcExePath "$($s.command)"; if ($exe) { $startupByExe[$exe.ToLower()] = "$($s.name)" } }
}
$fvCache = @{}
function Get-OwnerName($p) {
  $exe = "$($p.ExecutablePath)"
  if (-not $exe) { return @("$($p.Name)", '', '') }
  if ($exe -match '(?i)\\WindowsApps\\([^\\]+)\\') {
    $full = $Matches[1].ToLower(); $f = $appxFriendly[$full]
    if ($f) { $nm = $f[0]; if (-not $nm) { $nm = $f[1] }; return @($nm, $f[1], $f[2]) }
    return @(($Matches[1] -replace '_.*$', ''), ($Matches[1] -replace '_.*$', ''), '')
  }
  if (-not $fvCache.ContainsKey($exe)) {
    $nm = ''; try { $vi = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe); $nm = "$($vi.ProductName)".Trim(); if (-not $nm -or $nm -match '(?i)^Microsoft.{0,3}Windows.{0,3}Operating System$') { $nm = "$($vi.FileDescription)".Trim() } } catch { $nm = '' }
    if (-not $nm) { $nm = [IO.Path]::GetFileNameWithoutExtension($exe) }
    $fvCache[$exe] = $nm
  }
  @($fvCache[$exe], '', '')
}

$groups = @{}
foreach ($p in $procs) {
  $procId = [int]$p.ProcessId; if ($procId -eq 0) { continue }
  $nameL = "$($p.Name)".ToLower()
  if ($nameL -eq 'svchost.exe') {
    $svcs = @(); if ($svcByPid.ContainsKey($procId)) { $svcs = @($svcByPid[$procId] | Sort-Object) }
    $key = 'svc:' + ($svcs -join ','); $label = 'svchost: ' + ($(if ($svcs.Count) { $svcs -join ', ' } else { '(unknown)' })); $root = $p; $pkg = ''; $pfn = ''
  } else {
    $rootPid = Get-RootPid $procId; $root = $byPid[$rootPid]; if (-not $root) { $root = $p }
    $o = Get-OwnerName $root; $label = $o[0]; $pkg = $o[1]; $pfn = $o[2]
    $key = 'exe:' + ("$($root.ExecutablePath)".ToLower()); if ($key -eq 'exe:') { $key = 'name:' + "$($root.Name)".ToLower() }
    if ($svcByPid.ContainsKey($procId)) { $label = "$label (service $($svcByPid[$procId] -join ', '))" }
  }
  if (-not $groups.ContainsKey($key)) {
    $rn = "$($root.Name)".ToLower(); $kn = $known[$rn]
    $groups[$key] = [ordered]@{ owner = $label; rootExe = "$($root.ExecutablePath)"; rootName = $rn; package = $pkg; pfn = $pfn; procs = 0; privateMB = 0.0; cpuSec = 0.0; tcp = 0; remotes = @{}; hasWindow = $false; services = @(); category = ''; hint = ''; startsVia = '' }
    if ($kn) { $groups[$key].category = $kn[0]; $groups[$key].hint = $kn[1] }
    if ($nameL -eq 'svchost.exe') {
      $groups[$key].services = $svcs; $groups[$key].category = 'core'
      foreach ($s in $svcs) { if ($knownSvc.ContainsKey($s)) { $groups[$key].hint = $knownSvc[$s]; if ($knownSvc[$s] -match 'tweak') { $groups[$key].category = 'optional' } } }
    }
    $re = "$($root.ExecutablePath)".ToLower()
    if ($re -and $startupByExe.ContainsKey($re)) { $groups[$key].startsVia = "startup: $($startupByExe[$re])" }
    elseif ($svcByPid.ContainsKey([int]$root.ProcessId) -and $nameL -ne 'svchost.exe') { $groups[$key].startsVia = 'service' }
    if (-not $groups[$key].category) {
      if ($re -match '^c:\\windows\\' -or -not $re) { $groups[$key].category = 'windows' } else { $groups[$key].category = 'app' }
    }
  }
  $g = $groups[$key]
  if ($nameL -ne 'svchost.exe' -and $g.category -ne 'yours' -and @('app', 'windows') -contains $g.category -and (Test-FromTerminal $procId)) { $g.category = 'yours'; $g.startsVia = 'you started it (terminal/IDE)' }
  $g.procs++
  if ($priv.ContainsKey($procId)) { $g.privateMB += [math]::Round($priv[$procId] / 1MB, 1) }
  if ($cpu0.ContainsKey($procId) -and $cpu1.ContainsKey($procId)) { $g.cpuSec += [math]::Max(0, $cpu1[$procId] - $cpu0[$procId]) }
  if ($win.ContainsKey($procId)) { $g.hasWindow = $true }
  if ($tcpByPid.ContainsKey($procId)) { $g.tcp += $tcpByPid[$procId].Count; foreach ($r in $remByPid[$procId].Keys) { $g.remotes[$r] = 1 } }
}
$owners = @(foreach ($g in $groups.Values) {
  # The browser levers are for a browser running with NO window; an open browser is just in use.
  if (@('msedge.exe', 'chrome.exe') -contains $g.rootName -and $g.hasWindow) { $g.category = 'app'; $g.hint = '' }
  if ($g.category -eq 'yours') { $g.hasWindow = $true }
  [pscustomobject]@{ owner = $g.owner; category = $g.category; bg = (-not $g.hasWindow); procs = $g.procs; privateMB = [math]::Round($g.privateMB, 0); cpuSec = [math]::Round($g.cpuSec, 1); tcp = $g.tcp; remoteHosts = $g.remotes.Count; startsVia = $g.startsVia; hint = $g.hint; package = $g.package; pfn = $g.pfn; services = $g.services; rootExe = $g.rootExe }
}) | Sort-Object privateMB -Descending

# ---- Memory totals --------------------------------------------------------------------
$os = Get-CimInstance Win32_OperatingSystem
$pm = Try-Get 'perf-memory' { Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory }
$mem = [ordered]@{
  totalGB     = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
  inUseGB     = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)
  availableGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
  committedGB = $(if ($pm) { [math]::Round($pm.CommittedBytes / 1GB, 1) } else { [math]::Round(($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1MB, 1) })
  standbyGB   = $(if ($pm) { [math]::Round(($pm.StandbyCacheNormalPriorityBytes + $pm.StandbyCacheReserveBytes + $pm.StandbyCacheCoreBytes) / 1GB, 1) } else { $null })
  bgPrivateGB = [math]::Round((($owners | Where-Object { $_.bg } | Measure-Object privateMB -Sum).Sum) / 1KB, 1)
  processes   = $procs.Count
}
$netRate = $null
if ($net0 -and $net1) { $netRate = [ordered]@{ seconds = [math]::Round($elapsed, 0); downKBs = [math]::Round(($net1[0] - $net0[0]) / 1KB / $elapsed, 1); upKBs = [math]::Round(($net1[1] - $net0[1]) / 1KB / $elapsed, 1) } }
$tcpTotal = @($tcpAll | ForEach-Object { "$($_.OwningProcess)|$($_.LocalPort)>$($_.RemoteAddress):$($_.RemotePort)" } | Sort-Object -Unique).Count

# ---- Tweaks and background permissions ----------------------------------------------------
$tweaks = @(foreach ($t in $script:WcTweaks) { [pscustomobject]@{ id = $t.id; group = $t.group; admin = $t.admin; state = (Get-WcTweakState $t); title = $t.title; cost = $t.cost } })
$bgApps = @()
Try-Get 'background-apps' {
  $base = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications'
  $seen = @{}
  $script:bgApps = @(foreach ($o in $owners) {
    if (-not $o.pfn -or -not $o.bg) { continue }
    if ($seen.ContainsKey($o.pfn)) { $seen[$o.pfn].privateMB += $o.privateMB; $seen[$o.pfn].tcp += $o.tcp; continue }
    $k = Get-Item -LiteralPath (Join-Path $base $o.pfn) -ErrorAction SilentlyContinue
    $never = ($k -and $k.GetValue('DisabledByUser') -eq 1)
    $cls = 'other'; $pk = Get-AppxPackage | Where-Object { $_.PackageFamilyName -eq $o.pfn } | Select-Object -First 1; if ($pk) { $cls = Get-WcAppxClass $pk }
    $row = [pscustomobject]@{ package = $o.package; friendly = $o.owner; pfn = $o.pfn; class = $cls; privateMB = $o.privateMB; tcp = $o.tcp; permission = $(if ($never) { 'Never' } else { 'default' }) }
    $seen[$o.pfn] = $row; $row
  })
} | Out-Null

$snap = [ordered]@{
  taken = (ConvertTo-WcIso (Get-Date)); uptimeHours = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1); lastBoot = (ConvertTo-WcIso $os.LastBootUpTime)
  memory = $mem; network = [ordered]@{ idle = $netRate; establishedTcp = $tcpTotal }
  owners = $owners; tweaks = $tweaks; backgroundApps = $bgApps; notes = $notes.ToArray()
}
Write-WcJson $snap (Join-Path $RunDir "$Tag.json") 6

# ---- Text report ------------------------------------------------------------------------
$L = New-Object System.Collections.Generic.List[string]
$L.Add("# winclean background  $($snap.taken)  (uptime $($snap.uptimeHours) h; compare snapshots taken at similar uptime)")
$L.Add('')
$L.Add('## MEMORY')
$L.Add("total $($mem.totalGB) GB | in use $($mem.inUseGB) GB | available $($mem.availableGB) GB (includes standby cache $($mem.standbyGB) GB, which is reusable) | committed $($mem.committedGB) GB | processes $($mem.processes)")
$L.Add("owners with NO window hold $($mem.bgPrivateGB) GB private memory")
$L.Add('')
$L.Add('## NETWORK (idle)')
if ($netRate) { $L.Add("physical adapters over $($netRate.seconds)s: down $($netRate.downKBs) KB/s, up $($netRate.upKBs) KB/s | established TCP connections: $tcpTotal") } else { $L.Add('adapter counters unreadable') }
$L.Add('')
$L.Add('## TOP OWNERS BY PRIVATE RAM  [bg = no window] category | owner | MB | procs | cpu s in sample | tcp/remote hosts | starts via | lever')
foreach ($o in ($owners | Select-Object -First 45)) {
  $bgMark = '  '; if ($o.bg) { $bgMark = 'bg' }
  $L.Add(("[{0}] {1,-8} | {2} | {3} MB | {4} | {5} | {6}/{7} | {8} | {9}" -f $bgMark, $o.category, $o.owner, $o.privateMB, $o.procs, $o.cpuSec, $o.tcp, $o.remoteHosts, $o.startsVia, $o.hint))
}
$L.Add('')
$L.Add('## TALKING ON THE NETWORK (owners with established connections, most first)')
foreach ($o in ($owners | Where-Object { $_.tcp -gt 0 } | Sort-Object tcp -Descending | Select-Object -First 25)) { $bgt = ''; if ($o.bg) { $bgt = ' [bg]' }; $L.Add("$($o.tcp) conn, $($o.remoteHosts) hosts | $($o.owner)$bgt | $($o.category)") }
$L.Add('')
$L.Add('## STORE APPS RUNNING WITH NO WINDOW  package | name | class | MB | tcp | background permission')
foreach ($b in $bgApps) { $L.Add("$($b.package) | $($b.friendly) | $($b.class) | $($b.privateMB) MB | $($b.tcp) | $($b.permission)") }
$L.Add('')
$L.Add('## TWEAKS  id | group | state | admin | what it does | what it costs')
foreach ($t in $tweaks) { $L.Add("$($t.id) | $($t.group) | $($t.state) | admin=$($t.admin) | $($t.title) | $($t.cost)") }
if ($notes.Count) { $L.Add(''); $L.Add('## NOTES'); foreach ($n in $notes) { $L.Add("- $n") } }

if ($Compare) {
  $old = Read-WcJson $Compare
  $L.Add(''); $L.Add("## COMPARED WITH $($old.taken) (uptime then $($old.uptimeHours) h, now $($snap.uptimeHours) h)")
  foreach ($m in 'inUseGB', 'committedGB', 'bgPrivateGB', 'processes') { $L.Add("${m}: $($old.memory.$m) -> $($mem.$m)") }
  if ($old.network.idle -and $netRate) { $L.Add("idle network down/up KB/s: $($old.network.idle.downKBs)/$($old.network.idle.upKBs) -> $($netRate.downKBs)/$($netRate.upKBs)") }
  $L.Add("established TCP: $($old.network.establishedTcp) -> $tcpTotal")
  $oldMap = @{}; foreach ($o in @($old.owners)) { $oldMap["$($o.owner)"] = $o }
  $newMap = @{}; foreach ($o in $owners) { $newMap["$($o.owner)"] = $o }
  foreach ($o in @($old.owners) | Where-Object { $_.bg -and $_.privateMB -ge 20 -and -not $newMap.ContainsKey("$($_.owner)") }) { $L.Add("GONE: $($o.owner) ($($o.privateMB) MB, $($o.tcp) conn)") }
  foreach ($o in $owners | Where-Object { $_.bg -and $_.privateMB -ge 50 -and -not $oldMap.ContainsKey("$($_.owner)") }) { $L.Add("NEW: $($o.owner) ($($o.privateMB) MB, $($o.tcp) conn)") }
  foreach ($t in @($old.tweaks)) { $now = $tweaks | Where-Object { $_.id -eq $t.id }; if ($t.state -eq 'applied' -and $now -and $now.state -ne 'applied' -and $now.state -ne 'n/a') { $L.Add("REVERTED: tweak $($t.id) is now $($now.state) (a Windows or app update may have reset it)") } }
}
[IO.File]::WriteAllLines((Join-Path $RunDir "$Tag.txt"), $L, (New-Object Text.UTF8Encoding($false)))
Write-Output "BACKGROUND=$(Join-Path $RunDir "$Tag.txt")"
Write-Output ("inUseGB={0} committedGB={1} bgPrivateGB={2} processes={3} idleDownKBs={4} idleUpKBs={5} tcp={6} notes={7}" -f $mem.inUseGB, $mem.committedGB, $mem.bgPrivateGB, $mem.processes, $netRate.downKBs, $netRate.upKBs, $tcpTotal, $notes.Count)
