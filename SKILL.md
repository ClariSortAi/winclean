---
name: winclean
description: >
  Guided Windows 11 cleanup that makes an old install feel new without
  breaking anything: finds unused programs, Store apps, startup items,
  services, background processes, telemetry and reclaimable disk; asks with
  AskUserQuestion before every change; applies through a script that refuses
  OS components, drivers, runtimes and security, keeps an undo record and
  verifies nothing regressed. Use whenever the user says "clean up my PC",
  "debloat Windows", "my computer is slow", "boots slow", "too many startup
  programs", "uninstall what I don't use", "remove bloatware", "free up disk
  space", "too much RAM used at idle", "what is running in the background",
  "turn off telemetry", "stop Windows phoning home", "less network traffic",
  "disable Widgets / Edge startup boost", "/winclean" or "/winclean lean" -
  even if they mention only one of those. To kill leaked processes right now
  without changing settings, use freeram.
license: MIT
---

# winclean

A Windows install feels slow for four reasons, in this order of impact:

1. Too much starts with Windows (startup entries, auto-start services, logon tasks).
2. Things keep running with no window: background Store apps, browsers kept resident
   (Edge Startup Boost, Chrome background mode), Widgets, telemetry services, VMs.
   They hold RAM and keep network connections open whether or not you use them.
3. The system drive is nearly full (under ~15 % free hurts updates, paging and SSD write speed).
4. Background agents from software nobody opens any more keep running.

Uninstalling a dormant app that runs nothing only frees disk. So rank work by what
runs at boot and in the background, then by disk space, and say so to the user
instead of promising speed from every removal. When the user's goal is RAM or
network (not disk), use `/winclean lean` and lead with `background.txt`.

"Free RAM" is the wrong number to chase: Windows fills spare RAM with standby cache
on purpose and hands it back instantly. Report **in use**, **committed** and **held
by owners with no window**; those are what this skill can lower.

The goal has two halves that pull against each other: remove everything the user
does not use, and break nothing. The resolution is the rule this skill is built on:
**evidence proposes, the user decides, the script refuses anything structural.**

## Ground rules

- Change the machine only through `scripts\apply.ps1`. It enforces the protection
  lists in `scripts\common.ps1` and writes the undo record. Do not uninstall, delete,
  or edit the registry with ad-hoc commands, even when apply refuses something.
- A `refused` result is final for this run. Tell the user why; do not work around it.
- "No launch evidence" is not "unused". CLI tools, drivers, services, plugins and
  anything started by another program never appear in launch history. Only `stale`
  and `dormant` buckets are evidence of disuse; `no-evidence` means ask neutrally.
- Never uninstall without an AskUserQuestion answer that names the item.
- Never delete personal files (Downloads, Documents, Desktop, Pictures, browser
  profiles). Report their size; the user cleans those.
- Run every script with Windows PowerShell 5.1 (`powershell.exe`), not `pwsh`:
  restore points and the Appx cmdlets need it.
- When the user asks for something on the "why not" table below, decline that part
  with its reason and still deliver everything else they asked for. A request that
  is half harmful is not a reason to do nothing.
- Precedence when rules disagree: a script refusal beats everything; then a
  category rule in `references/judgment.md` ("keep", "ask", "be careful" = ask);
  then the usage bucket. The bucket is the default, not the verdict.

Things that sound like cleanup but make Windows slower or less safe. Do not do them,
and say why if the user asks:

