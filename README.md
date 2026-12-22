# P-Core Affinity Monitor

**Version 2.1.0** - Windows PowerShell 5.1, 64-bit

Keeps your games on the right cores of a hybrid CPU (P-cores, E-cores, LP E-cores).
It was written for FiveM, and you can add any other game.

## Features

- Automatic CPU detection, including low-power E-cores
- Add, remove and edit games from a menu, also while monitoring
- A separate core mode for each game
- Restores the original affinity when you quit with Q or Ctrl+C
- Rejects game names that could match system processes

## Requirements

- Windows 10 or 11, 64-bit
- Windows PowerShell 5.1 (included with Windows)
- No extra modules or installs

## Quick start

1. Extract the whole folder somewhere you can write to (not `Program Files`).
2. Double-click `Start.bat`.
3. Press **G** during the countdown to manage games, or wait to start monitoring.
4. Start your game. An `[APPLY]` line shows that the affinity was set.

`Start.bat` uses `-ExecutionPolicy Bypass` for this one run. It does not change
your system policy. To open the menu directly: `Start.bat -Menu`.

## Start automatically (scheduled task)

Put the folder where it will stay, then double-click `Install-Task.bat` and
accept the administrator prompt (needed to create the task). The monitor then
starts hidden at every logon and stays running.

It changes `games.json`: `HideConsole` true, `ExitWhenGamesClose` false,
`AutoStartSec` 0. `Uninstall-Task.bat` removes the task and restores them.

- Moved the folder? Run `Install-Task.bat` again.
- Changing games: end the hidden PowerShell process, run `Start.bat -Menu`,
  then run the task again from Task Scheduler (or log on again).
- Access denied for a game: move the folder into `Program Files` and run
  `Install-Task.bat -Highest` from a command prompt. Editing games then needs
  an administrator prompt.

## Controls

| Key | Where | Action |
|-----|-------|--------|
| G | Countdown and monitoring | Open the games menu |
| Q | Monitoring | Restore affinity and quit |
| A / R / M | Menu | Add, remove, change mode |
| S / Q | Menu | Start monitoring, quit |

## Adding a game

1. Start the game first, so it shows in the list.
2. Open the menu and press **A**.
3. Pick its number, or type the process name (Task Manager > Details).
4. Choose a mode.

`*` is a wildcard: `FiveM*_GTAProcess` keeps matching after FiveM game build
changes. A name needs at least 3 real characters.

## Modes

| Mode | Cores used |
|------|------------|
| Auto | P-cores if the CPU has 6 or more. Otherwise everything except LP E-cores. |
| P | All P-core threads |
| PNoHT | One thread on each P-core |
| NoLPE | P-cores and E-cores, no LP E-cores |
| All | Every core |
| Custom | Your own list, for example `0-11` or `0,2,4,6` |

If a mode would change nothing on your CPU, the monitor says so and leaves the
game alone. Auto keeps the E-cores when there are fewer than 6 P-cores, because
a game limited to 2 or 4 cores will usually run worse.

## Settings (`games.json`)

Created on first run next to the script. Edit it while the monitor is closed.

| Setting | Default | Range | Meaning |
|---------|---------|-------|---------|
| CheckIntervalSec | 2 | 1-60 | Seconds between checks |
| ExitDelaySec | 5 | 0-600 | Wait after the last game closes |
| ExitWhenGamesClose | true | | Quit when all games have closed |
| AutoStartSec | 5 | 0-60 | Menu countdown (0 = skip) |
| HideConsole | false | | Hide the window while monitoring |
| Games | FiveM | | `Process`, `Mode`, `Cores` |

```json
{
  "CheckIntervalSec": 2,
  "Games": [
    { "Process": "FiveM*_GTAProcess", "Mode": "Auto", "Cores": "" },
    { "Process": "cs2", "Mode": "P", "Cores": "" }
  ]
}
```

With `HideConsole` on there are no key controls; let it exit with the game or
end it in Task Manager. Windows Terminal may ignore the hide request.
If `games.json` is broken, it is copied to `games.json.bad` and defaults are used.
<img width="1101" height="582" alt="image" src="https://github.com/user-attachments/assets/b9cf484d-b998-40e7-971e-cb2376ce1b3e" />
___
<img width="1101" height="582" alt="image" src="https://github.com/user-attachments/assets/d65340a7-86a3-4844-bf47-7534bd870437" />
___
<img width="601" height="259" alt="image" src="https://github.com/user-attachments/assets/dd9fb07a-9e69-4a7b-9a29-45ff961cbe4a" />
___
<img width="708" height="272" alt="image" src="https://github.com/user-attachments/assets/e255de1d-6c5d-41ce-b831-ec144274dbe0" />








## How detection works

Windows reports an *efficiency class* for every core. The highest class is
treated as P-cores. Lower-class cores with no L3 cache are treated as LP E-cores.

## Troubleshooting

| Problem | What to do |
|---------|------------|
| Game is not detected | Check the exact process name in Task Manager > Details |
| Access denied | Run as administrator. If it still fails, the game or its anti-cheat blocks it. Leave it. |
| No hybrid CPU detected | Auto does nothing. Use Custom if you want to limit cores anyway. |
| FPS got worse | Try NoLPE or All for that game |
| Affinity stays after closing | The window X skips the restore. Restart the game. |

## Limitations

- The gain depends on the CPU, the game and Windows. Compare FPS and stutter
  with and without the monitor.
- Only processor group 0 is handled (up to 64 logical processors).
- AMD CPUs with mixed Zen 4c / 5c cores are only treated as hybrid if Windows
  reports different efficiency classes for them. Use Custom otherwise.
- Dual-CCD X3D CPUs are not detected. Use Custom.

## Files

| File | Purpose |
|------|---------|
| `Start.bat` | Launcher |
| `Install-Task.bat`, `Uninstall-Task.bat` | Add or remove the logon task |
| `Install-Task.ps1` | Scheduled task setup |
| `PCoreMonitor.ps1` | Config, menu and monitor |
| `PcmTopology.cs` | CPU topology detection |
| `tests/Test-Monitor.ps1` | Self-tests with simulated CPUs |

## Testing

```
powershell -ExecutionPolicy Bypass -File .\tests\Test-Monitor.ps1
```

The exit code is the number of failed tests.

## Changelog

### 2.1.0
- Scheduled task installer and uninstaller

### 2.0.0
- Games menu and `games.json`; several games, each with its own mode
- LP E-core detection, and Auto mode that protects CPUs with few P-cores
- Original affinity is restored on quit
- Errors are reported once per process
- Input validation, strict mode, C# split into its own file, self-tests
