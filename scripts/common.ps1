# winclean shared definitions. Dot-sourced by inventory.ps1, health.ps1 and apply.ps1.
# Windows PowerShell 5.1 syntax only. ASCII only.
# The protection lists below are the single source of truth: inventory.ps1 uses them to
# label items, apply.ps1 uses them to REFUSE actions. Change them here, nowhere else.

# ---- Appx (Store / inbox apps) ------------------------------------------------------

# Known consumer extras. Safe to remove for the current user; reinstallable from the Store.
$script:WcBloatAppx = @(
  '^Microsoft\.Bing(News|Weather|Search|Finance|Sports)$', '^Microsoft\.News$',
  '^Microsoft\.GetHelp$', '^Microsoft\.Getstarted$', '^Microsoft\.MicrosoftSolitaireCollection$',
  '^Microsoft\.MicrosoftOfficeHub$', '^Microsoft\.People$', '^Microsoft\.PowerAutomateDesktop$',
  '^Microsoft\.Todos$', '^Microsoft\.WindowsFeedbackHub$', '^Microsoft\.WindowsMaps$',
  '^Microsoft\.ZuneMusic$', '^Microsoft\.ZuneVideo$', '^Clipchamp\.Clipchamp$',
  '^MicrosoftTeams$', '^MSTeams$', '^Microsoft\.549981C3F5F10$', '^Microsoft\.YourPhone$',
  '^Microsoft\.MixedReality\.Portal$', '^Microsoft\.Microsoft3DViewer$', '^Microsoft\.Print3D$',
  '^Microsoft\.SkypeApp$', '^Microsoft\.OutlookForWindows$', '^Microsoft\.Windows\.DevHome$',
  '^Microsoft\.Copilot$', '^Microsoft\.MicrosoftJournal$', '^Microsoft\.Whiteboard$',
  '^MicrosoftCorporationII\.MicrosoftFamily$', '^MicrosoftCorporationII\.QuickAssist$',
  '^Microsoft\.Wallet$', '^Microsoft\.Messaging$', '^Microsoft\.OneConnect$',
  '^Microsoft\.GamingApp$', '^Microsoft\.XboxApp$', '^Microsoft\.Xbox\.TCUI$',
  '^Microsoft\.XboxGameOverlay$', '^Microsoft\.XboxGamingOverlay$',
  '^Microsoft\.XboxIdentityProvider$', '^Microsoft\.XboxSpeechToTextOverlay$',
  '^Microsoft\.Edge\.GameAssist$', '^Microsoft\.StartExperiencesApp$',
  '^SpotifyAB\.', '^Disney\.', '^BytedancePte\.', '^Facebook\.', '^FACEBOOK\.',
  '^king\.com\.', '^7EE7776C\.LinkedIn', '^AmazonVideo\.', '^4DF9E0F8\.Netflix',
  '^Duolingo', '^5A894077\.McAfee', '^McAfee', '^NortonLifeLock', '^PricelinePartnerNetwork\.',
  '^ExpressVPN', '^AdobeSystemsIncorporated\.AdobeExpress', '^Evernote\.', '^CandyCrush'
)