| Request | Why not |
|---|---|
| Clear Prefetch | It is the launch cache; clearing it slows the next boot and app starts |
| Registry cleaner / delete "orphaned" keys | No measurable gain, real breakage risk |
| Disable Defender, Firewall, Windows Update, SmartScreen | Removes protection; update service is demand-start anyway |
| Disable SysMain, Windows Search, pagefile, hibernation | Slower app launch and search, crashes under memory pressure, breaks Fast Startup |
| Remove Edge or WebView2 | Other apps (Teams, Outlook, widgets, many installers) embed WebView2 |
| Delete from `C:\Windows\Installer` or `WinSxS` by hand | Breaks repair, update and uninstall of installed software |
| Debloat scripts that remove provisioned packages or system apps wholesale | Break Start, Settings pages and feature updates |
| Disable Microsoft services to "save RAM" | Most are demand-start already; the rest are dependencies. Only the services in the `$WcTweaks` catalog (DiagTrack, dmwappushservice, MapsBroker) are changed, through `tweak` actions |
| Block Microsoft telemetry hosts in `hosts` or the firewall | Same endpoints serve Windows Update, Store, Defender cloud and activation; Defender also flags hosts edits as hijacking |
| Turn off background apps globally (`GlobalUserDisabled`, `LetAppsRunInBackground`) | Breaks notifications, alarms, Phone Link and mail sync for every app; use per-app `backgroundApps` instead |
| Disable push notifications (`WpnService`), Compatibility Appraiser, `UsoSvc`, BITS | No notifications in any app; feature updates and update scheduling break |
| Disable memory compression, "RAM cleaners", standby-list purgers | Compression saves RAM; standby is cache, so purging it makes the next app launch slower |
| Raise `SvcHostSplitThresholdInKB` to merge svchost processes | Fewer processes, same RAM, one crash takes many services down |
| Apply a third-party privacy tool's full preset (hundreds of tweaks) | Unreviewed changes, no undo here; pick the specific catalog tweaks instead |

## Modes

- `/winclean` : full guided run (steps 1-8).
- `/winclean audit` : change nothing. Also the path for "show me the plan / the
  exact list first". Do steps 1-3, build the plan for the **propose** and
  **switch off** piles (step 5) and dry-run it, then present: the dry-run list
  labelled as not yet approved, what you would not do and why, and the questions
  from step 4 written out with their options. The dry run is part of the audit
  because it is the only way to learn what is refused or needs a vendor window.
- `/winclean lean` : the RAM and network layer only. Steps 1 (inventory, health and
  `background.ps1`), 2b, 3 (memory and network picture first), 4a and 4b, 5, 6, 7.
  Skip disk cleanup and uninstalls unless a removal is the only lever for something
  that runs in the background (offer it then, as its own question).
- `/winclean verify` : after a reboot. Run step 7 against the latest run directory.
- `/winclean undo` : `scripts\undo.ps1 -Latest -DryRun`, show it, confirm, then run without `-DryRun`.

Paths used below: `$WcS` = this skill's `scripts` folder
(`$HOME\.claude\skills\winclean\scripts`), `$WcR` = the run directory under
`%LOCALAPPDATA%\winclean\runs\<timestamp>`. Shell variables do not survive between
tool calls: note the run directory once and re-declare both at the top of every
call. Set the tool timeout to 600000 ms for inventory and apply.

## 1. Baseline (read-only)

Create the run directory first so every artifact of this run lands together:

```powershell
$WcS = "$HOME\.claude\skills\winclean\scripts"
$WcR = "$env:LOCALAPPDATA\winclean\runs\$(Get-Date -Format 'yyyyMMdd-HHmmss')"
New-Item -ItemType Directory -Force $WcR | Out-Null; $WcR
```

Ask once whether to collect the admin-only evidence (one UAC prompt, read-only).
Recommend yes: without it there are no boot timings and launch history is much
thinner, so more items land in `no-evidence` and need a question. If the user
cannot answer (unattended run), skip it, carry on, and list it in the report as
the first thing to do next time.

```powershell
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
try {
  Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ErrorAction Stop -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$WcS\admin-evidence.ps1`" -RunDir `"$WcR`" -Sid $sid"
} catch { "admin evidence skipped: $($_.Exception.Message)" }
Test-Path "$WcR\admin-evidence.json"
```

