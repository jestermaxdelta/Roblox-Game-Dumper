![Game Dumper: saves what your client can see of a Roblox game as text files](.github/banner.svg)

Game Dumper is a script that writes down what your Roblox client can see of a game. You get a folder on your PC with a list of all objects, their settings, the code of the scripts, and the remotes. A remote is a named channel that a game uses to talk to its server. It is all plain text that you can open, search and read.

You need an executor, a program that runs scripts in your Roblox client. Roblox does not allow executors, so your account is at risk whenever you use one. This one was made and tried with Potassium. Other executors have not been tried.

**This is version 1.1.0.** It passed its own tests and was tried in four live games. **In one of nine live dumps Roblox crashed** near the end. We have not found the reason yet, so do not run it while something in the game must not stop.

Use it for your own games, or for games you may copy.

## What it is good for

- **Find the right place.** Search for a word you saw on the screen and see which script or object it comes from.
- **Understand the remotes.** See what a game can send to its server, and where in the code that happens.
- **Compare two versions.** Make a dump before and after an update. Go by the names and the code, because the numbers in the file names can change.
- **Learn how a game is built.** Read the tree of a map or a menu, with the settings of every part.

## Use it in three steps

![Game, then dump.lua, then a folder on your PC, then read it or turn it into a place file](.github/how-it-works.svg)