# OS plumbing, frameworks, codecs, the Store and winget. Removing these breaks other things.
$script:WcProtectedAppx = @(
  '^Microsoft\.WindowsStore$', '^Microsoft\.StorePurchaseApp$', '^Microsoft\.DesktopAppInstaller$',
  '^Microsoft\.Winget', '^Microsoft\.VCLibs', '^Microsoft\.NET\.', '^Microsoft\.UI\.Xaml',
  '^Microsoft\.WindowsAppRuntime', '^Microsoft\.WinAppRuntime', '^MicrosoftCorporationII\.WinAppRuntime',
  '^Microsoft\.DirectX', '^Microsoft\.Services\.Store\.Engagement', '^Microsoft\.SecHealthUI$',
  '^Microsoft\.Windows\.', '^MicrosoftWindows\.', '^Windows\.', '^windows\.',
  '^Microsoft\.AAD\.', '^Microsoft\.AccountsControl', '^Microsoft\.LockApp', '^Microsoft\.BioEnrollment',
  '^Microsoft\.CredDialogHost', '^Microsoft\.ECApp', '^Microsoft\.AsyncTextService',
  '^Microsoft\.Win32WebViewHost', '^Microsoft\.MicrosoftEdge', '^Microsoft\.WebView2',
  '^Microsoft\.LanguageExperiencePack', '^Microsoft\.WidgetsPlatformRuntime',
  '^Microsoft\.(HEIF|HEVC|VP9|AV1|Webp|WebMedia|RawImage|MPEG2|AVCEncoder)',
  '^Microsoft\.ApplicationCompatibilityEnhancements', '^Microsoft\.OneDriveSync',
  '^Microsoft\.Ink\.Handwriting', '^Microsoft\.XboxGameCallableUI$', '^NcsiUwpApp$',
  '^Microsoft\.PowerShell$', '^Claude$', '^AnthropicClaude'
)

# Driver companions and hardware control panels. Removing them can drop audio effects,
# GPU settings, touchpad gestures, etc. Refused unless the action carries allowHardware=true.
$script:WcHardwareRegex = '(?i)\b(NVIDIA|Realtek|Dolby|DTS|Intel|AMD|AdvancedMicroDevices|Radeon|Ryzen|Synaptics|ELAN|Thunderbolt|Waves|MaxxAudio|Nahimic|Killer|Qualcomm|MediaTek|Goodix|Conexant|Broadcom|Alps|Wacom|Bluetooth|Chipset|Firmware|BIOS|UEFI|Fingerprint|Touchpad|Driver|Wireless LAN|WLAN|Wi-?Fi|Ethernet|Card Reader|Serial IO|Management Engine|Rapid Storage|Hotkey|System Interface Foundation|System Event Utility|HPSEU|OMEN|Logi(tech)? ?(Options|G HUB)?|Elgato|Stream Deck|Focusrite|Universal Audio|Displaylink)\b'

# ---- Win32 programs (Add/Remove Programs) -------------------------------------------

# Runtimes and platform pieces other software silently depends on, plus the tools this
# skill itself runs on. Never uninstalled.
$script:WcProtectedWin32 = '(?i)(Microsoft Visual C\+\+|Microsoft \.NET|Microsoft ASP\.NET|Windows Desktop Runtime|\.NET (Runtime|Host|Framework|Core)|Microsoft Edge|WebView2|Microsoft Update Health|Windows Subsystem for Linux|Microsoft Windows Desktop Runtime|DirectX|Vulkan Run ?Time|OpenAL|Microsoft Defender|Windows Security|Microsoft Visual Studio Tools for Office Runtime|Windows App Runtime|^Git$|^Git version|^PowerShell \d|^Claude|App Installer)'

# ---- Services ------------------------------------------------------------------------

# Non-Microsoft services that must keep starting automatically even so.
$script:WcProtectedServiceRegex = '(?i)(antivirus|anti-malware|endpoint|firewall|bitdefender|kaspersky|eset|sophos|crowdstrike|sentinel|malwarebytes|vpn|wireguard|tailscale|zerotier|openvpn|docker|wsl|hyper-v|vmware|virtualbox|backup|veeam|acronis|macrium|bitlocker|yubikey|smart ?card|printer|print|ssh)'

