# Background, telemetry and network: judgment

Read in step 2b. The catalog itself (exact registry values, services, tasks) lives in
`scripts\common.ps1` `$WcTweaks`; this file explains how to choose and what to say.

## Reading background.txt

- `privateMB` = private working set (Task Manager's "Memory" column). Shared DLL pages
  are not counted, so the column sums to less than "in use". That is expected.
- `bg` = no process of that owner has a window. It runs whether or not the user is
  using it. That is the pile this layer targets.
- Owners are folded: WebView2 and Chromium/Electron child processes count toward the
  app that launched them. `svchost: A, B` = one service host running services A and B.
- `yours` = started from Windows Terminal or an IDE (Claude Code, node, python, git).
  Never offer a lever for these; say they are the user's own work.
- `core` = Windows shell, kernel, Defender, Memory Compression. Never offer a lever.
  Memory Compression is RAM being saved, not used.
- `startsVia` links an owner to its startup entry: switch that off in 4a rather than
  inventing a new lever.
- Network: physical-adapter KB/s over the sample is the total; per-owner established
  TCP connections say who is talking. Windows has no per-process byte counter without
  ETW, so do not claim "X uses N KB/s". Say "X holds N connections to M hosts".
- Snapshot comparisons are only fair at similar uptime and with the same apps open.
  Always report both uptimes from the COMPARED header.

## Levers, strongest first

1. **Startup entry of a `bg` owner** (4a). Turning it off removes the whole owner
   until the user opens the app. Biggest win per change.
2. **Browser residency.** `chrome.exe` / `msedge.exe` rows marked `bg` are a browser
   kept alive with no window: `chrome-background-off`, `edge-resident-off`. Typical
   saving 300-1500 MB. Skip when the user relies on a web app's notifications with the
   browser closed (Gmail/Calendar/Slack-in-browser notifications).
3. **Store app background permission** (`backgroundApps`). Sets Settings > Apps >
   Background app permissions to Never for that package. Affects the app's background
   tasks; a full-trust desktop process the app starts at logon is controlled by its
   startup entry instead, so do both when both exist. Cost: notifications and sync only
   while the app is open. Recommend for Phone Link when the user has no phone linked
   (inventory usage stale/dormant), Store apps the inventory shows as unused, promo
   apps. Ask before doing it to messaging apps (WhatsApp, Teams, Slack Store build).
4. **Widgets** (`widgets-off`). The board runs WebView2 processes all day. Removes the
   taskbar Widgets button and Win+W. Safe.
5. **Telemetry** (`diagnostic-data-required`, `diagtrack-off`, `ceip-tasks-off`,
   `activity-history-off`, `typing-data-off`, `office-telemetry-off`). Small RAM, small
   but constant network. All reversible. `diagtrack-off` can be undone by a feature
   update; verify's `REVERTED:` line catches it. Windows Insider needs optional data:
   skip `diagnostic-data-required` and `diagtrack-off` for Insiders.
6. **Ads and suggestions** (`suggestions-off`, `ads-id-off`, `spotlight-off`,
   `start-web-search-off`). `suggestions-off` matters most: it stops Windows silently
   installing promoted Store apps, which is how removed bloat comes back.
7. **Network** (`update-p2p-off` stops uploading updates to other PCs;
   `maps-updates-off`). Recommend `update-p2p-off` on metered, hotspot or slow uplinks.

Report-only (never changed by apply.ps1):

- `vmmem` / `vmmemWSL` (WSL and Docker). The VM keeps file cache as its own memory.
  Hint: `%USERPROFILE%\.wslconfig` with `[wsl2]` `memory=8GB` and `[experimental]`
  `autoMemoryReclaim=gradual`, or `wsl --shutdown` when not developing. A cap that is
  too low makes builds and containers fail; let the user pick the number.
- Ollama: a loaded model stays in RAM for `OLLAMA_KEEP_ALIVE` (default 5 minutes);
  `ollama ps` shows what is loaded, `ollama stop <model>` unloads it.
- OneDrive: one `OneDrive.exe` per signed-in account. Signing out of an account the
  user does not sync is the lever; never uninstall OneDrive for RAM alone.
- `dwm.exe` above ~1.5 GB is usually a leak: `/freeram` can restart it.
- Vendor services (NVIDIA containers, HP, OMEN, Realtek): `hardware` class. Only with
  the user's named confirmation and `allowHardware=true`, as for any hardware item.

## What to say about expected gains

- Give per-owner MB from background.txt, not a promised total.
- Telemetry tweaks save tens of MB and a few KB/s; say so plainly. Their main value
  is privacy and fewer wake-ups, not RAM.
- The biggest RAM numbers usually belong to apps the user actually uses (browser
  tabs, Electron chat apps, VMs). Name them, but they are not bloat.

## Findings

- 2026-11-14: Built and checked on build 26200 (25H2). Values in `$WcTweaks` were read
  on the machine first; Edge and Chrome policies use HKLM (Microsoft's documented
  location; HKCU support for Edge is not documented). Per-app background permission =
  `Disabled=1` + `DisabledByUser=1` under `BackgroundAccessApplications\<PFN>`
  (community-documented, same keys Settings writes). The Compatibility Appraiser task
  is deliberately not in `ceip-tasks-off`: Windows Update uses its data.
- 2026-11-14: Live apply + undo round trip verified byte-identical for HKCU tweaks
  (`typing-data-off`) and `appx-background-deny`. HKLM, service and task ops are
  dry-run tested only until the first elevated run.
