import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

from tools import speed_charts as speed


BASE = f"intro\n{speed.START}\n{speed.END}\nbenchmark unchanged\n"


class SpeedCharts(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.repo = Path(folder.name) / "with spaces & punctuation"
        self.root = self.repo / "game dumps"
        self.root.mkdir(parents=True)
        self.state = self.repo / "private"
        self.state.mkdir()
        (self.repo / "assets" / "readme").mkdir(parents=True)
        for name in (*speed.PICTURES.values(), "README.md"):
            (self.repo / name).write_text(BASE, encoding="utf-8", newline="\n")

    def report(self, name, text):
        p = self.root / name
        p.parent.mkdir(exist_ok=True)
        p.write_text(text, encoding="utf-8")
        os.utime(p, (1000, 1000))
        return p

    def v1(self, title="Test", seconds="10.00", stamp="01", place=12345, count=120):
        return self.report(f"{title}_2026-12-10_10-01-{stamp}/summary.txt",
                           f"GameDumper v1.0.0\nName: Ugc\nPlaceId: {place}\nJobId: PRIVATE_JOB\n"
                           f"Player: PRIVATE_USER\nInstances: {count}\nErrors: 0\nDuration: {seconds}s"
                           f"\n\n-- class breakdown --\nPart   {count}")

    def v11(self, title="Second", seconds="3.25", stamp="50", place=67890, count=100,
            status="complete", problems="", errors=0, folder=None, steps=(0.4, 2.5, 0, 0.1, 0.01)):
        return self.report(f"{folder or 'Second'}_2026-12-27_10-01-{stamp}/summary.txt",
                           f"{title}\nSaved on 2026-12-27 at 10:01, took 3 s\n{count} objects\nStatus:  {status}\n\n"
                           f"WHAT TO OPEN FIRST\n  tree.txt   every object\n\nDETAILS\nGameDumper v1.1.0\nTitle:   {title}\n"
                           f"Name:    Ugc\nPlaceId: {place}\nPlayer:  PRIVATE_USER\nInstances: {count}\n"
                           f"Scripts: 327 of 331 readable, 14 of them copies, 4 without bytecode\nErrors: {errors}\n"
                           f"Duration: {seconds}s\nTime per step: list {steps[0]:.2f} s, read {steps[1]:.2f} s, waiting for scripts {steps[2]:.2f} s, "
                           f"index {steps[3]:.2f} s, files {steps[4]:.2f} s, longest pause for the game 0.06 s\n{problems}"
                           f"\n-- class breakdown --\nPart   {count - 1}\n?      1\n")

    def scan(self, runs=None):
        runs = {} if runs is None else runs
        speed.scan(self.root, runs, time.time())
        return runs

    def update(self, mode="write"):
        return speed.update(self.repo, self.root, self.state, mode)

    def test_only_the_newest_dump_of_the_newest_version(self):
        self.v1("[XMAS] One", "46.44", "01", 5, 69391)
        self.v1("Two", "29.26", "03", 99999, 56034)
        os.utime(self.v11("One", "19.58", "01", 5, 72639, folder="[XMAS P2] One"), (1100, 1100))
        os.utime(self.v11("Three", "3.25", "04", 7, 100, folder="Three"), (1200, 1200))
        os.utime(self.v11("One", "8.26", "02", 5, 71721, folder="[XMAS P2] One"), (1300, 1300))
        runs = self.scan()
        self.assertEqual(len(self.scan(runs)), 5)
        files = speed.render(BASE, runs)
        self.assertEqual(files, speed.render(files["README.md"], runs))
        readme = files["README.md"]
        self.assertTrue(readme.endswith("benchmark unchanged\n"))
        self.assertEqual([line for line in readme.splitlines() if line.startswith("| ")][2:],
                         ["| Three | 100 | 331 | 3.3 s |", "| One | 71,721 | 331 | 8.3 s |"])
        for text in ("46", "29", "20 s", "Two", "1.0.0", "PRIVATE_", "72,639"):
            self.assertNotIn(text, readme)
        for name in speed.PICTURES.values():
            svg = files[name]
            ElementTree.fromstring(svg)
            for text in (">3.3 s<", ">8.3 s<", ">Three<", "71,721 objects", "331 scripts", "Game Dumper 1.1.0"):
                self.assertIn(text, svg)
            for text in (">3 to 8 s<", "71,821", "6,240", "per second"):  # no totals above the bars
                self.assertNotIn(text, svg)
            self.assertNotIn("PRIVATE_", svg)
        # A history from before 1.1 only knows "v1" and has no steps.
        for run in runs.values():
            if run["version"] == "1.0.0":
                run["version"] = "v1"
        self.assertEqual(speed.render(BASE, runs), files)

    def test_steps_are_where_they_happened(self):
        path = self.v11("One", "8.26", steps=(0.45, 7.35, 0, 0.11, 0.01))
        folder = path.parent / "scripts"
        folder.mkdir()
        for name, second in (("1_A.lua", 1.5), ("2_B.lua", 3.46)):
            (folder / name).write_text("x")
            os.utime(folder / name, (0, 1000 - 8.26 + second))
        run = next(iter(self.scan().values()))
        self.assertEqual([(name, round(start, 2), round(end, 2)) for name, start, end in speed.lanes(run)],
                         [("Find every object", 0.34, 0.79), ("Save the scripts", 0.79, 3.46),
                          ("Save every setting", 0.79, 8.14), ("Link scripts and remotes", 8.14, 8.26)])
        # A single game is shown step by step.
        for small in (False, True):
            svg = speed.chart([run], "1.1.0", "light", small)
            for text in (f">{run['title']}: 100 objects in 8.3 s<", ">Find every object<", ">Save every setting<", ">Link scripts and remotes<"):
                self.assertIn(text, svg)
        # Without a folder of scripts, and without the steps, less is shown and nothing breaks.
        run["scripts_done"] = None
        self.assertEqual(len(speed.lanes(run)), 3)
        del run["steps"]
        self.assertEqual(speed.lanes(run), [])
        ElementTree.fromstring(speed.chart([run], "1.1.0", "dark", True))

    def test_many_games(self):
        games = [dict(title=f"Game {i}", objects=1000 * i, seconds=float(i), modified=-i) for i in range(1, 13)]
        for small in (False, True):
            svg = speed.chart(games, "1.1.0", "light", small)
            ElementTree.fromstring(svg)
            self.assertIn("The 8 newest games", svg)
            self.assertIn(">Game 8<", svg)
            self.assertNotIn(">Game 9<", svg)
        self.assertEqual(sum(line.startswith("| Game ") for line in speed.section("1.1.0", games).splitlines()), 13)

    def test_long_times(self):
        span = lambda *times: speed.span_text([dict(seconds=time) for time in times])
        self.assertEqual([span(5.17, 20.58), span(8.26, 8.4), span(5, 155.24)], ["5 to 21 s", "8 s", "5.0 s to 2 min 35 s"])
        self.assertEqual([speed.seconds_text(x) for x in (0.45, 7.35, 9.96, 38.56, 99.6, 155.24)],
                         ["0.5 s", "7.4 s", "10 s", "39 s", "1 min 40 s", "2 min 35 s"])
        for total in (0.8, 8.26, 38, 93, 700):
            self.assertLessEqual(len(speed.ticks(total)), 7)

    def test_history_survives_cleanup_and_identical_repeat(self):
        path = self.v1()
        self.update()
        path.unlink()
        self.v1(stamp="01 (2)")
        self.update()
        self.update()
        history = (self.state / "history.json").read_text()
        self.assertEqual(len(json.loads(history)["runs"]), 2)
        self.assertNotIn("PRIVATE_", history)
        self.assertNotIn("2026-12", history)
        self.assertIn("| Test | 120 | - | 10 s |", (self.repo / "README.md").read_text())

    def test_incomplete_and_recent_writes_are_retried(self):
        p = self.v1()
        original = p.read_text()
        for text in (original[:-1], original.replace("Errors: 0", "Errors: 1"),
                     original.replace("Errors: 0", "Errors: 0\nFilesystem errors: 2"),
                     original.replace("10.00s", "0s"), "garbage"):
            self.report(p.relative_to(self.root), text)
            self.assertFalse(self.scan())
        self.report(p.relative_to(self.root), original)
        os.utime(p, None)
        self.assertFalse(self.scan())
        os.utime(p, (1000, 1000))
        self.assertEqual(len(self.scan()), 1)

    def test_reports_of_1_1(self):
        for changes in [dict(status="NOT FINISHED. The dump is still running"), dict(status="FAILED: disk full"),
                        dict(seconds="0"), dict(place=0),
                        dict(status="complete, with 1 kind of problems", errors=1,
                             problems="\n-- problems --\n     1  file not written\n        tree.txt (disk full)\n")]:
            self.v11(**changes)
            self.assertFalse(self.scan())
        # One property that cannot be read is no reason to leave out the run.
        self.v11(status="complete, with 1 kind of problems", errors=1,
                 problems="\n-- problems --\n     1  property not readable\n        A.B (Name: x)\n        A.C (Name: y)\n")
        run = next(iter(self.scan().values()))
        self.assertEqual((run["version"], run["objects"], run["seconds"], run["scripts"]), ("1.1.0", 100, 3.25, [327, 331]))

    def test_malicious_title_is_text_and_layout_grows(self):
        self.v11(title='@person | [title](https://example.org)<script>&' + "山" * 100, folder="Game")
        files = speed.render(BASE, self.scan())
        self.assertNotIn("@person", files["README.md"])
        self.assertNotIn("https://", files["README.md"])
        for name in speed.PICTURES.values():
            ElementTree.fromstring(files[name])
            self.assertNotIn("<script>", files[name])
        # A history that lost games must not empty the table.
        self.v11("Other", stamp="51", place=5, folder="Other")
        more = speed.render(BASE, self.scan())
        with self.assertRaises(ValueError):
            speed.render(more["README.md"], {1: next(iter(self.scan().values()))})
        with self.assertRaises(ValueError):
            speed.render("no markers", self.scan())

    def test_wrong_repository_blocks_publication(self):
        with patch.object(speed, "command") as cmd:
            for url, branch, key in (("https://example.org/other", "main", speed.REPOSITORY_ID),
                                     ("https://github.com/jestermaxdelta/other", "main", speed.REPOSITORY_ID),
                                     ("https://github.com/" + speed.REPOSITORY, "dev", speed.REPOSITORY_ID),
                                     ("https://github.com/" + speed.REPOSITORY, "main", 1)):
                cmd.return_value = json.dumps(dict(id=key, private=False, default_branch=branch))
                with self.assertRaises(RuntimeError):
                    speed.verify_repository(self.repo, url)
            cmd.return_value = json.dumps(dict(id=speed.REPOSITORY_ID, private=False, default_branch="main"))
            speed.verify_repository(self.repo, "https://github.com/" + speed.REPOSITORY + ".git")

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, capture_output=True,
                              check=True, text=True).stdout.strip()

    @patch.object(speed, "verify_repository")
    def test_local_git_publish_retry_dedup_and_staged_edits(self, verify):
        # Local bare repository only. No network credentials or remote test uploads.
        self.git("init", "-b", "main")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "user.name", "Offline Test")
        self.git("config", "commit.gpgSign", "false")
        self.git("config", "core.autocrlf", "false")
        self.git("add", "README.md", *speed.PICTURES.values())
        self.git("commit", "-m", "base")
        remote = self.repo.parent / "remote.git"
        self.git("init", "--bare", "-b", "main", str(remote))
        self.git("remote", "add", "origin", str(remote))
        self.git("push", "-u", "origin", "main")
        self.v1()
        verify.side_effect = RuntimeError("offline")
        with self.assertRaisesRegex(RuntimeError, "offline"):
            self.update("publish")
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "1")
        verify.side_effect = None
        self.update("publish")
        self.update("publish")
        self.assertEqual(verify.call_count, 2)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")
        self.assertEqual(set(self.git("diff", "--name-only", "HEAD^").splitlines()),
                         {"README.md", *speed.PICTURES.values()})
        self.v1(seconds="30", stamp="02")
        self.v11()
        (self.repo / "draft").write_text("untouched")
        self.git("add", "draft")
        with self.assertRaisesRegex(RuntimeError, "clean main"):
            self.update("publish")
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "draft")
        self.assertEqual(self.git("rev-list", "--count", "origin/main"), "2")
        self.git("restore", "--staged", "draft")
        self.update("publish")
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))
        self.assertIn("| Second | 100 | 331 | 3.3 s |", self.git("show", "origin/main:README.md"))
        self.assertIn(">Second: 100 objects in 3.3 s<", self.git("show", "origin/main:" + speed.PICTURES["light", False]))
        self.assertEqual(self.git("diff", "--name-only", "HEAD"), "")
        self.assertNotIn("draft", self.git("ls-tree", "--name-only", "origin/main"))


if __name__ == "__main__":
    unittest.main()
