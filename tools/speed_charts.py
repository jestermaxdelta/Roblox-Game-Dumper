"""Draw the speed graph of the readme from finished dumps on this PC (Python 3.12)."""

import argparse
from hashlib import sha256
from html import escape
import json
import math
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata


PICTURES = {(theme, small): f"assets/readme/speed-{theme}{'-small' if small else ''}.svg"
            for theme in ("light", "dark") for small in (False, True)}
START = "<!-- speed-charts:start -->"
END = "<!-- speed-charts:end -->"
STAMP = re.compile(r"(.+)_(\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d(?: \(\d+\))?)$")
MAX_REPORT = 2 * 1024 * 1024


def digest(value):
    return sha256(value.encode("utf-8")).hexdigest()


def clean_title(value):
    value = "".join(c for c in value if not unicodedata.category(c).startswith("C"))
    value = re.sub(r"^(?:\s*\[[^\]]*\]\s*)+", "", value)
    value = " ".join(value.split())[:80]
    return "" if value.casefold() in ("game", "ugc", "place", "untitled") else value


def read_report_text(text):
    header, marker, classes = text.partition("-- class breakdown --")
    start = re.search(r"^GameDumper v(1\.\d+\.\d+)[ \t]*$", header, re.MULTILINE)
    if not marker or not start:
        return
    fields = {}
    for line in header[start.end():].strip().splitlines():
        if not line.strip():
            break  # The list of problems follows after an empty line.
        key, sep, value = line.partition(":")
        if sep:
            if key in fields:
                return
            fields[key] = value.strip()
    if start[1].startswith("1.0."):
        if fields["Errors"] != "0" or fields.get("Filesystem errors", "0") != "0":
            return
    else:
        # Since 1.1 the report starts with a status. Errors also counts properties that no client
        # can read, so only the status and the files decide.
        if not re.search(r"^Status:\s+complete\b", header[:start.start()], re.MULTILINE):
            return
        if re.search(r"^\s+\d+  file not written", header, re.MULTILINE):
            return
    count = int(fields["Instances"])
    # The writer emits Duration before the last part of the file.
    if sum(int(row.split()[-1]) for row in classes.splitlines() if row.strip()) != count:
        return
    if not re.fullmatch(r"\d+(?:\.\d+)?s", fields["Duration"]):
        return
    run = dict(version=start[1], place=int(fields["PlaceId"]), title=fields.get("Title") or fields.get("Name", ""),
               objects=count, seconds=float(fields["Duration"][:-1]))
    # "list 0.45 s, read 7.35 s, waiting for scripts 0.00 s, index 0.11 s, files 0.01 s, longest pause ..."
    steps = dict(re.findall(r"(list|read|scripts|index|files) (\d+\.\d+) s", fields.get("Time per step", "")))
    if len(steps) == 5:
        run["steps"] = {name: float(value) for name, value in steps.items()}
    readable = re.match(r"(\d+) of (\d+) readable", fields.get("Scripts", ""))
    if readable:
        run["scripts"] = [int(readable[1]), int(readable[2])]
    return run


def last_script(folder, end, seconds):
    """When the last script was saved, in seconds after the start. The report has no line for it."""
    try:
        times = [entry.stat().st_mtime for entry in os.scandir(folder / "scripts") if entry.is_file()]
    except OSError:
        return None
    return round(min(max(max(times) - end + seconds, 0), seconds), 2) if times else None


def read_report(path, now):
    before = path.lstat()
    if (not stat.S_ISREG(before.st_mode) or path.is_symlink() or
            before.st_size > MAX_REPORT or now - before.st_mtime < 5):
        return
    with path.open("rb") as stream:
        raw = stream.read(MAX_REPORT + 1)
    if len(raw) != before.st_size or before.st_mtime_ns != path.stat().st_mtime_ns:
        return
    run = read_report_text(raw.decode("utf-8-sig"))
    if not run or run["place"] <= 0 or run["objects"] <= 0 or not 0 < run["seconds"] < math.inf:
        return
    stamp = STAMP.fullmatch(path.parent.name)
    title = clean_title(stamp[1]) if stamp else ""
    run["title"] = title or clean_title(run["title"]) or "Untitled game"
    # The stamps include the same-second collision suffix. A reusable output
    # directory instead gets a new sample each time its final report is replaced.
    identity = stamp[2] if stamp else f"{path.parent.name}/{before.st_mtime_ns}"
    run["game"] = digest(str(run.pop("place")))
    run["modified"] = before.st_mtime_ns
    if "steps" in run and "scripts" in run:
        run["scripts_done"] = last_script(path.parent, before.st_mtime, run["seconds"])
    return digest(f"v1/{run['game']}/{identity}"), run  # "v1" stays, so that no old run counts twice


