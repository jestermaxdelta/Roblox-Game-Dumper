# Guide

Everything the [readme](README.md) leaves out: all settings, every file of a dump, the two tools and the tests.

- [Run it with other settings](#run-it-with-other-settings)
- [All settings](#all-settings)
- [The files of a dump](#the-files-of-a-dump)
- [One line of nodes.ndjson](#one-line-of-nodesndjson)
- [Open a dump in Studio](#open-a-dump-in-studio)
- [What the console says](#what-the-console-says)
- [Start it from your own script](#start-it-from-your-own-script)
- [Change the dumper](#change-the-dumper)

## Run it with other settings

Either change a value at the top of `dump.lua` and run the file again. Or run it once and then call `DumpGame` with the options you want:

```lua
DumpGame({ DecompileScripts = false })
```

Options count for that one dump. The next one starts from the values in the file again. A wrong name or value is answered with a sentence that says what to change, and nothing is saved.

Only one dump runs at a time. A second start says how far the first one is. If a dump dies without a word, the next one can start after 60 seconds.

## All settings

The ones people change:

| Setting | Default | What it does |
|---|---|---|
| `DecompileScripts` | `true` | Saves the scripts as readable text. In [our benchmark](#the-benchmark) a dump takes 3.2 s with scripts and 2.5 s without. |
| `SaveJSON` | `true` | Writes `data/nodes.ndjson`. Needed for `to_place.luau`. |
| `SaveRebuild` | `false` | Writes `rebuild/rebuild.lua`. See [below](#open-a-dump-in-studio) for the better way. |
| `SnapshotPlayers` | `false` | Writes `players.txt`: name, user id, display name and position of everybody on the server. |
| `Notify` | `true` | Shows a small message in the game at the start and at the end. |
| `OutputFolder` | `"game dumps"` | Folder inside the workspace folder of your executor. Plain letters only. |

The ones you will rarely need:

| Setting | Default | What it does |
|---|---|---|
| `FolderPerDump` | `true` | `false`: writes straight into `OutputFolder`, over the dump before. |
| `SaveTextProps` | `true` | Writes `data/props.txt`. |
| `AllProperties` | `true` | `false`: only the 66 property names that version 1.0 knew. |
| `ScriptIndex` | `true` | Finds out which script sends which remote and who requires whom. |
| `CollectAssets` | `true` | Writes `assets.txt`. |
| `MaxDepth` | `96` | Objects deeper than this are left out. `summary.txt` says so. |
| `MaxInstances` | `200000` | At most this many objects are saved. When there are more, `summary.txt` says so. |
| `MaxStringLength` | `16384` | Longer texts are cut. `summary.txt` counts them. |
| `MaxTableItems` | `512` | Longer tables are cut and marked with `--[[truncated]]`. They are not counted. |
| `DecompileAtOnce` | `16` | The most scripts in the decompiler at the same time. It starts with one and takes more while that is faster. Set it to `1` when your executor has trouble with more. |
| `ScriptTimeout` | `20` | Seconds for one script. After that its bytecode is saved and the next script is asked for. If the text still comes while the dump runs, it is saved too. |
| `WorkPerFrame` | `0.05` | Seconds of work before the game gets its next frame. Lower it when the game stutters. |
| `YieldEvery` | `false` | A number: also give the game a frame after that many objects. |
| `FlushBytes` | `1048576` | The big files are written in pieces of this many bytes. |
| `SkipServices` | CoreGui, CorePackages, Chat, Stats | Services that are left out, by class or name. They are Roblox's own. |
| `SkipClasses` | `{}` | `{ Decal = true }` leaves out every Decal and what is inside it. |
| `SkipProps` | `{}` | `{ Archivable = true }` leaves out that property. |
| `Log` | `print` | Gets every line for the console. `false`: silence. |

To take a service back in: `DumpGame({ SkipServices = { CorePackages = false } })`. Think twice about that one. In one measured dump the scripts of CorePackages were 99 % of 20 minutes, and all of them were empty.

## The files of a dump

Every dump gets its own folder, `<game>_<date>_<time>`.

| File | What is in it |
|---|---|
| `summary.txt` | Counts, time, problems, and what to open first. It is there from the start and says `NOT FINISHED` until the dump is done. |
| `tree.txt` | Every object with its class and number, like the Explorer in Studio. |
| `remotes.txt` | Remotes, prompts, click detectors and BindableEvents (messages inside the client): class, listeners on your client, path. Below a remote are the script lines that use it. What is really sent is not recorded. Roblox's own remotes are at the end. |
| `scripts.txt` | Which file is which script, how long it is, who requires it, and which ones are copies. |
| `requires.txt` | Every script with the modules it requires. |
| `assets.txt` | Ids of pictures, sounds, meshes and animations, and where they are used. |
| `scripts/` | The scripts, named `<number>_<name>.lua`. A `.luac` file is bytecode: the decompiler had no answer for it, or not in time. |
| `interesting/` | One list per class for remotes, BindableEvents, prompts, click detectors and screens. |
| `data/props.txt` | Properties, attributes and tags of every object, for people. |
| `data/nodes.ndjson` | The same for programs. |
| `players.txt` | Only with `SnapshotPlayers = true`. |
| `rebuild/rebuild.lua` | Only with `SaveRebuild = true`. |

The number of an object is the same in all files of one dump. In the next dump it can be another one.

**A property that is not listed has its default value.** Names that version 1.0 already wrote are always listed.

The names of the players on the server, and your own name, can be in every file that shows a path: `tree.txt`, `data/`, `assets.txt`, `scripts.txt`, `requires.txt`, `remotes.txt` and `interesting/`. `summary.txt` has your own name only with `SnapshotPlayers = true`. User ids are in `data/`. Look through a dump before you give it to somebody.

Not in a dump: scripts that only run on the server, terrain, and everything the game had not sent to your client. With streaming on, that is whatever was too far away. `summary.txt` says whether streaming is on.

## One line of nodes.ndjson

Each line is one object. Parents always come before their children. Here it is on four lines, in the file it is one:

```json
{"Id":10,"ParentId":2,"Name":"Spawn","ClassName":"Part","Path":["Workspace","Map","Spawn"],
 "Attributes":{"Level":5},"AttributeValues":{"Exit":"Vector3.new(1, 2, 3)"},
 "Tags":["Zone"],
 "Props":{"Anchored":"true","Size":"Vector3.new(4, 1, 2)"}}
```

| Key | Meaning |
|---|---|
| `Id`, `ParentId` | Number of the object and of its parent. A parent of `0` means a service, right below the game. |
| `Name`, `ClassName` | As in the game. `?` when it could not be read. |
| `Path` | All names from the service down. Two siblings can share a name, so use `ParentId` to find the parent. |
| `Attributes` | Attributes that JSON can hold: texts, numbers, true and false. |
| `AttributeValues` | All other attributes, as Luau source. Only there when there are some. |
| `Tags` | Only there when there are some. |
| `Props` | Property and value, always as Luau source: `"5"`, `"\"text\""`, `"Enum.Material.Wood"`. An object is `resolve(<Id>)`. |

## Open a dump in Studio

`tools/to_place.luau` turns a dump into a place file. It needs [lune](https://github.com/lune-org/lune) 0.11.1, a program that runs Luau on your PC.

1. [Download the ZIP](https://github.com/jestermaxdelta/Roblox-Game-Dumper/archive/refs/heads/main.zip) of this project and unpack it.
2. Get [lune 0.11.1](https://github.com/lune-org/lune/releases/tag/v0.11.1). For most Windows PCs the right file is `lune-0.11.1-windows-x86_64.zip`. Put its `lune.exe` next to `dump.lua`.
3. Open a terminal in that folder. In Windows 11, right-click an empty spot and choose **Open in Terminal**.
4. Right-click your dump folder and choose **Copy as path**. Type `.\lune run tools/to_place.luau` and a space, paste the path and press Enter. The path already has its quotes:

```powershell
.\lune run tools/to_place.luau "<dump folder>"
```

It is done when it says `wrote ... place.rbxl`. Open `place.rbxl` in your dump folder with Studio.

A second path after the folder is the name of the file to write. Without it the tool writes `place.rbxl` into the dump folder. The text of the scripts is in it. The tool also takes dumps of version 1.0.

Tried with three real dumps of 46,137 to 69,391 objects. Each took 3 to 7 seconds. The places have 21,825 to 57,052 objects, because the Players service with the screens, and Roblox's own services, are left out on purpose. The characters that stood in the map are in the place file, with the names of their players. The files were read back with lune. **Nobody has opened one in Studio yet.** Terrain is missing, so hills and water are not there.

`SaveRebuild = true` is the older way: a script for the command bar of an empty place that makes the same objects, without the text of the scripts. It is a large file, and nobody has tried it in Studio yet.

## What the console says

```
[dump] 14:05:12  Saving "Lantern Harbor".
[dump] 14:05:12  Found 24,310 objects and 212 scripts.
[dump] 14:05:17  52 %  Workspace  about 5 seconds left
[dump] 14:05:22  4 scripts have no code on the client. That is normal.
[dump] 14:05:22  Done in 10 s. 24,310 objects, 208 of 212 scripts, 38 remotes.
[dump] 14:05:22  Folder: game dumps/Lantern Harbor_2026-12-27_14-05-12  (in the workspace folder of your executor)
```

(An invented game, to show the lines.) Every line has the time of day. One with the time that is left comes every 5 seconds.

| It says | It means |
|---|---|
| `Problem, 3 times: ...` | Something was left out. The dump goes on. `summary.txt` has the list. |
| `script took too long` | The decompiler did not answer in 20 seconds. The bytecode is saved. After three in a row without any answer it is not asked any more. |
| `script without source` | Neither the decompiler nor the bytecode gave anything. |
| `Empty bytecode` in a script file | Your client never got the code of that script. That is normal. |
| `property not readable` | One object did not give this property. All its other properties are saved. |
| `property given up` | Three objects refused it and none gave it, so the other objects of the class were not asked. |
| `limit reached` | `MaxInstances` or `MaxDepth` cut the dump. |
| `no task library` | The executor has no `task.wait` or `task.spawn`. The game stands still until the dump is done. |
| `FAILED: ...` | The dump is not complete. The sentence says why. |
| `This executor cannot save files ...` | A function is missing. The dumper needs `writefile`, `appendfile` and `makefolder`. |

A dump gets better when the executor also has `decompile` or `decompile_script`, `getscriptbytecode`, `getconnections` and `getproperties`. Without a decompiler you get bytecode.

## Start it from your own script

```lua
getgenv().GameDumperManual = true -- the next load does not start by itself
loadstring(readfile("dump.lua"))()
local result = DumpGame({ Notify = false, Log = false })
print(result.ok, result.count, result.errors, result.output)
```

`DumpGame` returns when the dump is done. `ok` is `false` when it failed or did not start, and then `reason` has the sentence. `errors` counts the problems. `output` is the folder.

## Change the dumper

All of it runs on your PC with [lune](https://github.com/lune-org/lune) 0.11.1, from the folder of the repo. No game is needed.

### The tests

Use a full Git clone for the tests and benchmarks. The source ZIP skips these files.

```sh
lune run tests/harness.lua
```

They run `dump.lua` in a small stand-in game with a stand-in executor and check the files it writes. They also cover the bad days: a full disk, a decompiler that hangs, a game that closes in the middle. GitHub is set up to run them on every push.

### The benchmark

```sh
lune run tests/bench.luau
```

To compare two versions, put the other `dump.lua` into a folder next to this one:

```sh
lune run tests/bench.luau 56000 dump.lua ../old/dump.lua
```

It dumps a large stand-in game: 56,637 objects and 510 scripts. The mix of classes was counted in real dumps. The work of the script is measured. The waiting for files, frames and the decompiler is calculated with times from real dumps. So it is good for comparing two versions, and it does not tell you how long your game will take. Close other programs first.

| Version | Time | Reads that fail | Longest pause for the game |
|---|---|---|---|
| 1.0.0 | 26.3 s | 3,164,350 | 0.42 s |
| 1.1.0 | 3.2 s | 4,104 | under 0.1 s |

Measured on 27 December 2026, best of 3. A script takes one frame there, because that is what we measured in Potassium: one frame each, of 47 bytes or 64 kB, and also when 32 were handed over at once.

1.1.0 writes 78 MB there and 1.0.0 writes 132 MB. With `SaveRebuild = true` 1.1.0 writes 116 MB.

### The list of properties

The end of `dump.lua` holds the properties of 472 classes. Roblox adds new ones from time to time. To make the list again, let Studio write its description of all classes and hand it over:

```sh
RobloxStudioBeta.exe -API API-Dump.json
python tools/make_props.py API-Dump.json
```

For a class that is not in the list, the dumper asks `getproperties` of the executor.

### The speed graph

[`tools/`](tools/README.md) explains how the graph in the readme is drawn and updated.

### The rights checker

[`rights/`](rights/README.md) is a small tool of its own: a list for the assets of a project and a check that every entry has a licence and a permission.
