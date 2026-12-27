# The tools

- `speed_charts.py` and `install_speed_charts.ps1` keep the speed graph in the readme up to date. The rest of this page is about them.
- `to_place.luau` turns a dump into a place file, see the [readme](../README.md#open-a-dump-in-studio).
- `make_props.py` writes the list of properties inside `dump.lua`, see the [guide](../GUIDE.md).

# The speed graph

The Windows updater looks for finished dumps every minute while you are signed in. The graph has one bar for the newest dump of every game, and only for the newest version of the dumper. With more than eight games it shows the eight newest, and the table has all of them. While there is only one game, the graph shows its dump second by second.

## Set up this checkout

Use Python 3.12 or newer, Git and GitHub CLI signed in with write access to this repository. From the project root, preview the figures first.

```powershell
python -B tools/speed_charts.py
```

The default folder is `game dumps` in this checkout. To start automatic publishing, run the installer once in PowerShell.

```powershell
.\tools\install_speed_charts.ps1
```

If your reports live elsewhere, pass `-Dumps 'C:\path\to\game dumps'` to the installer or `--dumps "C:\path\to\game dumps"` to the preview. The task runs a local copy of the updater with your usual Windows permissions. Run the installer again to pick up code changes or move the report folder.

## What counts

- The updater reads `summary.txt` in that folder and its immediate subfolders. It waits five seconds after the last write and skips unfinished, failed and empty dumps, and dumps with a file that could not be written.
- The steps of a single game come from the line `Time per step`. The end of the scripts is the time at which the last file in `scripts/` was written.
- Each timestamped folder counts once, including folders with a same-second suffix. For a reused output folder, each new report counts as a dump.
- Local history lives in `%LOCALAPPDATA%\GameDumperCharts\history.json` and survives the deletion of old dumps. Keep that file if you move computers. Dumps on another computer do not count by themselves.

## What goes to GitHub

**This repository is public, so everybody can see the names of the games you dump on this PC.** Pause the task if you do not want that.

The task can push only `README.md` and the four `speed-*.svg` files to the `main` branch of this project. They show game titles, the version, counts and times. The place id is hashed and stays in the local history. Raw reports, folder paths, player names and scripts stay off GitHub.

There is no push for unchanged results. Pending updates retry after an outage. If tracked files are edited, another branch is active or GitHub is ahead, finish your work and sync `main`. Check the most recent result or pause and resume updates in PowerShell.

```powershell
Get-Content "$env:LOCALAPPDATA\GameDumperCharts\status.txt"
Disable-ScheduledTask -TaskName 'Game Dumper - Speed Charts'
Enable-ScheduledTask -TaskName 'Game Dumper - Speed Charts'
```

For local files only, run `python -B tools/speed_charts.py --write` with the task disabled. Run the offline chart tests with `python -B -m unittest discover -s tests`.