def scan(root, runs, now):
    folders = [root]
    for child in root.iterdir():
        if child.is_dir() and not child.is_symlink() and not child.is_junction():
            folders.append(child)
    for folder in folders:
        try:
            item = read_report(folder / "summary.txt", now)
        except (OSError, ValueError, KeyError, TypeError, IndexError, OverflowError):
            continue  # Missing, malformed or still being written. Retry on the next scan.
        if item:
            key, run = item
            runs[key] = run


# ---------------------------------------------------------------- what is shown

def version_of(run):
    version = "1.0.0" if run["version"] == "v1" else run["version"]  # "v1" is from an older history
    return tuple(int(part) for part in version.split("."))


def newest(runs):
    """The newest dump of each game with the newest version, the newest one first."""
    version = max(version_of(run) for run in runs.values())
    games = {}
    for run in sorted(runs.values(), key=lambda run: run["modified"]):
        if version_of(run) == version:
            games[run["game"]] = run
    return ".".join(map(str, version)), sorted(games.values(), key=lambda run: -run["modified"])


def seconds_text(value):
    value = float(value) + 1e-6  # 0.45 is 0.5, and not 0.4 because of how a computer stores it
    return f"{value:.1f} s" if value < 9.95 else f"{value:.0f} s" if value < 99.5 else f"{value // 60:.0f} min {value % 60:.0f} s"


def lanes(run):
    """(name, start, end) of every step, in seconds after the start."""
    steps = run.get("steps")
    if not steps:
        return []
    total = run["seconds"]
    find = max(total - sum(steps.values()), 0)  # Before the first step it asks Roblox for the name of the game.
    read = find + steps["list"]
    link = read + steps["read"] + steps["scripts"]
    rows = [("Find every object", find, read), ("Save the scripts", read, run.get("scripts_done")),
            ("Save every setting", read, read + steps["read"]), ("Link scripts and remotes", link, total)]
    return [row for row in rows if row[2] is not None and row[2] > row[1]]


# ---------------------------------------------------------------- the graph

# The surfaces and inks of GitHub's own pages, so that the graph belongs to the page. One blue for all bars:
# they all show the same thing, time. Both blues are checked against their surface.
THEMES = {
    "light": dict(surface="#ffffff", border="#d1d9e0", ink="#1f2328", soft="#59636e", grid="#e4e8ec", bar="#257de0"),
    "dark": dict(surface="#0d1117", border="#3d444d", ink="#f0f6fc", soft="#9198a1", grid="#232a33", bar="#338ced"),
}
MOST_BARS = 8
FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', 'Noto Sans', Helvetica, Arial, sans-serif"


def shorten(text, most):
    width = 0
    for i, char in enumerate(text):
        width += 2 if unicodedata.east_asian_width(char) in ("F", "W") else 1
        if width > most:
            return text[:i].rstrip() + "…"
    return text


def ticks(total):
    step = next((step for step in (1, 2, 5, 10, 20, 30, 60, 120, 300) if total / step <= 6), 600)
    return [step * i for i in range(int(total / step) + 1)]


def span_text(games):
    """The shortest and the longest time, "5 to 21 s"."""
    low, high = (pick(run["seconds"] for run in games) for pick in (min, max))
    if high >= 99.5:
        return f"{seconds_text(low)} to {seconds_text(high)}"
    low, high = f"{low:.0f}", f"{high:.0f}"
    return f"{low} s" if low == high else f"{low} to {high} s"


