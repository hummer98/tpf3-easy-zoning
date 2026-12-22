"""Tests for tools/export_public.py: python3 -m unittest discover -s tests

Real git in a throwaway repository. The forbidden words are put together
from pieces here, as in the tool, so this public file does not hold them.
"""
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                "..", "tools"))
import export_public  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATHS = ("README.md", "content", "mod.json")
HOME = "/var/" + "home/someone/x"
HOME_HIT = "/var/" + "home"
PLAN = "docs/" + "pla" + "n.md"


def write(path, text, mode="w"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, mode) as f:
        f.write(text)


class ExportTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        gitconfig = os.path.join(self.tmp.name, "gitconfig")
        write(gitconfig, "")
        env = mock.patch.dict(os.environ, {
            "GIT_CONFIG_GLOBAL": gitconfig, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "test@example.com"})
        env.start()
        self.addCleanup(env.stop)
        self.root = os.path.join(self.tmp.name, "repo")
        self.put("README.md", "readme\n")
        self.put("mod.json", "{}\n")
        self.put("content/a.lua", "-- a\n")
        self.put("content/sub/b.lua", "-- b\n")
        self.put("content/pic.png", b"\x89PNG\0" + HOME.encode(), "wb")
        self.put(PLAN, "private design " + HOME + "\n")
        self.git("init", "-q", "-b", "master")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "start, see " + PLAN)
        self.lines = []

    def put(self, rel, text, mode="w"):
        write(os.path.join(self.root, rel), text, mode)

    def git(self, *args):
        return subprocess.run(["git"] + list(args), cwd=self.root,
                              check=True, capture_output=True,
                              text=True).stdout

    def export(self, **kw):
        kw.setdefault("paths", PATHS)
        return export_public.export(self.root, out=self.lines.append, **kw)

    def files(self, rev):
        return self.git("ls-tree", "-r", "--name-only", rev).split()

    def test_one_commit_with_the_listed_files_only(self):
        head = self.git("rev-parse", "HEAD")
        status = self.git("status", "--porcelain")
        new = self.export()
        self.assertEqual(self.git("rev-parse", "public").strip(), new)
        self.assertEqual(self.files(new), [
            "README.md", "content/a.lua", "content/pic.png",
            "content/sub/b.lua", "mod.json"])
        self.assertEqual(self.git("rev-list", "--count", new), "1\n")
        self.assertEqual(self.git("log", "-1", "--format=%s%n%b", new)
                         .strip(), export_public.DEFAULT_MESSAGE)
        # the files are the commit's, byte for byte
        self.assertEqual(self.git("rev-parse", new + ":content"),
                         self.git("rev-parse", "HEAD:content"))
        # the checkout, its index and HEAD are untouched
        self.assertEqual(self.git("rev-parse", "HEAD"), head)
        self.assertEqual(self.git("status", "--porcelain"), status)
        self.assertEqual(self.git("symbolic-ref", "--short", "HEAD"),
                         "master\n")
        self.assertFalse(os.path.exists(os.path.join(
            self.root, ".git", "export-public-index")))

    def test_the_next_export_stacks_and_an_unchanged_one_does_not(self):
        first = self.export()
        self.assertEqual(self.export(), first)
        self.assertIn("unchanged", self.lines[-1])
        # a private file changing makes no public commit either
        self.put(PLAN, "more\n")
        self.git("commit", "-q", "-am", "notes")
        self.assertEqual(self.export(), first)
        self.put("content/a.lua", "-- a2\n")
        self.git("commit", "-q", "-am", "a2")
        second = self.export(message="Release v1.0.0")
        self.assertEqual(self.git("rev-parse", second + "^").strip(), first)
        self.assertEqual(self.git("log", "-1", "--format=%s", second),
                         "Release v1.0.0\n")

    def test_a_tag_as_the_source(self):
        self.git("tag", "-a", "v1.0.0", "-m", "t")
        self.put("content/a.lua", "-- after\n")
        self.git("commit", "-q", "-am", "after")
        new = self.export(source="refs/tags/v1.0.0")
        self.assertEqual(self.git("show", new + ":content/a.lua"), "-- a\n")

    def test_a_missing_path_stops_without_a_commit(self):
        with self.assertRaisesRegex(export_public.ExportError,
                                    "LICENSE is not in"):
            self.export(paths=PATHS + ("LICENSE",))
        self.assertEqual(self.git("branch", "--list", "public"), "")

    def test_private_text_stops_with_every_hit(self):
        self.put("content/a.lua", "-- " + HOME + "\n-- ok\n-- see " + PLAN
                 + "\n")
        self.put("README.md", "by " + "yama" + "moto\n")
        self.git("commit", "-q", "-am", "leak")
        with self.assertRaises(export_public.ExportError) as e:
            self.export()
        msg = str(e.exception)
        self.assertIn("content/a.lua:1: a home path", msg)
        self.assertIn("content/a.lua:3: a reference to the design notes",
                      msg)
        self.assertIn("README.md:1: the login name", msg)
        self.assertEqual(self.git("branch", "--list", "public"), "")

    def test_scan_patterns(self):
        hit = lambda t: [w for _, w, _ in export_public.scan(t)]
        self.assertEqual(hit("/" + "home/a/b"), ["a home path"])
        self.assertEqual(hit("~/x and ./" + "home/y"), [])
        self.assertEqual(hit("5130" + "5447"), ["the Steam account number"])
        self.assertEqual(hit("me@" + "mail.example.jp"), ["a mail address"])
        self.assertEqual(hit("test@example.com git@github.com:o/r.git"), [])
        for role in ("mod-" + "keeper", "aom" + "-ops", "aom" + "-scene",
                     "aom" + "-ui", "tf3" + "-kb", "\u7d71" + "\u62ec"):
            self.assertEqual(hit("asked " + role), ["a work role's name"],
                             role)
        self.assertEqual(hit("(D-2026" + "1117-45)"),
                         ["a decision or record number"])
        self.assertEqual(hit("Town Zoning, remote_probe, Z-e9"), [])
        notes = "a reference to the design notes"
        for ref in ("as in pla" + "n 4", "Goa" + "l 5 adds",
                    "see sectio" + "n 11.3", "\u8a2d\u8a08\u306e\u8a18" +
                    "\u9332 Y"):
            self.assertEqual(hit(ref), [notes], ref)
        for ref in ("tf3_researc" + "h/x", "tf3ctl_usag" + "e.md",
                    "\u30ca\u30ec\u30c3" + "\u30b8"):
            self.assertEqual(hit(ref), ["a reference to the private notes"],
                             ref)
        self.assertEqual(hit("asked bh" + "p"), ["a work role's name"])
        # words that only look alike stay public
        self.assertEqual(hit("the plan, a goal, section 4, a bhpx, "
                             "planner 4, \u8a2d\u8a08\u306e\u6587\u66f8"), [])

    def test_the_tool_does_not_match_itself(self):
        with open(os.path.join(REPO, "tools", "export_public.py"),
                  encoding="utf-8") as f:
            self.assertEqual(export_public.scan(f.read()), [])

    def test_check_tree_reads_the_disk_and_skips_ignored_files(self):
        self.assertEqual(export_public.check_tree(self.root, PATHS), [])
        self.put("content/new.lua", "-- " + HOME + "\n")
        self.put(".gitignore", "content/junk.lua\n")
        self.put("content/junk.lua", "-- " + HOME + "\n")
        self.assertEqual(export_public.check_tree(self.root, PATHS),
                         ["content/new.lua:1: a home path (" + HOME_HIT + ")"])

    def test_check_tree_without_git_walks_the_folders(self):
        bare = os.path.join(self.tmp.name, "plain")
        write(os.path.join(bare, "content", "x.lua"), "-- " + HOME + "\n")
        self.assertEqual(export_public.check_tree(bare, ("content", "nope")),
                         ["content/x.lua:1: a home path (" + HOME_HIT + ")"])


@unittest.skipUnless(os.path.exists(os.path.join(REPO, ".git")),
                     "needs a git checkout")
class RepositoryTest(unittest.TestCase):
    def test_this_repository_has_every_public_path_and_no_private_text(self):
        names = export_public.tree_files(REPO)
        for p in export_public.PUBLIC_PATHS:
            self.assertTrue(any(n == p or n.startswith(p + "/")
                                for n in names), p)
        self.assertEqual(export_public.check_tree(REPO), [])
        # the design notes and the internal change notes stay private
        self.assertNotIn(PLAN, names)
        self.assertNotIn("docs/history.md", names)


if __name__ == "__main__":
    unittest.main()
