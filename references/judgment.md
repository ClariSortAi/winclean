# winclean judgment guide

Read in step 2. The scripts decide what is *forbidden*; this file helps decide what
is *worth proposing* and how to describe it to the user.

## Contents
- Inventory classes
- Usage buckets and how far to trust them
- Startup items
- Services
- Scheduled tasks
- Programs (Win32)
- Store and inbox apps
- OEM software
- Developer machines
- Disk targets
- Findings

## Inventory classes

| Class | Meaning | Action |
|---|---|---|
| `protected` | OS component, framework, runtime, codec, Store/winget, or a tool this skill runs on (Git, PowerShell, Claude) | Never propose. apply.ps1 refuses. |
| `hardware` | Driver, driver companion app or device vendor software, matched by vendor name | Never propose. Only on the user's own request plus a specific confirmation, then `allowHardware`. |
| `system-component` | Hidden Add/Remove entry (sub-installers, MSI fragments) | Never propose. Removing the parent app removes these. |
| `bloat` | Known consumer extra that ships with Windows or OEM images | Propose unless usage is `running`/`recent`. |
| `other` | Everything else | Decide by usage and the notes below. |

The vendor match is deliberately broad, so some optional software lands in
`hardware` (NVIDIA Broadcast, Logi Tune, "Driver Booster"). That is the safe side.
Do not argue the user into removing them.

## Usage buckets and how far to trust them

Evidence sources: UserAssist (launches from Start/taskbar/Explorer, any age),
the Compatibility Assistant launch log, and with admin evidence BAM (last run of
every executable, roughly the past week) and Prefetch (last run of about the last
thousand distinct executables).

| Bucket | Meaning | Trust |
|---|---|---|
| `running` | A process from its folder is running now | Certain. Keep. |
| `recent` | Launched within 30 days | High. Keep. |
| `stale` | Last launch 31-180 days ago | Good signal. Propose, mention the date. |
| `dormant` | Last launch over 180 days ago | Strong signal. Propose. |
| `no-evidence` | Nothing recorded | Not a signal. See below. |

`no-evidence` is the default for: command-line tools, services, plugins, shell
extensions, runtimes, anything launched by another program, and anything whose
install folder the inventory could not determine (`unmatchable`). Treat a
`no-evidence` item as likely used when any of these hold:

- `on-PATH`, or it is a language runtime, SDK, CLI or package manager.
- A service, scheduled task or startup entry points into it.
- It is a plugin/add-in/extension of something that is used.
- Another installed program plausibly depends on it (Npcap for Wireshark/Nmap,
  Apple Mobile Device Support for iTunes/iCloud, a JDK for an IDE).

Without admin evidence most of the list is `no-evidence`. Say so, and ask about
fewer, larger items instead of walking the user through hundreds of unknowns.

`running (216d ago)` means a background part is running although the user has not
opened the app in 216 days. For `other`-class software that is the profile worth
asking about: it costs resources and is not being used. Ignore it on `protected`
and `hardware` rows (a runtime is "running" because other apps host it).

An item being `on-PATH` protects command-line tools. A GUI app that merely added
itself to PATH (an editor, a drawing tool) is still judged by its bucket.

Sizes come from the installer's own estimate. Several rows sharing one large
identical number (4,2xx MB on Edge, WebView2, Copilot) is a bogus estimate; do
not quote it or rank by it.

## Startup items

The best speed win, fully reversible (same switch as Task Manager > Startup).

Propose turning off:
- Chat, meeting and media apps that only need to run when opened: Teams, Slack,
  Discord, Zoom, Spotify, WhatsApp, Telegram, Steam and other game launchers.
- Updaters and "helper"/"agent"/"assistant" entries of apps (Adobe, Canva, Figma
  agent, Grammarly) when the app itself is not used daily. They update on launch.
- Browser auto-launch entries (`GoogleChromeAutoLaunch_*`, `MicrosoftEdgeAutoLaunch_*`).
  They pre-start the browser in the background.
- Anything whose app is `stale`/`dormant`.

Ask, do not presume:
- Cloud sync (OneDrive, Dropbox, Google Drive): turning it off stops syncing until
  the app is opened. Only propose when the user says they do not use it.
- Clipboard, launcher, hotkey, dictation and window-management tools (PowerToys,
  Handy, AutoHotkey): the user notices immediately when these do not start.
- Password managers and 2FA agents (Okta Verify, 1Password): leave on.
- VPN and remote-access tray apps (Tailscale, RustDesk): leave on unless told.