def chart(games, version, theme, small):
    """One game: its dump, step by step. More games: one bar for each, the shortest first."""
    c = THEMES[theme]
    run = games[0]
    many = len(games) > 1
    shown = sorted(games[:MOST_BARS], key=lambda g: g["seconds"])
    rows = [(g["title"], 0, g["seconds"], g) for g in shown] if many else [(*lane, None) for lane in lanes(run)]
    total = shown[-1]["seconds"] if many else run["seconds"]
    out = []

    def text(x, y, size, value, color="ink", weight=400, anchor="start", extra=""):
        out.append(f'  <text x="{x:g}" y="{y:g}" font-size="{size}" font-weight="{weight}" fill="{c[color]}" '
                   f'text-anchor="{anchor}"{extra}>{escape(value)}</text>')

    if small:
        width, left, right, top, row, bar = 400, 22, 378, 208, 52 if many else 48, 12
        x0, x1 = left, right - 48
        title, hero, stats, stat_y, stat_size = 36, 88, (22, 142, 250), 134, 19
    else:
        width, left, right, top, row, bar = 880, 32, 848, 158, 52 if many else 38, 14
        x0, x1 = 250 if many else 220, right - 52
        title, hero, stats, stat_y, stat_size = 44, 102, (486, 616, 730), 80, 24
    bottom = top + row * len(rows)
    height = bottom + (62 if rows else 16)

    objects = sum(g["objects"] for g in games)
    speed = f"{objects / sum(g['seconds'] for g in games):,.0f}"
    if many:
        text(left, title, 14 if small else 15, "A whole game saved in", "ink", 600)
        numbers = [(f"{len(games)}", "games"), (f"{objects:,}", "objects"), (speed, "objects per second")]
        stats = (22, 112, 250) if small else (506, 594, 730)
    else:
        text(left, title, 14 if small else 15, shorten(run["title"], 30 if small else 40) + " saved in", "ink", 600)
        numbers = [(f"{objects:,}", "objects"), (speed, "objects per second")]
        if run.get("scripts"):
            numbers.insert(1, (f"{run['scripts'][1]:,}", "scripts"))
    text(left - 2, hero, 50 if small else 56, span_text(games) if many else seconds_text(total), "ink", 600, extra=' letter-spacing="-1.5"')
    for x, (value, label) in zip(stats, numbers):
        text(x, stat_y, stat_size, value, "ink", 600)
        text(x, stat_y + 21, 12 if small else 13, label, "soft")

    # Keeps a gridline from running through the letters.
    clear = f' paint-order="stroke" stroke="{c["surface"]}" stroke-width="5" stroke-linejoin="round"'

    def at(second):
        return x0 + (x1 - x0) * second / total

    if rows:
        for second in ticks(total):
            x = round(at(second)) + 0.5
            out.append(f'  <path d="M{x} {top - 8}V{bottom}" stroke="{c["grid"]}"/>')
            text(x, bottom + 19, 12, f"{second} s" if second == 0 else f"{second:g}", "soft", anchor="middle" if second or not small else "start",
                 extra=' font-variant-numeric="tabular-nums"')
    for i, (name, start, end, g) in enumerate(rows):
        y = top + row * i
        middle = y + (28 if small else 18 if g else 13)
        size = ""
        if g:
            name = shorten(name, 22)
            size = f"{g['objects']:,} objects" + (f", {g['scripts'][1]:,} scripts" if g.get("scripts") else "")
        if small:
            text(left, y + 13, 13, name, extra=clear)
            if size:
                text(right, y + 13, 12, size, "soft", anchor="end", extra=clear)
        else:
            text(left, middle - 3 if size else middle + 5, 14, name)
            if size:
                text(left, middle + 15, 12, size, "soft")
        # A step of a tenth of a second still has to be visible.
        w = max(at(end) - at(start), 4)
        x = min(at(start), x1 - w)
        r = min(4, w / 2)
        if g:  # It grows out of the zero line, so only the far end is round.
            out.append(f'  <path d="M{x:.1f} {middle - bar / 2:g}h{w - r:.1f}q{r:g} 0 {r:g} {r:g}v{bar - 2 * r:g}q0 {r:g} {-r:g} {r:g}h{r - w:.1f}z" fill="{c["bar"]}"/>')
        else:
            out.append(f'  <rect x="{x:.1f}" y="{middle - bar / 2:g}" width="{w:.1f}" height="{bar}" rx="{r:g}" fill="{c["bar"]}"/>')
        text(x + w + 8, middle + 4.5, 13, seconds_text(max(end - start, 0.1)), "soft", extra=clear)
    if rows:
        what = "Newest dump" if not many else "Newest dump of each game" if len(shown) == len(games) else f"The {len(shown)} newest games"
        text(left, height - 16, 12, f"{what}, Game Dumper {version}", "soft")

    if many:
        label = f"{len(games)} games, each saved in {span_text(games)}"
        detail = ". ".join(f"{g['title']}: {seconds_text(g['seconds'])} for {g['objects']:,} objects" for g in shown)
    else:
        label = f"{run['title']}: {seconds_text(total)} for {run['objects']:,} objects"
        detail = ". ".join(f"{name}: from {start:.1f} to {end:.1f} seconds" for name, start, end, _ in rows)
    return "\n".join([
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img" aria-labelledby="title desc">',
        f'  <title id="title">{escape(label)}</title>', f'  <desc id="desc">{escape(detail)}.</desc>',
        f'  <rect x="0.5" y="0.5" width="{width - 1}" height="{height - 1}" rx="12" fill="{c["surface"]}" stroke="{c["border"]}"/>',
        f'  <g font-family="{FONT}">', *("  " + line for line in out), '  </g>', '</svg>']) + "\n"


