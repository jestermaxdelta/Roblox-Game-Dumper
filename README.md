# Game Dumper

A script that saves what your client can see of a Roblox game as text files you can search: objects, properties, remotes, asset ids and script code. Use it to see how a game is built, find the script behind a button, or compare two versions.

**Know this first.** It runs in an executor, a program that runs scripts in your Roblox client. Roblox does not allow executors, so your account is at risk whenever you use one. Roblox also crashed in one of nine live dumps with version 1.1.0, for a reason we have not found. The script only reads the game and sends nothing to its server. Use it for your own games, or games you may copy.

**Get it:** [`dump.lua`](dump.lua) is the whole dumper.

A piece of `tree.txt`, from an invented game:

```text
StarterGui [StarterGui] #18
  ShopGui [ScreenGui] #19
    Window [Frame] #20
      Title [TextLabel] #21
      Coins [TextLabel] #22
    Shop [LocalScript] #23
```

For the remote `BuyLantern`, `remotes.txt` adds `sent from 23_Shop.lua:9  Remotes.BuyLantern:FireServer(name, amount)`. So line 9 of the Shop script tells the server what you buy.

## Set it up

You need an executor with `writefile`, `appendfile` and `makefolder`, and a decompiler for readable scripts. Only Potassium has been tried.

1. **Join the game** and wait until your character is there.
2. **Copy the script.** Open [`dump.lua`](dump.lua), press **Copy raw file** (the two squares next to **Raw**) and paste it into your executor.
3. **Run it.** A message in the game says **Saving**, then **Done**. `F9` shows the progress.
4. **Open the folder.** With Potassium, press `Win + R`, paste `%LOCALAPPDATA%\Potassium\workspace\game dumps` and press Enter. Other executors have their own `workspace` folder.

Open the newest dump and start with `summary.txt`, which says what was saved and what is missing. To search all files at once, open the dump folder in VS Code and press `Ctrl + Shift + F`.

| Also in the folder | What it holds |
|---|---|
| `scripts/` | The code, one file per script |
| `assets.txt` | Ids of pictures, sounds, meshes and animations |
| `data/` | The properties of every object |

The guide has [all files](GUIDE.md#the-files-of-a-dump), [all settings](GUIDE.md#all-settings) and the way to turn a dump into a [Studio place file](GUIDE.md#open-a-dump-in-studio), which nobody has opened in Studio yet.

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

The dumps of four live games were 54 to 143 MB with version 1.1.0.

## Limits

- **Player names and user ids are in the files**, yours too. Look through a dump before you share it.
- **Not in a dump:** server code, terrain, and anything the game has not sent to your client.
- **Scripts are decompiled.** Comments are gone and names can differ.

## When something goes wrong

- **No message at all:** press `F9` and look for `[dump]`. If it is not there, paste the whole file again and run it.
- **`This executor cannot save files`:** use one that has the three functions above.
- **Roblox closes during a dump:** join and run it again. The old folder may already have the tree and remotes.
- **The game stutters:** set `WorkPerFrame = 0.02` at the top of `dump.lua`.

[More messages](GUIDE.md#what-the-console-says) · [Guide](GUIDE.md) · [Changes](CHANGELOG.md)