Then, with or without it:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$WcS\inventory.ps1" -RunDir $WcR
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$WcS\health.ps1" -OutFile "$WcR\health-before.json"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$WcS\background.ps1" -RunDir $WcR -SampleSec 20
```

Run `background.ps1` after inventory (it reads `inventory.json` for app names and
startup links). Ask the user to leave the machine idle for its 20-second network
sample. Read `$WcR\background.txt` in full; see step 2b.

Read `$WcR\candidates.txt` in full (a few hundred lines). Do not Read
`inventory.json` whole (about 700 KB); query it when you need a field.
Its arrays: `win32[]` (name, publisher, version, sizeMB, class, scope, keyPath,
isMsi, hasQuietUninstall, orphan, location, usage), `appx[]` (name, friendlyName,
packageFullName, packageFamilyName, class, usage), `startup[]` (type, source,
name, hive, approvedKey, pfn, taskId, enabled, owner, ownerUsage, command),
`services[]`, `tasks[]`, `disk[]`, `largestConsumers[]`, plus `system`, `boot`,
`oneDrive`. `usage` = bucket, daysSince, lastUsed, evidence, runningNow, onPath,
matchable. `health.ps1` makes one HTTP request (the Windows connectivity test URL).

Check before going further:

- `pendingReboot=True` : tell the user to restart first and stop. Uninstalling on
  top of half-applied updates is how installs get corrupted.
- Any line under `## NOTES` : that data is missing; say which and carry on.
- `## BOOT` shows two signals that no cleanup fixes: unclean shutdowns (more than
  one or two a month is a stability problem worth raising before tuning anything)
  and the firmware phase (time before Windows even starts; only BIOS settings or a
  BIOS update change it). If boot is the complaint, say how much of it is outside
  what startup trimming can reach.
- Disk free under 15 % : make disk space a headline finding, and use the
  `LARGEST CONSUMERS` section to say where the space actually went. Those rows are
  report-only (virtual disks, model folders, media): give the size and the hint,
  the user decides. Do not present the cache cleanups as the fix when they are a
  small fraction of what is used.
- `pre-existing problem device` lines from health.ps1 : mention them in step 3 so a
  fault that was already there is not blamed on the cleanup later.
- `ORPHAN ENTRY` rows : the program is already gone and only a list entry remains.
  Tell the user it costs nothing and leave it; do not plan it.

## 2. Classify

Read `references/judgment.md` now. It holds the per-category guidance: which
startup items are safe to switch off, OEM utilities, updaters, dev toolchains,
what each inventory class and usage bucket means.

Sort every candidate into one of four piles:

- **Keep silently** : class `protected`/`hardware`/`system-component`; usage
  `running` or `recent`; anything on PATH or that a scheduled task, service or the
  user's own scripts point at; anything in the saved keep-list (below).
- **Propose for removal** : usage `stale` or `dormant`; class `bloat` that is not
  `running`/`recent`; duplicate old versions next to a newer one.
- **Ask neutrally** : `no-evidence` items that are not obviously infrastructure.
  Present them as "no record of you opening this" and let the user say.
- **Switch off, keep installed** : startup entries, auto-start services and logon
  tasks of software the user does use but does not need at boot. This pile gives
  the most speed for the least risk; fill it first.

## 2b. Background and telemetry (from background.txt)

Read `references/background.md` now. Then:

- Rank owners in `TOP OWNERS BY PRIVATE RAM` that are `bg` (no window) and not
  `core` or `yours`. Each one gets a lever: its startup entry (4a), a `tweak` id
  (the `lever` column), `backgroundApps` (Store app background permission ->
  Never), a vendor service or task (4a), or uninstall (only if it is also unused).
- `core` rows are Windows itself or Defender: never offer a lever. `yours` rows were
  started from a terminal or IDE: they are the user's work, not background.
- `TWEAKS` lists every catalog tweak with its state. Offer only `not-applied` and
  `partial`; `n/a` means the component is not installed. Do not offer a tweak
  whose `cost` breaks something the inventory shows the user relies on (for
  example `chrome-background-off` when a Chrome web app sends them notifications).
- `vmmem` / `vmmemWSL` and Ollama rows are report-only: give the `.wslconfig` or
  `ollama ps` hint. Do not edit `.wslconfig` for the user without being asked.
- Network: the idle rate is the total; `TALKING ON THE NETWORK` says who. A `bg`
  owner with connections that the user does not use is the strongest candidate.

Saved decisions live in `%LOCALAPPDATA%\winclean\decisions.json`:
`{ "keep": ["<exact name>", ...], "removed": [...] }`. Read it before classifying;
never ask again about a name in `keep`. Append to it in step 8. The file not
existing on a first run is normal.

## 3. Show the picture

Before any question, give the user a short summary in plain words:

- Memory: in use, committed, and how much the no-window owners hold, with the top
  five of them by name and MB. Network: idle KB/s down/up and the top talkers.
  In `lean` mode this comes first and disk is one line at most.
- What starts with Windows now: counts, and the items Windows itself flagged as
  slowing boot (`BOOT DEGRADERS`), with boot seconds when available.
- Disk: free space and percent, and the reclaimable total split into "safe caches"
  and "your call".
- How many programs and apps look unused, with total size.
- What you will not touch and why, in one line.

In `audit` mode stop here with the full proposal list.

## 4. Ask

Use AskUserQuestion. Limits: 4 questions per call, 2-4 options per question. Go in
this order so the highest-value, lowest-risk decisions come first, and so the user
can stop at any point with a useful result.

**a. Startup, services, tasks** (reversible). One multiSelect question per group of
up to 3 items, the fourth option always "Leave these on". Option label = the app's
plain name; description = what it does at boot and what turning it off costs
("Slack still works, it just opens when you click it"). Recommend, in the
description, the ones whose app is `stale`/`dormant`.

**b. Background, telemetry, network** (reversible). Group by what the user feels:

- "Stop things running when closed": `edge-resident-off`, `chrome-background-off`,
  `widgets-off`, plus `backgroundApps` for the `bg` Store apps from 2b.
- "Telemetry": `diagnostic-data-required`, `diagtrack-off`, `ceip-tasks-off`,
  `activity-history-off`, `typing-data-off`, `office-telemetry-off`.
- "Ads and suggestions": `suggestions-off`, `ads-id-off`, `spotlight-off`,
  `start-web-search-off`.
- "Network": `update-p2p-off`, `maps-updates-off`.

One multiSelect question per group (up to 3 options plus "Leave these as they are";
put a fourth tweak in a second question). Option description = the catalog `cost`,
plus MB or connections from background.txt when the tweak removes a listed owner.
For `backgroundApps`, warn when the app's notifications matter (WhatsApp, Teams,
Slack Store builds): with permission Never they arrive only while the app is open.

**c. Disk cleanup.** One multiSelect question for the safe set (old temp files,
crash dumps, Delivery Optimization cache, component store), with sizes. Separate
questions for each of: Recycle Bin, Windows.old, developer caches. Those lose
something (undelete, rollback, re-download time), so each description says what.

**d. Uninstalls.** Order by size and by confidence.

- Anything over 1 GB, any game, any dev tool, anything `no-evidence`: its own
  question. Options: "Uninstall", "Keep", "Keep, never ask again". Put size, last
  use ("last opened 211 days ago" or "no record of use") and what it is in the
  question text.
- Small, clear-cut items (`bloat` class, tiny utilities): batch up to 3 per
  multiSelect question, fourth option "Keep all of these".
- Mention when removal affects something else (OneDrive stops syncing; removing
  Xbox Game Bar breaks Win+G capture).

**e. Restore point.** If the plan has any uninstall, it must start with a
`restore-point` action. Tell the user; do not ask unless System Restore is off.

Rules for the conversation:

- Cap a session at about 40 uninstall decisions. Offer to continue after applying.
- If the user picks "Other" and types something, follow it; do not re-ask.
- A `hardware`-class item goes in the plan only when the user names it themselves
  and then confirms a dedicated question stating the specific risk. Then set
  `"allowHardware": true` on that one action.
- If the user says "just remove everything you flagged", that covers the
  **propose** pile only. Still ask about the neutral pile.
- When the user has already said "everything" or named whole categories, collapse:
  one question per category with the items listed in the question text
  ("Remove these 9 unused Store apps: ...?" Yes / Let me pick / Keep all) instead
  of one per item. Keep individual questions for items over 1 GB, anything
  `running`, and anything that takes data or sign-in with it (OneDrive, VPN,
  password or 2FA tools).
- Naming a vendor or category ("all the NVIDIA stuff", "the HP junk") is not
  naming an item. It covers that vendor's non-hardware-class items; each
  `hardware`-class item still needs its own named confirmation.
- OneDrive: read the `## ONEDRIVE` line first. If Desktop or Documents are
  redirected into it, say so in the question; uninstalling leaves those folders
  on disk but stops their backup and sync. The removable entry is the Win32
  "Microsoft OneDrive" program; the `OneDriveSync` package is protected.

