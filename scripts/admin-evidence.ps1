#requires -Version 5.1
<#
winclean admin-evidence. READ ONLY. Run elevated (one UAC prompt) BEFORE inventory.ps1
to collect the three things a normal user cannot read: boot timings, Prefetch last-run
times and the BAM last-execution table. Writes admin-evidence.json into the run dir;
inventory.ps1 picks it up automatically when given the same -RunDir.

  Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList `
    '-NoProfile','-ExecutionPolicy','Bypass','-File',"`"<skill>\scripts\admin-evidence.ps1`"",'-RunDir',"`"<runDir>`"",'-Sid','<user SID>'

-Sid must be the SID of the logged-on user (not the elevated account), because the
elevated process can run as a different identity.
#>
param([Parameter(Mandatory = $true)][string]$RunDir, [Parameter(Mandatory = $true)][string]$Sid)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
$notes = @()
$boot = @(); try { $boot = Get-WcBootEvents } catch { $notes += "boot-events: $($_.Exception.Message)" }
$deg = @(); try { $deg = Get-WcBootDegraders } catch { $notes += "boot-degraders: $($_.Exception.Message)" }
$bam = @(); try { $bam = Get-WcBam $Sid } catch { $notes += "bam: $($_.Exception.Message)" }
$pf = @(); try { $pf = Get-WcPrefetch } catch { $notes += "prefetch: $($_.Exception.Message)" }
Write-WcJson ([ordered]@{ collected = (ConvertTo-WcIso (Get-Date)); elevated = (Test-WcAdmin); sid = $Sid; boot = $boot; bootDegraders = $deg; bam = $bam; prefetch = $pf; notes = $notes }) (Join-Path $RunDir 'admin-evidence.json') 5