Leave alone (apply refuses the first two):
- `SecurityHealth` (Windows Security tray).
- Audio, touchpad, hotkey and GPU helpers (`RtkAudUService`, `HPSEU_Host_Launcher`,
  `HPAudioSwitch`, anything under `DriverStore`). apply refuses these too. Disabling these loses volume keys, mic effects,
  function keys.
- Entries already `[off]`.

Each startup line shows the owning app and that app's usage bucket. An entry whose
app is `running` only because of this very startup entry is still a fair
candidate when the user rarely opens it; ask.

App startup tasks (`AppxStartupTask`) use `appx-startup-disable` with `pfn` and
`taskId`. A GUID-looking `taskId` is normal.

## Services

apply sets Auto -> Manual. The service still starts when its app asks for it, so
this is safe for well-behaved software and reversible. It never disables or deletes.

Propose `service-manual` for:
- Updater services of apps that also update on launch, where the app is rarely
  used (Adobe, Mozilla Maintenance, old versioned updater entries left behind next
  to a newer one).
- Device-sync services for devices the user no longer owns (Apple Mobile Device
  Service without an iPhone in use).
- Game anti-cheat and launcher services of games in `stale`/`dormant`. Better:
  propose uninstalling the game, which removes the service.

Leave on:
- Browser updaters (Google Updater, Edge Update): security patches. Older
  versioned copies left beside the current one are stopped and harmless; leave
  them and do not raise them.
- Identity and device-management agents (Okta, Intune, any MDM): a work machine
  can lose compliance or sign-in.
- Anything the user's own tooling installed (sandbox, VM, tunnel services).
- Auto services that are `Stopped`: they ran and exited, they cost nothing. Only
  mention them if they are leftovers of an uninstalled version.

apply refuses: Microsoft/Windows services, security, VPN, backup, virtualization,
and hardware-vendor services.

## Scheduled tasks