## 5. Plan and dry run

Build `$WcR\plan.json` with the helper, which copies registry keys and package
names from the inventory so nothing is retyped. Write `$WcR\spec.json` listing the
approved names, then:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$WcS\new-plan.ps1" -RunDir $WcR -Spec "$WcR\spec.json"
```

```json
{ "restorePoint": true,
  "startup":  ["Grammarly", "MSTeams_8wekyb3d8bbwe / TeamsTfwStartupTask"],
  "services": ["Apple Mobile Device Service"],
  "tasks":    ["\\GoogleUserPEH\\RunPlatformExperienceHelper_Metrics"],
  "win32":    ["Blender", { "name": "DbSchema 10.3.0", "interactive": true }],
  "appx":     ["Microsoft.BingNews"],
  "cleanup":  ["user-temp", { "target": "windows-temp", "ageDays": 2 }],
  "tweaks":   ["edge-resident-off", "suggestions-off", "diagtrack-off"],
  "backgroundApps": ["Microsoft.YourPhone"] }
```

`tweaks` are ids from the `TWEAKS` section; `backgroundApps` are package names
from `STORE APPS RUNNING WITH NO WINDOW`. A plan with only tweaks and background
apps needs no restore point: every change is in undo.json.

Names are the exact strings from candidates.txt (startup: the entry column; appx:
the package name, not the friendly name; tasks: full path). Fix every
`UNRESOLVED` line. `AMBIGUOUS` means several entries share the name: the helper
plans the first; re-run inventory after applying and judge what is left.

The plan it writes has these action shapes (edit by hand only for small changes):

```json
{ "actions": [
  { "type": "restore-point" },
  { "type": "startup-disable", "hive": "HKCU", "approvedKey": "Run", "name": "Grammarly" },
  { "type": "appx-startup-disable", "pfn": "MSTeams_8wekyb3d8bbwe", "taskId": "TeamsTfwStartupTask" },
  { "type": "service-manual", "name": "Apple Mobile Device Service" },
  { "type": "task-disable", "taskPath": "\\GoogleUserPEH\\", "taskName": "RunPlatformExperienceHelper_Metrics" },
  { "type": "uninstall-win32", "name": "Blender", "keyPath": "Registry::HKEY_LOCAL_MACHINE\\SOFTWARE\\...\\Uninstall\\{GUID}" },
  { "type": "uninstall-appx", "name": "Microsoft.BingNews", "packageFullName": "Microsoft.BingNews_..." },
  { "type": "cleanup", "target": "user-temp" },
  { "type": "tweak", "tweak": "edge-resident-off" },
  { "type": "appx-background-deny", "pfn": "Microsoft.YourPhone_8wekyb3d8bbwe" }
] }
```

A `tweak` action carries only the id; apply.ps1 takes the registry values, services
and tasks from `$WcTweaks` in common.ps1 and refuses any id not in it. Do not add
registry paths to a plan; to support a new setting, add it to the catalog (see
"When this skill learns something").

- `cleanup` targets: `user-temp`, `windows-temp`, `crash-dumps`, `system-dumps`,
  `recycle-bin`, `delivery-optimization`, `component-store`, `windows-old`,
  `npm-cache`, `pip-cache`, `uv-cache`, `yarn-cache`, `pnpm-store`. Inventory rows
  named `report:*` have no cleanup target on purpose.
- Optional fields: `"interactive": true` on `uninstall-win32` (see below),
  `"allowHardware": true`, `"enableIfOff": true` on `restore-point`,
  `"ageDays": N` (minimum 2) on temp cleanups.

Dry run, always:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$WcS\apply.ps1" -Plan "$WcR\plan.json" -DryRun
```

Read every line. The dry run always exits 0; the last line gives the
`blocked` count, and each dry run overwrites `results-dryrun.json` in that folder.
`would-do` and `no-change` are fine. Handle the rest before the real run:

- `refused` : remove the action from the plan and tell the user why it stays.
- `needs-interactive` : the vendor ships no silent uninstaller. Ask the user
  whether to open the vendor's uninstall window for it; if yes set
  `"interactive": true`, otherwise drop it.