# ---------------------------------------------------------------- the readme

def markdown_title(title):
    # Keep game-provided text out of Markdown syntax, mentions and raw HTML.
    return "".join(c if c.isalnum() or c in " -'" else f"&#{ord(c)};" for c in title)


def section(version, games):
    table = sorted(games, key=lambda g: g["seconds"])
    if len(games) > 1:
        intro = f"Each bar is the newest dump of one game, with version {version}."
        alt = f"{len(games)} games. " + " ".join(f"{markdown_title(g['title'])}: {seconds_text(g['seconds'])} for {g['objects']:,} objects." for g in table)
    else:
        run = games[0]
        intro = f"The newest dump with version {version}, second by second. The scripts and the settings are saved at the same time."
        alt = " ".join([f"A dump of {markdown_title(run['title'])} took {seconds_text(run['seconds'])} for {run['objects']:,} objects.",
                        *(f"{name}: second {start:.1f} to {end:.1f}." for name, start, end in lanes(run))])
    sources = "\n".join(f'  <source media="(prefers-color-scheme: {theme}){" and (max-width: 620px)" if small else ""}" srcset="{PICTURES[theme, small]}">'
                        for theme, small in (("dark", True), ("dark", False), ("light", True)))
    rows = "\n".join(f"| {markdown_title(g['title'])} | {g['objects']:,} | "
                     f"{'{:,}'.format(g['scripts'][1]) if g.get('scripts') else '-'} | {seconds_text(g['seconds'])} |" for g in table)
    return f"""{START}

{intro}

<picture>
{sources}
  <img alt="{alt}" src="{PICTURES['light', False]}" width="100%">
</picture>

<details>
<summary>The numbers as a table</summary>

| Game | Objects | Scripts | Time |
| --- | ---: | ---: | ---: |
{rows}

</details>

{END}"""


def render(readme, runs):
    if readme.count(START) != 1 or readme.count(END) != 1 or readme.index(START) > readme.index(END):
        raise ValueError("Expected one marked speed chart section")
    old = readme[readme.index(START):readme.index(END) + len(END)]
    version, games = newest(runs)
    if f"with version {version}" in old and len(games) < sum(line.startswith("| ") for line in old.splitlines()) - 2:
        raise ValueError("History is missing games already in the README. Restore history.json first.")
    return {"README.md": readme.replace(old, section(version, games)),
            **{name: chart(games, version, theme, small) for (theme, small), name in PICTURES.items()}}


# Only this repository may receive automated commits. It is public, and so are the names of the games in the table.
REPOSITORY = "jestermaxdelta/Roblox-Game-Dumper"
REPOSITORY_ID = 1513366022


