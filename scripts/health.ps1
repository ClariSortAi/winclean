#requires -Version 5.1
<#
winclean health check. READ ONLY.
Snapshot the things a cleanup could break, plus the speed metrics it should improve.
  health.ps1 -OutFile <runDir>\health-before.json
  health.ps1 -OutFile <runDir>\health-after.json -Compare <runDir>\health-before.json
With -Compare it prints REGRESSION lines for anything that got worse and exits 2 if any.
#>
param([Parameter(Mandatory = $true)][string]$OutFile, [string]$Compare)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$notes = New-Object System.Collections.Generic.List[string]
function Try-Get([string]$name, [scriptblock]$body) { try { & $body } catch { $notes.Add("${name}: $($_.Exception.Message)"); $null } }

$os = Get-CimInstance Win32_OperatingSystem
$disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"

$internet = Try-Get 'internet' { $r = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 10; ($r.Content -match 'Microsoft Connect Test') }
$dns = Try-Get 'dns' { [bool]([Net.Dns]::GetHostAddresses('www.microsoft.com').Count) }
$problemDevices = Try-Get 'devices' { @(Get-PnpDevice -PresentOnly | Where-Object { $_.Status -ne 'OK' -and $_.Class -ne $null } | ForEach-Object { "$($_.Class): $($_.FriendlyName) [$($_.Status)]" } | Sort-Object) }
$audio = Try-Get 'audio' { @(Get-PnpDevice -PresentOnly -Class AudioEndpoint | Where-Object Status -eq 'OK').Count }
$displays = Try-Get 'display' { @(Get-PnpDevice -PresentOnly -Class Display | Where-Object Status -eq 'OK').Count }
$netUp = Try-Get 'adapters' { @(Get-NetAdapter | Where-Object Status -eq 'Up' | ForEach-Object Name | Sort-Object) }
$defender = Try-Get 'defender' { $m = Get-MpComputerStatus; [ordered]@{ antivirusEnabled = $m.AntivirusEnabled; realTime = $m.RealTimeProtectionEnabled } }
$firewall = Try-Get 'firewall' { @(Get-NetFirewallProfile | Where-Object Enabled | ForEach-Object Name | Sort-Object) }

# Core services: state must not get worse. (Demand-start ones are allowed to be stopped.)
$coreNames = 'Winmgmt', 'EventLog', 'RpcSs', 'Dnscache', 'BFE', 'mpssvc', 'WinDefend', 'Audiosrv', 'AudioEndpointBuilder', 'LanmanWorkstation', 'Schedule', 'Themes', 'UserManager', 'ProfSvc', 'Power', 'nsi', 'Dhcp', 'CryptSvc', 'WlanSvc', 'Spooler', 'StateRepository', 'AppXSvc', 'wuauserv', 'BITS', 'TrustedInstaller', 'msiserver', 'SysMain', 'WSearch'
$core = [ordered]@{}
foreach ($s in Get-CimInstance Win32_Service | Where-Object { $coreNames -contains $_.Name }) { $core[$s.Name] = "$($s.StartMode)/$($s.State)" }