- `not-found` : inventory is stale for that item; drop it.
- `orphan-entry` : already gone, only a list entry remains; drop it and say so.
- `needs-store-client` : a Steam game; the user removes it from the Steam library.

For temp cleanups the default leaves the last 7 days untouched (installers and
running apps keep live files there). Lower `ageDays` to 2 only when the user asks
for "everything"; leave out targets the inventory measured at 0.

## 6. Apply

Tell the user what is about to happen in two lines: one UAC prompt, roughly how
long (component-store cleanup alone is 5-20 minutes), and that any vendor
uninstaller windows need their click. Ask them to close the apps being removed.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$WcS\apply.ps1" -Plan "$WcR\plan.json"
```

- Admin actions run first in one elevated window; its log is `$WcR\apply-admin.log`.
- `uac-declined` : nothing that needs admin ran. Offer to retry or to finish with
  the user-level changes only.
- Restore point `failed` : every uninstall was skipped on purpose. Usually System
  Restore is off (error text "disabled or does not have enabled devices" = System
  Protection off for C:). `enableIfOff` also caps restore-point storage at 5 GB
  (`"maxShadowGB": N` to change); say so in the question. Re-run only the skipped
  uninstalls in a new plan. Ask whether to turn it on (`"enableIfOff": true`) or to proceed
  without one, which means removing the `restore-point` action knowingly.
- `failed` on an uninstall : report it with the detail line. Do not retry with a
  different method and do not delete its folder; point the user at
  Settings > Apps > Installed apps.

## 7. Verify

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$WcS\health.ps1" -OutFile "$WcR\health-after.json" -Compare "$WcR\health-before.json"
```

- Exit code 2 and `REGRESSION:` lines mean something got worse. Stop, show the
  lines, and offer `undo.ps1 -RunDir $WcR` for the reversible changes and the
  restore point for the rest. Do not continue cleaning.
- Startup and service changes take effect at the next boot, so speed has not
  changed yet. Ask the user to restart when convenient and run `/winclean verify`
  afterwards: that re-runs health against `health-before.json` and, with admin
  evidence, compares boot seconds.
- In `verify`, after the reboot and about 10 minutes idle with the user's normal
  apps open, also run the RAM/network comparison:

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$WcS\background.ps1" -RunDir $WcR -Tag background-after -Compare "$WcR\background.json"
  ```

  Report `inUseGB`, `committedGB`, `bgPrivateGB`, idle KB/s and TCP before -> after,
  plus the `GONE:` owners. The header gives both uptimes: a fresh boot against a
  week of uptime flatters the result, so say so rather than claiming the whole
  difference. `REVERTED:` lines mean an update reset a tweak; offer to re-apply it.

## 8. Report and remember

Report in this order, briefly:

1. What changed: N startup items off, N services to manual, N programs removed,
   disk freed (before -> after free GB).
2. What was kept on purpose and why (protected, in use, user said keep).
3. Anything that failed or was skipped, with the reason.
4. How to undo: `/winclean undo` for startup/service/task/tweak/background changes; reinstall
   list is in `$WcR\results.json`; restore point name for everything else.
5. Next step: restart, then `/winclean verify`. For leaked processes holding RAM
   right now, `/freeram` (it kills them; this skill changes what starts them).

Update `%LOCALAPPDATA%\winclean\decisions.json`: add every "Keep, never ask again"
name to `keep`, every uninstalled name to `removed`. Create the file if missing.

## When this skill learns something

When a run shows a protection list entry is wrong (something refused that is
plainly safe, or something offered that should never be), edit the list in
`scripts\common.ps1` and add a dated line under "Findings" in
`references/judgment.md` saying what and why. Lists stay in code so apply.ps1
enforces them; the reference file explains them.

To add a background or telemetry setting: add an entry to `$WcTweaks` in
`scripts\common.ps1` (id, group, admin, title, cost, ops; `requires` when it only
applies if something is installed). Verify the value on the machine and in the
vendor's policy docs first, run a dry run, then a live apply + `undo.ps1` round
trip on a test machine, and add a dated line under "Findings" in
`references/background.md`.
