# Game Dumper

A script that saves a Roblox game as text files you can search: objects, properties, remotes, asset ids and script code. For developers who want to see how a game is built, find the script behind a button, or compare two versions.

**Get it:** copy [`dump.lua`](dump.lua). That one file is the whole dumper. The [ZIP](https://github.com/jestermaxdelta/Roblox-Game-Dumper/archive/refs/heads/main.zip) adds the tool that makes a [Studio place file](#open-a-dump-in-studio).

Use it for your own games, or games you may copy. It runs in an executor, a program that runs scripts in your Roblox client. **Roblox does not allow executors, so your account is at risk whenever you use one.**

## What a dump looks like

`tree.txt` lists every object with its class and number:

```text
ReplicatedStorage [ReplicatedStorage] #12
  Remotes [Folder] #13
    BalanceChanged [RemoteEvent] #14
    BuyLantern [RemoteEvent] #15
    GetPrices [RemoteFunction] #16
  LanternData [ModuleScript] #17
StarterGui [StarterGui] #18
  ShopGui [ScreenGui] #19
    Window [Frame] #20
      Title [TextLabel] #21
      Coins [TextLabel] #22
    Shop [LocalScript] #23
```

`remotes.txt` shows the code that talks to the server:

```text
RemoteEvent  0  ReplicatedStorage.Remotes.BuyLantern
    sent from 23_Shop.lua:9  Remotes.BuyLantern:FireServer(name, amount)
RemoteFunction  -  ReplicatedStorage.Remotes.GetPrices
    sent from 23_Shop.lua:5  local prices = Remotes.GetPrices:InvokeServer()
```

So line 9 of the Shop script, object 23, tells the server what you buy. The 0 means that nothing on your client listens to that remote.

<sub>Real output of `dump.lua`, run outside Roblox on a small invented game.</sub>

| Also in the folder | What it holds |
|---|---|
| `summary.txt` | What was saved, what is missing, what to open next |
| `scripts/` | The code, one file per script |
| `assets.txt` | Ids of pictures, sounds, meshes and animations |
| `data/` | The properties of every object |

[Every file explained](GUIDE.md#the-files-of-a-dump)

## Set it up

You need an executor with `writefile`, `appendfile` and `makefolder`, and a decompiler for readable scripts. Only Potassium has been tried.

1. **Join the game** and wait until your character is there.
2. **Copy the script.** Open [`dump.lua`](dump.lua), press **Copy raw file** (the two squares next to **Raw**) and paste it into your executor.
3. **Run it.** A message in the game says **Saving**, then **Done**. `F9` shows the progress.
4. **Open the folder.** With Potassium, press `Win + R`, paste this line and press Enter:

   ```text
   %LOCALAPPDATA%\Potassium\workspace\game dumps
   ```

   Other executors have their own `workspace` folder. Open the newest dump and start with `summary.txt`.

To search all files at once, open the dump folder in VS Code and press `Ctrl + Shift + F`.

## Settings

They are at the top of `dump.lua`, and you can leave them alone. `DecompileScripts = false` skips the code and saves time in games with thousands of scripts. `WorkPerFrame = 0.02` helps when the game stutters during a dump. [All settings](GUIDE.md#all-settings)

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

More objects and more scripts take longer. The dumps of four live games were 54 to 143 MB, most of it in `data/`.

## Open a dump in Studio

`tools/to_place.luau` turns a dump into a place file with its objects and code. It worked on three real dumps, 3 to 7 seconds each, but **nobody has opened the result in Studio yet**. [Steps for Windows](GUIDE.md#open-a-dump-in-studio)

## Before you run it

- **Roblox crashed in one of nine live dumps**, for a reason we have not found. Do not run it while something in the game must not stop.
- **The files hold player names and user ids**, yours too. Look through a dump before you share it.
- **It only reads the game.** It sends nothing to the server and asks Roblox only for the game's name.
- **Not in a dump:** server code, terrain, and anything the game has not sent to your client.
- **Scripts are decompiled.** Comments are gone and names can differ.

## When something goes wrong

| What you see | What to do |
|---|---|
| No message at all | Press `F9` and look for lines with `[dump]`. If there are none, paste the whole file again and run it. |
| `This executor cannot save files` | Use one that has the three functions above. |
| Roblox closes during a dump | Join and run it again. The old folder still has the tree and remotes. |
| A script says `Empty bytecode` | That is normal. Your client never got its code. |
| A script ends in `.luac` | The executor could not decompile it. This is the bytecode. |

[More messages](GUIDE.md#what-the-console-says)

[Guide](GUIDE.md) · [Changes](CHANGELOG.md) · [Update the speed graph](tools/README.md) · [Check the rights to your assets](rights/README.md)
