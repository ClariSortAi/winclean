# winclean

A Claude Code skill for Windows 11 that finds what you don't use on your PC and removes it or switches it off without breaking anything. It looks at installed programs, Store apps, startup items, services, scheduled tasks, background processes, telemetry settings and disk space, and it asks you before every change.

New PCs come with software nobody asked for, and old ones collect more every year. Most debloat scripts remove things in bulk and leave you to find out what broke. winclean works the other way round. Launch history and idle measurements suggest what can go, you decide, and the script that makes the changes refuses OS components, drivers, runtimes and security software whatever the plan says.

## Install

Clone it into your Claude Code skills folder:

```
git clone https://github.com/ClariSortAi/winclean "$HOME\.claude\skills\winclean"
```

Or download the ZIP and copy the folder to `%USERPROFILE%\.claude\skills\winclean`. Keep the folder name `winclean`, because the skill runs its scripts from that path. Then restart Claude Code.

Requirements:

- Windows 11. It was built and tested on build 26200 (25H2).
- Windows PowerShell 5.1 (`powershell.exe`), which comes with Windows. Restore points and the Store app cmdlets need 5.1, so the scripts don't run under PowerShell 7.
- Claude Code on Windows.
- Administrator rights for most changes. Each apply asks for one UAC prompt.

## Usage

```
/winclean           full guided run: look, ask, apply, verify
/winclean audit     look and propose, change nothing
/winclean lean      RAM and network only: background apps, browsers, Widgets, telemetry
/winclean verify    after a restart, check for regressions and compare boot time and RAM
/winclean undo      put back the reversible changes of the last run
```

Plain requests work too: "clean up my PC", "my laptop boots slow", "what is running in the background", "turn off telemetry". On a machine you care about, start with `/winclean audit`.

## What it does

1. Takes a read-only inventory: programs with their last launch date, Store apps, startup entries, non-Microsoft services and tasks, boot timings, reclaimable disk and the largest folders on the system drive. One optional UAC prompt reads boot times and a fuller launch history.
2. Measures RAM and network at idle: which apps hold memory with no window open, and which ones hold network connections.
3. Sorts every item into keep, propose for removal, ask you, or switch off at startup but keep installed.
4. Shows you that picture in plain words, then asks in order of value and risk: startup items first, then background and telemetry settings, disk cleanup and uninstalls.
5. Writes a plan and dry-runs it, so you see what would be refused or needs a vendor's uninstall window before anything changes.
6. Applies the plan in one elevated pass. It creates a System Restore point before any uninstall and skips every uninstall if that fails.
7. Checks network, DNS, audio, display, Defender, firewall, core services, the Store and winget against the baseline, and stops if anything got worse.

## What it won't do

Some requests sound like cleanup but make Windows slower or less safe. winclean declines these and tells you why, then does the rest of what you asked:

- clear Prefetch or run a registry cleaner
- disable Defender, the firewall, Windows Update or SmartScreen
- disable SysMain, Windows Search, the pagefile or memory compression
- remove Edge or WebView2, which other apps embed
- block Microsoft servers in the hosts file, which also breaks Windows Update, the Store and Defender
- turn off background apps for every app at once
- delete personal files. It reports how big Downloads is and leaves that folder to you.

Drivers and hardware apps (audio, touchpad, GPU, hotkeys) stay unless you name the item yourself and then confirm a question about its specific risk.

## Undo

Before it changes a startup entry, service, scheduled task, telemetry setting or background permission, winclean records the old value. `/winclean undo` puts them back. It doesn't reinstall programs: each run's `results.json` lists what was removed, and the restore point covers the rest. Store apps come back from the Microsoft Store in seconds.

## Data and privacy

The scripts run locally and send nothing anywhere. The one network call is the health check's request to Microsoft's connectivity test page (`msftconnecttest.com`). What Claude reads, such as program names and startup commands, goes into your Claude Code conversation like any other command output.

It writes to `%LOCALAPPDATA%\winclean\`: a folder per run under `runs\` with the inventory, plan, results and undo record, plus `decisions.json`, which remembers the programs you said to keep so it doesn't ask again.

## Things to know

- Startup and service changes take effect at the next boot. Restart, then run `/winclean verify`.
- No launch history doesn't mean unused. Command-line tools, drivers and plugins never show up in it, so winclean asks about them instead of proposing them.
- If you want leaked processes holding RAM gone right now, use [freeram](https://github.com/ClariSortAi/freeram). It kills them; winclean changes what starts them.

## License

MIT