def command(args, cwd, *, data=None, env=None, strip=True):
    environment = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "GH_PROMPT_DISABLED": "1", **(env or {})}
    result = subprocess.run(args, cwd=cwd, input=data, capture_output=True,
                            env=environment, timeout=60, check=True,
                            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    text = result.stdout.decode("utf-8")
    return text.strip() if strip else text


def verify_repository(repo, url):
    target = url.removeprefix("https://github.com/").removesuffix(".git")
    if not url.startswith("https://github.com/") or target != REPOSITORY:
        raise RuntimeError("Unexpected origin for chart publication")
    info = json.loads(command(["gh", "api", "--hostname", "github.com", f"repos/{target}"], repo))
    if info["id"] != REPOSITORY_ID or info["default_branch"] != "main":
        raise RuntimeError("Expected the Game Dumper repository on main")


def publish(repo, runs):
    def git(*args, **options):
        return command(["git", "-c", "safe.directory=" + repo.as_posix(), *args], repo, **options)

    def clean_head():
        if git("branch", "--show-current") != "main" or git("status", "--porcelain", "-uno"):
            raise RuntimeError("Waiting for a clean main checkout")
        return git("rev-parse", "HEAD")

    head = clean_head()
    files = render(git("show", head + ":README.md", strip=False), runs)
    known = set(git("ls-tree", "-r", "--name-only", head).splitlines())
    if all(name in known and git("show", head + ":" + name, strip=False) == text for name, text in files.items()):
        return
    url = git("remote", "get-url", "--push", "--all", "origin")
    if url != git("remote", "get-url", "--all", "origin"):
        raise RuntimeError("Expected a single matching GitHub fetch and push URL")
    verify_repository(repo, url)
    git("fetch", "--no-tags", "origin", "main")
    if git("rev-parse", "FETCH_HEAD") != head:
        raise RuntimeError("Sync local main with GitHub before publishing charts")

    # Build directly on the verified commit in a throwaway index. A concurrent
    # edit or staged file in the owner's checkout never enters this commit.
    with tempfile.TemporaryDirectory() as tmp:
        env = {"GIT_INDEX_FILE": str(Path(tmp) / "index")}
        git("read-tree", head, env=env)
        for name in files:
            blob = git("hash-object", "-w", "--stdin", data=files[name].encode())
            git("update-index", "--cacheinfo", f"100644,{blob},{name}", env=env)
        tree = git("write-tree", env=env)
    if clean_head() != head:
        raise RuntimeError("Checkout changed while rendering")
    if tree == git("rev-parse", head + "^{tree}"):
        return
    commit = git("commit-tree", tree, "-p", head, "-m", "Refresh the speed graph")
    git("push", "origin", f"{commit}:refs/heads/main")
    if clean_head() != head:
        raise RuntimeError("Charts pushed. Sync main when the checkout is clean.")
    git("merge", "--ff-only", "--no-autostash", "--no-overwrite-ignore", commit)


def save(path, text):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(text.encode("utf-8"))
    os.replace(f.name, path)


def update(repo, root, state_dir, mode):
    history = state_dir / "history.json"
    state = json.loads(history.read_text(encoding="utf-8")) if history.exists() else {"runs": {}}
    runs = state["runs"]
    scan(root, runs, time.time())
    if not runs:
        return "No completed runs yet."
    signature = digest(json.dumps(runs, sort_keys=True))
    version, games = newest(runs)
    summary = f"Version {version}: {len(games)} game{'' if len(games) == 1 else 's'}, newest is {games[0]['title']}, {seconds_text(games[0]['seconds'])}."
    if mode == "preview":
        print(section(version, games))
        return summary
    if mode == "publish" and signature == state.get("published"):
        return summary
    # Persist valid samples even if the network is down or main is busy.
    save(history, json.dumps(state, sort_keys=True))
    if mode == "publish":
        publish(repo, runs)
        state["published"] = signature
        save(history, json.dumps(state, sort_keys=True))
    else:
        for name, text in render((repo / "README.md").read_text(encoding="utf-8"), runs).items():
            if not (repo / name).exists() or (repo / name).read_bytes() != text.encode():
                save(repo / name, text)
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--dumps", type=Path, help="Defaults to the checkout's game dumps folder")
    parser.add_argument("--state", type=Path, default=Path(os.getenv("LOCALAPPDATA", Path.home())) / "GameDumperCharts")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--write", dest="mode", action="store_const", const="write", help="Refresh local files")
    modes.add_argument("--publish", dest="mode", action="store_const", const="publish", help="Push changed charts")
    parser.set_defaults(mode="preview")
    args = parser.parse_args()
    repo = args.repo.resolve()
    state_dir = args.state.resolve()
    if args.mode != "preview":
        state_dir.mkdir(parents=True, exist_ok=True)
    try:
        summary = update(repo, args.dumps or repo / "game dumps", state_dir, args.mode)
        code = 0
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError, KeyError) as exc:
        summary = str(exc) if isinstance(exc, RuntimeError) else f"Update failed ({type(exc).__name__})"
        if isinstance(exc, subprocess.CalledProcessError):
            summary += f" during {Path(exc.cmd[0]).name} {exc.cmd[3] if exc.cmd[0] == 'git' else 'api'}"
        code = 1
    if args.mode == "publish":
        status = state_dir / "status.txt"
        if not status.exists() or status.read_text(encoding="utf-8") != summary:
            save(status, summary)
    if sys.stdout:
        print(summary)
    return code


if __name__ == "__main__":
    sys.exit(main())
