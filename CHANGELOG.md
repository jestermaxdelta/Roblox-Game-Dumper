# Changes

## 1.1.0 (December 2026)

Tested with stand-in games and in four live games with Potassium.

**Faster**
- The same live game with about 70,000 objects takes 8 s instead of 46 s, and the benchmark 3 s instead of 26 s.
- Up to 16 scripts are in the decompiler at once. It starts with one, takes more while that helps, and goes back when it does not. A script that fails beside others gets a second try alone.
- Each class is asked once which properties it has. Before, every object was asked for 66 names, and most of those reads failed.
- Scripts are decompiled while the objects are read. Copies of a script are decompiled once.
- The game gets a frame after 0.05 s of work, not after 500 objects.

**More in a dump**
- Real properties for 472 classes, such as `HoldDuration` and `MaxActivationDistance` of a prompt. A property that is not listed has its default value.
- Tags, and attributes of every type.
- `remotes.txt` shows the script lines that send or hear a remote. New: `scripts.txt` and `requires.txt`.
- `tools/to_place.luau` turns a dump into a place file for Studio.

**Nothing gets lost without a word**
- Tree, remotes and a summary are on disk before the slow part starts. A dump that is cut off is still useful.
- Values may point to objects that come later. Two siblings with the same name keep their own children.
- Texts that are not valid UTF-8 no longer empty the whole record.
- A script that hangs the decompiler costs 20 seconds, not the dump. If its text comes later, it is still saved.
- `summary.txt` lists every kind of problem with examples.
- A write that fails without an error message is noticed too.

**Easier to use**
- Paste the file and run it, that is all. The settings are the first thing in it.
- Every message has the time of day. The console shows percent and the time that is left. The game shows a small message at the start and at the end.
- A dump that saved nothing says `FAILED` and why. A wrong option gets a sentence with the right name.
- A second start while a dump is running no longer mixes two dumps.

**Different from 1.0**
- `rebuild.lua` is off by default. The old one did not compile for 3 of 4 real dumps. It is repaired and comes back with `SaveRebuild = true`.
- `players.txt` is off by default. It comes back with `SnapshotPlayers = true`.
- The job id is no longer in `summary.txt`. Your name is only there with `SnapshotPlayers = true`.
- The service `Stats` is left out by default, like CoreGui, CorePackages and Chat before. It comes back with `SkipServices = { Stats = false }`.
- `tree.txt` has the order of the Explorer and leaves out Roblox's own services. Objects have other numbers than in a dump of 1.0, and so do the script files.
- `remote-logger.lua` is gone, and with it the option `WriteRemoteLogger`. It never logged anything in Potassium and replaced the game's own handlers. `remotes.txt` shows the script lines instead.
- The options `PerNodeFiles` and `MaxRebuildProps` are gone. `data/nodes.ndjson` has one line per object, and `rebuild.lua` has no limit any more.
- The second dumper in `v2/` is gone. Its good ideas are in `dump.lua`.

**Speed graph**
- The readme shows the newest dump second by second, and the newest time of every game. Older versions are not in it any more.

**Known problem**
- In one of six live dumps Roblox crashed near the end, inside its own code. The reason is not known yet.

## 1.0.0

- A folder for every dump.
- Skips CorePackages, whose empty scripts had been 99 % of a 20 minute dump.
- Shows the listeners in `remotes.txt`.