Only tasks outside `\Microsoft\` are listed.

- The user's own automation (tasks pointing at their scripts, repos or `.claude`
  folders) is never a candidate. Do not even list it as a question.
- Updater tasks: leave browser updaters. Others follow the app decision.
- Hardware-vendor and security tasks are refused by apply, like their services.
- Telemetry/metrics/"experience" tasks of third-party apps: fine to propose.
- Tasks whose target file no longer exists: propose disabling (leftovers).
- If the app is being uninstalled, skip its tasks; the uninstaller removes them.

## Programs (Win32)

Strong candidates:
- `stale`/`dormant` and large.
- Games not opened in months (ask; saves are usually cloud-synced but say you
  cannot verify that).
- Several editors/IDEs/browsers for the same job where only one is `recent`.
- Older versions beside a newer one of the same product.
- Trialware, OEM promos, toolbars, "optimizers", driver updaters.

Be careful with:
- Microsoft 365/Office, OneDrive: document workflows depend on them. Ask plainly.
- Security and packet-capture drivers (Npcap, USBPcap): needed by other tools.
- Remote access and VPN clients: may be the user's only way into another machine.
- Anything with a name matching the user's own projects or username.
- Duplicate rows with the same name (per-user and per-machine installs, a bundle
  plus its MSI, or old versions never cleaned up). Plan one (new-plan.ps1 takes
  the first visible row), re-run inventory afterwards, then judge what remains.
- VPN, remote-access, password and 2FA software in `stale`/`dormant`: ask, never
  batch. It may be the only route into another machine or account.
- Software whose publisher is the user's own name, or that lives in their project
  folders: theirs. Ask only if they raise it.
- Steam and other launcher-managed games have no uninstaller of their own; the
  user removes them from the launcher.

Size shown is the installer's estimate and often missing; say "size unknown"
instead of guessing.

## Store and inbox apps

`uninstall-appx` removes the app for the current user only. It comes back from the
Microsoft Store in seconds, which makes these low-risk asks.

- `bloat` class and not used: batch them, 3 per question.
- Inbox utilities (Calculator, Notepad, Paint, Snipping Tool, Photos, Camera,
  Clock, Sound Recorder, Terminal, Sticky Notes): keep by default. They are tiny,
  run nothing in the background, and people expect them to exist. Sticky Notes
  holds user data.
- Xbox pieces: this rule beats the `bloat` label. Signs of a gaming machine: game
  launchers or `Steam App` entries installed, an OEM gaming hub, a discrete GPU
  with capture software. On one, ask "do you play PC games or use Game Pass?"
  before proposing Game Bar, Xbox Identity Provider or Gaming Services (sign-in
  and overlays depend on them). If the answer is no, or the user named Xbox for
  removal, all `bloat`-class Xbox packages go together, with the cost stated
  (Win+G capture stops working).
- A `bloat` package with an empty friendly name is still fine to propose; fold it
  into the question of the app it belongs to (the Xbox pieces together).
- Phone Link, Teams (personal), Copilot, Outlook (new), Clipchamp, Dev Home:
  common "never opened" items; still check usage, some people live in them.
- Packages with an empty friendly name are usually components of another app
  (PowerToys context menus, Office helpers). Do not propose them individually.

## OEM software

- Hotkey/system-event utilities, audio and touchpad control panels: keep.
- Support assistants, diagnostics, "privacy settings", promo tiles, documentation,
  install monitors, connection optimizers: propose, even at `no-evidence` (this
  category rule overrides the neutral default). They are the classic background
  load on a branded machine.
- OEM gaming hubs control fans, keyboard lighting and performance modes on gaming
  laptops. Ask whether the user uses those controls before proposing.
- BIOS/firmware updaters: keep, or mention that updates also arrive via Windows
  Update on most recent machines. Never propose removing mid-update.

## Developer machines

Signs: many items `on-PATH`, SDKs, several runtimes, Docker/WSL, scheduled tasks
running scripts from repos.

- Runtimes, SDKs, CLIs, package managers, compilers: keep unless the user names
  them. Launch history cannot see them.
- Multiple versions of a runtime side by side are often deliberate (project pins).
  Ask once, as a group, whether old versions are still needed.
- Caches are where the disk goes. `npm-cache`, `pip-cache`, `uv-cache` are safe
  (`uv cache prune` only drops unused entries; running tools keep working). State
  the cost: the next install re-downloads.
- Report-only rows (`report:huggingface-cache`, `report:playwright-browsers`,
  `report:nuget-cache`): give the size and the command the user can run when they
  choose (`huggingface-cli delete-cache`, `npx playwright uninstall --all`,
  `dotnet nuget locals all --clear`). Do not run them.
- Docker images, WSL distro disks and `node_modules` folders are often the biggest
  consumers and are outside this skill. Mention `docker system df` and that
  `/freeram` covers WSL memory.

## Disk targets

| Target | Loses | Ask separately |
|---|---|---|
| `user-temp`, `windows-temp` | Nothing; only files untouched for 7+ days | No |
| `crash-dumps`, `system-dumps` | Crash evidence nobody is debugging | No |
| `delivery-optimization` | Nothing | No |
| `component-store` | Ability to uninstall already-superseded updates; 5-20 min | No, but say the duration |
| `recycle-bin` | Undelete | Yes |
| `windows-old` | Rollback to the previous Windows version | Yes |
| dev caches | Re-download time | Yes, as one group |

Under 15 % free, lead with the `LARGEST CONSUMERS` rows; the cache targets above
are usually a small share. What to tell the user per kind (they act, not you):

- WSL / Docker virtual disks: free space inside first (`docker system prune`,
  deleting files in the distro), then the disk shrinks via Docker Desktop's
  "Clean / Purge data" or `wsl --manage <distro> --set-sparse true`.
- Model folders (`.ollama`, `.lmstudio`, Hugging Face cache): `ollama list` then
  `ollama rm <model>`; LM Studio's model list; `huggingface-cli delete-cache`.
- Media and project folders (Pictures, Videos, repos): move to another drive or
  cloud storage. Never a cleanup target.
- `pagefile.sys`: leave it; it shrinks by itself when commit pressure drops
  (`/freeram` helps there).
- A "+" after a size means the scan was capped and the folder is larger; suggest
  WinDirStat or Settings > System > Storage for the full picture.

## Findings

Dated notes from real runs. Add one whenever a list in `scripts\common.ps1` changes.

- 2026-11-12 (build 26200, first build of the skill): without elevation, boot
  events, BAM and Prefetch are unreadable; 262 of 308 programs came back
  `no-evidence`. The elevated evidence pass is what makes usage calls possible.
- 2026-11-12 (first test runs): added to the hardware lists after dry runs showed
  them as allowed: HP System Event Utility launcher, `myHP` / `HPAudioSwitch`,
  OMEN Command Center; scheduled tasks now get the same hardware and security
  gate as services. Locations under `Package Cache` are treated as unmatchable
  because their "last run" is the installer, which had made an SDK look dormant.
- 2026-11-12: `@($list)` on a generic List throws "Argument types do not match" in
  Windows PowerShell 5.1. Use `.ToArray()` in the scripts.