$winget = Try-Get 'winget' { $v = (& winget.exe --version) 2>$null; "$v".Trim() }
$store = Try-Get 'store' { [bool](Get-AppxPackage -Name Microsoft.WindowsStore) }
$since = (Get-Date).AddHours(-24); if ($os.LastBootUpTime -gt $since) { $since = $os.LastBootUpTime }
$svcErrors = Try-Get 'service-errors' { @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Level = 1, 2; StartTime = $since } -MaxEvents 50 -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Id): " + ("$($_.Message)" -split "`n")[0].Trim() } | Sort-Object -Unique) }
$boot = Try-Get 'boot' { (Get-WcBootEvents | Select-Object -First 1) }

$startupOn = Try-Get 'startup-count' {
  $n = 0
  foreach ($rk in @(@('HKCU', 'Run', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'), @('HKLM', 'Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'), @('HKLM', 'Run32', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'))) {
    if (-not (Test-Path $rk[2])) { continue }
    $key = Get-Item $rk[2]
    foreach ($vn in $key.GetValueNames()) {
      if (-not $vn) { continue }
      $on = $true
      try { $b = (Get-ItemProperty -LiteralPath "$($rk[0]):\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\$($rk[1])" -Name $vn -ErrorAction Stop).$vn; if ($b -is [byte[]] -and $b.Length -gt 0) { $on = (($b[0] % 2) -eq 0) } } catch { $on = $true }
      if ($on) { $n++ }
    }
  }
  $n
}

$h = [ordered]@{
  taken             = (ConvertTo-WcIso (Get-Date))
  lastBoot          = (ConvertTo-WcIso $os.LastBootUpTime)
  internet          = $internet
  dns               = $dns
  networkAdaptersUp = $netUp
  audioEndpoints    = $audio
  displayAdapters   = $displays
  problemDevices    = $problemDevices
  defender          = $defender
  firewallProfiles  = $firewall
  coreServices      = $core
  winget            = $winget
  storePresent      = $store
  serviceErrors     = $svcErrors
  metrics           = [ordered]@{
    processes       = @(Get-Process).Count
    runningServices = @(Get-CimInstance Win32_Service -Filter "State='Running'").Count
    autoServices    = @(Get-CimInstance Win32_Service -Filter "StartMode='Auto'").Count
    startupRunOn    = $startupOn
    commitGB        = [math]::Round(($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1MB, 1)
    ramUsedGB       = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)
    diskFreeGB      = [math]::Round($disk.FreeSpace / 1GB, 1)
    lastBootSec     = $(if ($boot) { $boot.bootSec } else { $null })
  }
  notes             = $notes.ToArray()
}
Write-WcJson $h $OutFile 5

Write-Output ("internet={0} dns={1} audio={2} display={3} defender={4} store={5} winget={6}" -f $internet, $dns, $audio, $displays, $(if ($defender) { $defender.realTime } else { '?' }), $store, $winget)
Write-Output ("processes={0} runningServices={1} autoServices={2} startupRunOn={3} commitGB={4} diskFreeGB={5} lastBootSec={6}" -f $h.metrics.processes, $h.metrics.runningServices, $h.metrics.autoServices, $h.metrics.startupRunOn, $h.metrics.commitGB, $h.metrics.diskFreeGB, $h.metrics.lastBootSec)
foreach ($pd in @($problemDevices)) { Write-Output "pre-existing problem device: $pd" }

if ($Compare) {
  $b = Read-WcJson $Compare
  $reg = New-Object System.Collections.Generic.List[string]
  if ($b.internet -and -not $internet) { $reg.Add('internet connectivity lost') }
  if ($b.dns -and -not $dns) { $reg.Add('DNS resolution lost') }
  if ([int]$audio -lt [int]$b.audioEndpoints) { $reg.Add("audio endpoints $($b.audioEndpoints) -> $audio") }
  if ([int]$displays -lt [int]$b.displayAdapters) { $reg.Add("display adapters $($b.displayAdapters) -> $displays") }
  foreach ($a in @($b.networkAdaptersUp)) { if (@($netUp) -notcontains $a) { $reg.Add("network adapter no longer up: $a") } }
  foreach ($d in @($problemDevices)) { if (@($b.problemDevices) -notcontains $d) { $reg.Add("new problem device: $d") } }
  if ($b.defender -and $b.defender.realTime -and $defender -and -not $defender.realTime) { $reg.Add('Defender real-time protection turned off') }
  foreach ($p in @($b.firewallProfiles)) { if (@($firewall) -notcontains $p) { $reg.Add("firewall profile disabled: $p") } }
  foreach ($p in $b.coreServices.PSObject.Properties) {
    $nowState = $core[$p.Name]
    if (-not $nowState) { $reg.Add("core service missing: $($p.Name)"); continue }
    if ($p.Value -like '*/Running' -and $nowState -notlike '*/Running') { $reg.Add("core service $($p.Name): $($p.Value) -> $nowState") }
    if ($p.Value -notlike 'Disabled/*' -and $nowState -like 'Disabled/*') { $reg.Add("core service $($p.Name) is now Disabled") }
  }
  if ($b.winget -and -not $winget) { $reg.Add('winget no longer runs') }
  if ($b.storePresent -and -not $store) { $reg.Add('Microsoft Store package missing') }
  foreach ($e in @($svcErrors)) { if (@($b.serviceErrors) -notcontains $e) { $reg.Add("new service error: $e") } }
  Write-Output '--- compared with baseline ---'
  foreach ($m in 'processes', 'runningServices', 'autoServices', 'startupRunOn', 'commitGB', 'ramUsedGB', 'diskFreeGB', 'lastBootSec') { Write-Output ("{0}: {1} -> {2}" -f $m, $b.metrics.$m, $h.metrics.$m) }
  if ($reg.Count) { foreach ($r in $reg) { Write-Output "REGRESSION: $r" }; exit 2 } else { Write-Output 'No regressions.' }
}