# ---- Background, telemetry and network tweaks (the RAM / network layer) ---------------
# The ONLY registry values, Microsoft services and Windows tasks apply.ps1 will touch for
# a "tweak" action. A plan names a tweak by id; the operations always come from here, so
# a plan cannot smuggle in an arbitrary registry write. Every op is undoable: apply.ps1
# records the prior value / start mode / task state before changing it.
#   reg  : @{ k='reg';  path='HKCU:\...'; name='X'; type='DWord'; value=0 }
#   svc  : @{ k='svc';  name='DiagTrack'; start='disabled'|'demand' }
#   task : @{ k='task'; path='\Microsoft\Windows\...\TaskName' }
# requires = a path that must exist for the tweak to apply (otherwise state is n/a).
# Values were checked on build 26200 (25H2) and against vendor policy docs, 2026-11-14.
$script:WcCdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
$script:WcTweaks = @(
  [ordered]@{ id = 'diagnostic-data-required'; group = 'telemetry'; admin = $true
    title = 'Send only required diagnostic data'
    cost = 'None in daily use. Windows Insider builds need optional data.'
    ops = @(@{ k = 'reg'; path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection'; name = 'AllowTelemetry'; type = 'DWord'; value = 1 }) },
  [ordered]@{ id = 'diagtrack-off'; group = 'telemetry'; admin = $true
    title = 'Stop the telemetry service (DiagTrack) and its push helper'
    cost = 'Diagnostic Data Viewer shows nothing; Feedback Hub cannot attach diagnostics. A feature update may turn it back on (verify reports that).'
    ops = @(@{ k = 'svc'; name = 'DiagTrack'; start = 'disabled' }, @{ k = 'svc'; name = 'dmwappushservice'; start = 'disabled' }) },
  [ordered]@{ id = 'ceip-tasks-off'; group = 'telemetry'; admin = $true
    title = 'Turn off the Customer Experience and feedback upload tasks'
    cost = 'None. (The Compatibility Appraiser stays on: Windows Update uses it.)'
    ops = @(
      @{ k = 'task'; path = '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator' },
      @{ k = 'task'; path = '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip' },
      @{ k = 'task'; path = '\Microsoft\Windows\Feedback\Siuf\DmClient' },
      @{ k = 'task'; path = '\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload' },
      @{ k = 'task'; path = '\Microsoft\Windows\Autochk\Proxy' }) },
  [ordered]@{ id = 'activity-history-off'; group = 'telemetry'; admin = $true
    title = 'Stop collecting and uploading activity history'
    cost = 'No "pick up where you left off" across devices.'
    ops = @(
      @{ k = 'reg'; path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; name = 'PublishUserActivities'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; name = 'UploadUserActivities'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'typing-data-off'; group = 'telemetry'; admin = $false
    title = 'Stop sending inking and typing data'
    cost = 'Typing and handwriting suggestions are less personalised.'
    ops = @(
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\InputPersonalization'; name = 'RestrictImplicitTextCollection'; type = 'DWord'; value = 1 },
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\InputPersonalization'; name = 'RestrictImplicitInkCollection'; type = 'DWord'; value = 1 },
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\InputPersonalization\TrainedDataStore'; name = 'HarvestContacts'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\Personalization\Settings'; name = 'AcceptedPrivacyPolicy'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'office-telemetry-off'; group = 'telemetry'; admin = $false
    requires = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun'
    title = 'Office: send no optional telemetry'
    cost = 'None. Connected experiences (Designer, translation, co-authoring) are not touched.'
    ops = @(
      @{ k = 'reg'; path = 'HKCU:\Software\Policies\Microsoft\Office\16.0\Common\ClientTelemetry'; name = 'DisableTelemetry'; type = 'DWord'; value = 1 },
      @{ k = 'reg'; path = 'HKCU:\Software\Policies\Microsoft\Office\16.0\Common\ClientTelemetry'; name = 'SendTelemetry'; type = 'DWord'; value = 3 }) },
  [ordered]@{ id = 'ads-id-off'; group = 'ads'; admin = $false
    title = 'Turn off the advertising ID and tailored experiences'
    cost = 'None; ads in apps become generic.'
    ops = @(
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo'; name = 'Enabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy'; name = 'TailoredExperiencesWithDiagnosticDataEnabled'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'suggestions-off'; group = 'ads'; admin = $false
    title = 'Stop promoted app auto-installs, Start/Settings suggestions and tips'
    cost = 'No "suggested" apps or tips. Stops Windows silently downloading promoted Store apps.'
    ops = @(
      @{ k = 'reg'; path = $script:WcCdm; name = 'SilentInstalledAppsEnabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'SystemPaneSuggestionsEnabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'SoftLandingEnabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'SubscribedContent-338388Enabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'SubscribedContent-338389Enabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'SubscribedContent-338393Enabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'SubscribedContent-353694Enabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'SubscribedContent-353696Enabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'SubscribedContent-310093Enabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement'; name = 'ScoobeSystemSettingEnabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\Siuf\Rules'; name = 'NumberOfSIUFInPeriod'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'spotlight-off'; group = 'ads'; admin = $false
    title = 'Stop Windows Spotlight lock-screen downloads and "fun facts"'
    cost = 'The lock screen keeps one picture instead of a new daily download.'
    ops = @(
      @{ k = 'reg'; path = $script:WcCdm; name = 'RotatingLockScreenEnabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = $script:WcCdm; name = 'RotatingLockScreenOverlayEnabled'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'start-web-search-off'; group = 'ads'; admin = $false
    title = 'Keep Start search local (no Bing results, no search highlights)'
    cost = 'Start search no longer shows web results. Takes effect after sign-out.'
    ops = @(
      @{ k = 'reg'; path = 'HKCU:\Software\Policies\Microsoft\Windows\Explorer'; name = 'DisableSearchBoxSuggestions'; type = 'DWord'; value = 1 },
      @{ k = 'reg'; path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings'; name = 'IsDynamicSearchBoxEnabled'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'widgets-off'; group = 'background'; admin = $true
    title = 'Turn off Widgets (the board and its background WebView processes)'
    cost = 'No Widgets board on the taskbar or Win+W.'
    ops = @(@{ k = 'reg'; path = 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh'; name = 'AllowNewsAndInterests'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'edge-resident-off'; group = 'browser'; admin = $true
    requires = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application"
    title = 'Edge: no Startup Boost, no running after it is closed'
    cost = 'Edge opens a second slower the first time; its extensions stop when it is closed. Edge settings show "managed by your organization". WebView2 apps are not affected.'
    ops = @(
      @{ k = 'reg'; path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; name = 'StartupBoostEnabled'; type = 'DWord'; value = 0 },
      @{ k = 'reg'; path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; name = 'BackgroundModeEnabled'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'chrome-background-off'; group = 'browser'; admin = $true
    requires = "$env:ProgramFiles\Google\Chrome\Application"
    title = 'Chrome: stop running after the last window is closed'
    cost = 'Chrome extensions and web-app notifications stop when Chrome is closed. Chrome shows "managed by your organization".'
    ops = @(@{ k = 'reg'; path = 'HKLM:\SOFTWARE\Policies\Google\Chrome'; name = 'BackgroundModeEnabled'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'update-p2p-off'; group = 'network'; admin = $true
    title = 'Stop uploading Windows updates to other PCs (Delivery Optimization peering)'
    cost = 'Updates come only from Microsoft; nothing else changes.'
    ops = @(@{ k = 'reg'; path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'; name = 'DODownloadMode'; type = 'DWord'; value = 0 }) },
  [ordered]@{ id = 'maps-updates-off'; group = 'network'; admin = $true
    title = 'Stop the offline-maps update service starting automatically'
    cost = 'Offline maps (if any were downloaded) no longer auto-update.'
    ops = @(@{ k = 'svc'; name = 'MapsBroker'; start = 'demand' }) }
)

function Get-WcTweak([string]$id) { $script:WcTweaks | Where-Object { $_.id -eq $id } | Select-Object -First 1 }

# State of one tweak op. Returns @{ applied = bool; exists = bool; current = <value/mode/state> }
function Get-WcOpState($op) {
  switch ($op.k) {
    'reg' {
      $cur = $null; $ex = $false
      $key = Get-Item -LiteralPath $op.path -ErrorAction SilentlyContinue
      if ($key -and ($key.GetValueNames() -contains $op.name)) { $ex = $true; $cur = $key.GetValue($op.name) }
      return @{ applied = ($ex -and "$cur" -eq "$($op.value)"); exists = $ex; current = $cur }
    }
    'svc' {
      $s = Get-CimInstance Win32_Service -Filter ("Name='{0}'" -f $op.name)
      if (-not $s) { return @{ applied = $true; exists = $false; current = $null } }
      $want = @{ disabled = 'Disabled'; demand = 'Manual' }[$op.start]
      $ok = ($s.StartMode -eq $want) -or ($op.start -eq 'demand' -and $s.StartMode -eq 'Disabled')
      return @{ applied = $ok; exists = $true; current = $s.StartMode }
    }
    'task' {
      $tp = ($op.path.Substring(0, $op.path.LastIndexOf('\') + 1)); $tn = Split-Path $op.path -Leaf
      $t = Get-ScheduledTask -TaskPath $tp -TaskName $tn -ErrorAction SilentlyContinue
      if (-not $t) { return @{ applied = $true; exists = $false; current = $null } }
      return @{ applied = ("$($t.State)" -eq 'Disabled'); exists = $true; current = "$($t.State)" }
    }
  }
}

# applied | partial | not-applied | n/a
function Get-WcTweakState($t) {
  if ($t.requires -and -not (Test-Path -LiteralPath $t.requires)) { return 'n/a' }
  $live = @($t.ops | Where-Object { $_.k -eq 'reg' -or (Get-WcOpState $_).exists })
  if ($live.Count -eq 0) { return 'n/a' }
  $done = @($live | Where-Object { (Get-WcOpState $_).applied }).Count
  if ($done -eq $live.Count) { return 'applied' }
  if ($done -eq 0) { return 'not-applied' }
  'partial'
}

function Test-WcMatchAny([string]$text, [string[]]$patterns) {
  foreach ($p in $patterns) { if ($text -cmatch $p -or $text -match $p) { return $true } }
  return $false
}

# Returns: protected | hardware | bloat | other
function Get-WcAppxClass($pkg) {
  if ($pkg.IsFramework -or $pkg.NonRemovable -or ("$($pkg.SignatureKind)" -eq 'System') -or $pkg.IsResourcePackage) { return 'protected' }
  $n = "$($pkg.Name)"
  if (Test-WcMatchAny $n $script:WcBloatAppx) { return 'bloat' }
  if (Test-WcMatchAny $n $script:WcProtectedAppx) { return 'protected' }
  # Appx names are run together (AMDRadeonSoftware), so word boundaries do not apply here.
  if ($n -cmatch 'NVIDIA|Realtek|Dolby|DTS|AppUp\.|AdvancedMicroDevices|AMD|Synaptics|ELAN|Thunderbolt|Waves|Nahimic|Killer|Qualcomm|MediaTek|SystemEventUtility|OMENCommandCenter|myHP|Hotkey|Touchpad|Fingerprint|AudioControl|AudioSwitch|Logi') { return 'hardware' }
  return 'other'
}

# Returns: protected | hardware | system-component | other
function Get-WcWin32Class([string]$name, [string]$publisher, $systemComponent) {
  if ($name -match $script:WcProtectedWin32) { return 'protected' }
  if ("$name $publisher" -match $script:WcHardwareRegex) { return 'hardware' }
  if ($systemComponent -eq 1) { return 'system-component' }
  return 'other'
}

# Returns: microsoft | protected | hardware | other
function Get-WcServiceClass([string]$name, [string]$displayName, [string]$path, [string]$company) {
  if (-not $path) { return 'microsoft' }   # kernel-hosted Windows services (LSM) report no path
  if ($company -match '(?i)microsoft' -or $path -match '(?i)\\svchost\.exe' -or $path -match '(?i)^"?[a-z]:\\windows\\') { return 'microsoft' }
  $all = "$name $displayName $path $company"
  if ($all -match $script:WcProtectedServiceRegex) { return 'protected' }
  if ($all -match $script:WcHardwareRegex) { return 'hardware' }
  return 'other'
}

# ---- Helpers ---------------------------------------------------------------------------

function Write-WcJson($object, [string]$path, [int]$depth = 8) {
  $json = $object | ConvertTo-Json -Depth $depth
  [IO.File]::WriteAllText($path, $json, (New-Object Text.UTF8Encoding($false)))
}

function Read-WcJson([string]$path) {
  ([IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)) | ConvertFrom-Json
}

function Test-WcAdmin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function ConvertTo-WcIso($dt) { if ($dt) { ([DateTime]$dt).ToString('yyyy-MM-ddTHH:mm:ss') } else { $null } }

# Extract the executable path from a service/Run-key command line.
function Get-WcExePath([string]$cmd) {
  if (-not $cmd) { return $null }
  $c = [Environment]::ExpandEnvironmentVariables($cmd.Trim())
  if ($c.StartsWith('"')) { $end = $c.IndexOf('"', 1); if ($end -gt 1) { return $c.Substring(1, $end - 1) } }
  $m = [regex]::Match($c, '^(.+?\.(exe|com|bat|cmd))(\s|$)', 'IgnoreCase')
  if ($m.Success) { return $m.Groups[1].Value }
  return ($c -split '\s+')[0]
}

# Walk a directory without following junctions. olderThanDays > 0 counts only files whose
# newest timestamp (write or creation) is older than that. Stops after maxSeconds and
# flags the result Partial. Access-denied directories are counted, not thrown.
function Get-WcDirSize([string]$path, [int]$olderThanDays = 0, [string[]]$excludeTop = @(), [int]$maxSeconds = 20) {
  $r = [pscustomobject]@{ Path = $path; Exists = $false; Bytes = [int64]0; Files = 0; Denied = 0; Partial = $false }
  if (-not $path) { return $r }
  # Test-Path throws on some access-denied system folders; treat those as "exists, unreadable".
  try { if (-not (Test-Path -LiteralPath $path -ErrorAction Stop)) { return $r } } catch { $r.Exists = $true; $r.Denied = 1; return $r }
  $r.Exists = $true
  $cut = (Get-Date).AddDays(-$olderThanDays)
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $stack = New-Object System.Collections.Stack
  $rootInfo = New-Object IO.DirectoryInfo $path
  $stack.Push($rootInfo)
  while ($stack.Count -gt 0) {
    if ($timer.Elapsed.TotalSeconds -gt $maxSeconds) { $r.Partial = $true; break }
    $d = $stack.Pop()
    try {
      foreach ($e in $d.EnumerateFileSystemInfos()) {
        if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if ($e -is [IO.DirectoryInfo]) {
          if ($d.FullName -eq $rootInfo.FullName -and $excludeTop -contains $e.Name) { continue }
          $stack.Push($e)
        } else {
          $newest = $e.LastWriteTime; if ($e.CreationTime -gt $newest) { $newest = $e.CreationTime }
          if ($olderThanDays -le 0 -or $newest -lt $cut) { $r.Bytes += $e.Length; $r.Files++ }
        }
      }
    } catch { $r.Denied++ }
  }
  return $r
}

function Format-WcSize([int64]$bytes) {
  if ($bytes -ge 1GB) { return ('{0:N1} GB' -f ($bytes / 1GB)) }
  if ($bytes -ge 1MB) { return ('{0:N0} MB' -f ($bytes / 1MB)) }
  return ('{0:N0} KB' -f ($bytes / 1KB))
}

function Test-WcPendingReboot {
  (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
  (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
}

# ---- Evidence readers that need admin on most machines -----------------------------
# Called directly by inventory.ps1 (works when elevated) and by admin-evidence.ps1
# (the one-UAC-prompt helper), so both produce identical shapes.

function Get-WcBootEvents {
  $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } -MaxEvents 5 -ErrorAction Stop
  @(foreach ($e in $ev) {
    $x = [xml]$e.ToXml(); $d = @{}
    foreach ($n in $x.Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
    [pscustomobject]@{ time = (ConvertTo-WcIso $e.TimeCreated); bootSec = [math]::Round([int64]$d['BootTime'] / 1000, 1); mainPathSec = [math]::Round([int64]$d['MainPathBootTime'] / 1000, 1); postBootSec = [math]::Round([int64]$d['BootPostBootTime'] / 1000, 1) }
  })
}

function Get-WcBootDegraders {
  $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 101, 102, 103, 106, 109; StartTime = (Get-Date).AddDays(-60) } -MaxEvents 200 -ErrorAction Stop
  $rows = foreach ($e in $ev) {
    $x = [xml]$e.ToXml(); $d = @{}
    foreach ($n in $x.Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
    $nm = $d['FriendlyName']; if (-not $nm) { $nm = $d['Name'] }
    if ($nm) { [pscustomobject]@{ Kind = $e.Id; Name = $nm; File = $d['FileName']; Ms = [int64]$d['TotalTime'] } }
  }
  @($rows | Group-Object Name | ForEach-Object {
    $kind = 'other'; switch ($_.Group[0].Kind) { 101 { $kind = 'app' } 102 { $kind = 'driver' } 103 { $kind = 'service' } }
    [pscustomobject]@{ name = $_.Name; file = $_.Group[0].File; kind = $kind; times = $_.Count; avgSec = [math]::Round((($_.Group | Measure-Object Ms -Average).Average) / 1000, 1) }
  } | Sort-Object avgSec -Descending | Select-Object -First 25)
}

# Background Activity Moderator: last execution time per executable for one user SID.
function Get-WcBam([string]$sid) {
  $out = New-Object System.Collections.Generic.List[object]
  $found = $false
  foreach ($base in 'HKLM:\SYSTEM\CurrentControlSet\Services\bam\State\UserSettings', 'HKLM:\SYSTEM\CurrentControlSet\Services\bam\UserSettings') {
    $kp = Join-Path $base $sid
    if (-not (Test-Path $kp -ErrorAction Stop)) { continue }
    $found = $true
    $key = Get-Item $kp -ErrorAction Stop
    foreach ($vn in $key.GetValueNames()) {
      $d = $key.GetValue($vn)
      if ($d -isnot [byte[]] -or $d.Length -lt 8) { continue }
      $ft = [BitConverter]::ToInt64($d, 0)
      if ($ft -le 0 -or $ft -gt 2650467743999999999) { continue }
      $out.Add([pscustomobject]@{ path = $vn; last = (ConvertTo-WcIso ([DateTime]::FromFileTime($ft))) })
    }
  }
  if (-not $found) { throw 'BAM key not found for this user' }
  , $out.ToArray()
}

# Prefetch: newest .pf write time per executable name = last launch.
function Get-WcPrefetch {
  $h = @{}
  foreach ($f in Get-ChildItem "$env:SystemRoot\Prefetch" -Filter *.pf -ErrorAction Stop) {
    $exe = ($f.BaseName -replace '-[0-9A-F]{8}$', '').ToLower()
    if (-not $h.ContainsKey($exe) -or $h[$exe] -lt $f.LastWriteTime) { $h[$exe] = $f.LastWriteTime }
  }
  @($h.GetEnumerator() | ForEach-Object { [pscustomobject]@{ exe = $_.Key; last = (ConvertTo-WcIso $_.Value) } })
}