1. **Join the game.**
2. **Copy the script.** Open [`dump.lua`](dump.lua). At the top right of the file, next to **Raw**, press the icon with the two squares (**Copy raw file**). Then paste it into your executor.
3. **Run it** with the run button of your executor. A small message in the game says **Saving**, and later one says **Done**. Missed it? Press `F9`, the last lines say it too. Large games took [5 to 21 seconds](#how-long-it-takes).

Your files are now on your PC. With Potassium, press `Win + R`, paste this line and press Enter:

```
%LOCALAPPDATA%\Potassium\workspace\game dumps
```

With another executor, look for its folder called `workspace`. Open the newest folder in `game dumps` and start with `summary.txt`.

## What you see while it runs

Press `F9` in the game to open the console. Every message has its time, and every 5 seconds a line says how far the dump is and how long it still takes. "Lantern Harbor" is an invented game.

```
[dump] 14:05:12  Saving "Lantern Harbor".
[dump] 14:05:12  Found 24,310 objects and 212 scripts.
[dump] 14:05:17  52 %  Workspace  about 5 seconds left
[dump] 14:05:22  4 scripts have no code on the client. That is normal.
[dump] 14:05:22  Done in 10 s. 24,310 objects, 208 of 212 scripts, 38 remotes.
[dump] 14:05:22  Folder: game dumps/Lantern Harbor_2026-12-27_14-05-12  (in the workspace folder of your executor)
```

## What is in the folder

| File | What it tells you |
|---|---|
| **`summary.txt`**, open this first | How much was saved, what is missing, and which file to open next |
| `tree.txt` | Every object in the game, like the Explorer in Studio |
| `scripts.txt` | Which file in `scripts/` is which script |
| `scripts/` | The code, one file for each script |
| `remotes.txt` | Every remote, and the lines of code that use it. It does not record what is sent. |
| `assets.txt` | The ids of pictures, sounds, meshes and animations |
| `data/` | The settings of every object, such as size and colour |

This is a piece of `remotes.txt`:

```
RemoteEvent    0    ReplicatedStorage.Remotes.BuyLantern
    sent from 412_Shop.lua:12  Remotes.BuyLantern:FireServer(name, amount)
```

It says: there is a remote called BuyLantern. The Shop script uses it in line 12 and sends a name and an amount. 412 is the number of the script in this dump. The 0 means that nothing on your client listens to this remote.

The files in `data/` are large, so open them with an editor for code such as VS Code, not with Notepad. VS Code can also open the whole dump as a folder and search all files at once with `Ctrl + Shift + F`.

`summary.txt` also lists what could not be saved, with examples. If the game closes in the middle, you still have the tree, the remotes and a first summary. They are written before the slow part.

The [guide](GUIDE.md#the-files-of-a-dump) explains every file.

## How long it takes

<!-- speed-charts:start -->

Each bar is the newest dump of one game, with version 1.1.0.

<picture>
  <source media="(prefers-color-scheme: dark) and (max-width: 620px)" srcset="assets/readme/speed-dark-small.svg">
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/speed-dark.svg">
  <source media="(prefers-color-scheme: light) and (max-width: 620px)" srcset="assets/readme/speed-light-small.svg">
  <img alt="4 games. Roll a Username: 5.2 s for 32,350 objects. Rarity RNG: 8.3 s for 71,721 objects. Build an AI: 9.1 s for 55,198 objects. Adopt Me&#33;: 21 s for 81,778 objects." src="assets/readme/speed-light.svg" width="100%">
</picture>

<details>
<summary>The numbers as a table</summary>

| Game | Objects | Scripts | Time |
| --- | ---: | ---: | ---: |
| Roll a Username | 32,350 | 609 | 5.2 s |
| Rarity RNG | 71,721 | 331 | 8.3 s |
| Build an AI | 55,198 | 1,429 | 9.1 s |
| Adopt Me&#33; | 81,778 | 5,225 | 21 s |

</details>

<!-- speed-charts:end -->

What makes a dump slow:

- **Many objects.** Every single one is read.
- **Thousands of scripts.** Each one is turned into readable code and gets a file of its own.
- **A busy PC.** Close other heavy programs first.

Why it is fast:

- **Many scripts at once.** Potassium needs one frame of the game for a script, but it can do many in the same frame. The dumper starts with one and goes up to 16, as long as that helps.
- **Two things at once.** It works on the scripts while it reads the objects.
- **No useless questions.** It finds out once for each kind of object which settings there are, and asks only for those.
- **Nothing twice.** Many games hold copies of the same script. Each one is turned into code only once.

## Questions

**Does it change the game or send anything?**
No. It reads, and it writes files on your PC. It sends nothing to the server of the game. It only asks Roblox for the name of the game.

**Can I get banned for it?**
Roblox does not allow executors, so there is a risk with every script you run in one. This script does nothing to hide itself.

**Why do some scripts only say "Empty bytecode"?**
Your client never got their code. That is normal.

**Why do some files end in `.luac`?**
Your executor could not turn that script into readable code, so the raw form was saved. You cannot read it in a text editor.

**Is anything about other players in a dump?**
Yes: the names and user ids of the players who were on the server, and your own name. They can be in many of the files. Look through a dump before you give it to somebody.

**How big is a dump?**
The dumps of four live games had 54 to 143 MB. Most of that is the list of all settings in `data/`.

## When something goes wrong

| It says | What to do |
|---|---|
| `This executor cannot save files (appendfile is missing). Nothing was saved.` | Your executor cannot do what the dumper needs. Use one that has `writefile`, `appendfile` and `makefolder`. |
| `There is no option called DecompileScript. Did you mean DecompileScripts? Nothing was saved.` | A name in the settings has a typing mistake. Correct it and run the script again. |
| `A dump is already running (43 %). Wait until it says Done.` | You started it twice. Wait for the first one. If that one died, try again after a minute. |
| `FAILED: the game has no objects. Wait until you are in the game, then run it again.` | You were too early. Run it again when your character is there. |
| `FAILED: could not write to <folder> (<reason>). Is the disk full? Nothing was saved.` | Make room on your disk and run it again. |
| `Problem, 3 times: ...` | Something was left out, but the dump goes on. `summary.txt` has the list. |

**Roblox closes in the middle of a dump.** That happened in one of our nine live dumps. What was saved until then is in the folder: there it was every script and 98 % of the objects. `summary.txt` then says `NOT FINISHED`. Join the game again and run it once more.

**You see no message at all.** Press `F9` and look for lines that begin with `[dump]` and the time. No such line? Then the script did not start. Copy `dump.lua` again, paste the whole file without changes and run it.

**The game stutters while it runs.** Lower `WorkPerFrame` in the settings below.

## Settings

You do not have to change anything. If you want to, the settings are at the top of `dump.lua`.

Example: to skip the scripts, change `DecompileScripts = true,` to `DecompileScripts = false,` and run the script again. Change only the word after the `=` and keep the comma.

| Setting | Is set to | What it does |
|---|---|---|
| `DecompileScripts` | `true` | Saves the code of the scripts. `false` is faster in games with thousands of them. |
| `SaveJSON` | `true` | Saves the data for other programs. The Studio step below needs it. |
| `SaveRebuild` | `false` | Saves a script that builds the map again. The Studio step below is the better way. |
| `SnapshotPlayers` | `false` | Saves an extra list of the players on the server and where they stand. |
| `Notify` | `true` | Shows the small messages in the game. |
| `OutputFolder` | `"game dumps"` | The folder for your dumps. |
| `WorkPerFrame` | `0.05` | Lower it to `0.02` when the game stutters. |

The other 17 are for special cases. They are in the [guide](GUIDE.md#all-settings).

## Open a dump in Studio

You can turn a dump into a place file with the objects and the code in it. **This is new, and nobody has opened such a file in Studio yet.** We tried it with three real dumps. It built 21,825 to 57,052 objects in 3 to 7 seconds each, and the files could be read back without Studio.

1. On the front page of this project press **Code**, then **Download ZIP**, and unpack it.
2. Get [lune 0.11.1](https://github.com/lune-org/lune/releases/tag/v0.11.1), a free program that runs scripts like this one on your PC. For most Windows PCs the right file is `lune-0.11.1-windows-x86_64.zip`. Put its `lune.exe` next to `dump.lua` in the folder from step 1.
3. Open a terminal in that folder. In Windows 11, right-click an empty spot and choose **Open in Terminal**.
4. Right-click your dump folder and choose **Copy as path**. Type `.\lune run tools/to_place.luau` and a space, then paste the path. It already has its quotes. The whole line looks like this:

```
.\lune run tools/to_place.luau "C:\Users\you\AppData\Local\Potassium\workspace\game dumps\Lantern Harbor_2026-12-27_14-05-12"
```

Press Enter. It is done when it says `wrote ... place.rbxl`. Open `place.rbxl` in your dump folder with Studio.

## What it cannot do

These things are not in any dump:

- **Code that runs on the server.** It never reaches your PC.
- **Terrain.** That means hills and water made with the terrain tools.
- **Things the game has not sent you.** Some games only send what is near you. `summary.txt` says when a game does that.
- **The original text of the scripts.** The code is put back together from what your client runs. Comments are gone, and names can be different.

## More

- [Guide](GUIDE.md): all settings, every file, starting it from your own script, tests and benchmark
- [Changes](CHANGELOG.md): what is new in 1.1.0
- [Tools](tools/README.md): how the speed graph is updated
- [Rights checker](rights/README.md): a small extra tool for your own projects. It checks a list of your assets: does every one have a licence and a permission?
