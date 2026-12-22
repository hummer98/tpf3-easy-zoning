"""Tests for tools/package.py: python3 -m unittest discover -s tests"""
import json
import os
import sys
import tempfile
import unittest
import zipfile
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                "..", "tools"))
import package  # noqa: E402


def write(path, text=""):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


class PackageTest(unittest.TestCase):
    # README, LICENSE, docs/, tests/ and tools/ stay in the repository; the
    # game's validation rejects LICENSE (no allowed extension), so pin what
    # the zip may contain
    def test_release_holds_only_the_mod_files(self):
        names = [name for _, name in package.files_to_pack()]
        want = ["mod.json", "strings.json", "_metadata/modinfo.json",
                "content/easy_zoning/game.lua",
                "content/game_mechanics/easy_zoning/zoning.gs.lua",
                "content/gui/easy_zoning/controller.lua",
                "content/gui/easy_zoning/layer_button.res.lua",
                "content/infrastructure/edge_addons/"
                "easy_zoning_blocker.edge.lua",
                "content/infrastructure/edge_addons/easy_zoning_blocker.mdl",
                "content/remote_probe_ext.lua"]
        # the cover is shot in game after the code is ready; until then
        # check() refuses to build (test_missing_cover_stops_...), so a
        # release can never go out without it
        if os.path.isfile(os.path.join(package.ROOT, "_metadata", "0.png")):
            want.append("_metadata/0.png")
        for name in want:
            self.assertIn(name, names)
        for name in names:
            self.assertTrue(name in ("mod.json", "strings.json")
                            or name.startswith(("content/", "_metadata/")),
                            name)

    def test_cover_and_metadata_are_packed_backups_are_not(self):
        with tempfile.TemporaryDirectory() as root:
            for rel in ("mod.json", "strings.json", "content/a.lua",
                        "content/a.lua~", "content/.b.swp",
                        "_metadata/modinfo.json", "_metadata/0.png",
                        "docs/x.md", "LICENSE", "README.md", "CHANGELOG.md",
                        "VERSION"):
                write(os.path.join(root, rel))
            with mock.patch.object(package, "ROOT", root):
                names = sorted(name for _, name in package.files_to_pack())
        self.assertEqual(names, ["_metadata/0.png", "_metadata/modinfo.json",
                                 "content/a.lua", "mod.json", "strings.json"])

    def test_build_writes_the_packed_files_at_the_zip_root(self):
        # tools/release.py builds dist/<modId>-vX.Y.Z.zip through build()
        with tempfile.TemporaryDirectory() as root:
            for rel in ("mod.json", "strings.json", "content/a.lua",
                        "_metadata/0.png", "CHANGELOG.md", "VERSION"):
                write(os.path.join(root, rel), rel)
            out = os.path.join(root, "dist", "m-v1.0.0.zip")
            os.makedirs(os.path.dirname(out))
            names = package.build(root, out)
            with zipfile.ZipFile(out) as z:
                self.assertEqual(sorted(z.namelist()), sorted(names))
                self.assertEqual(z.read("content/a.lua"), b"content/a.lua")
            self.assertEqual(sorted(names), ["_metadata/0.png",
                                             "content/a.lua", "mod.json",
                                             "strings.json"])
            self.assertEqual(sorted(os.listdir(os.path.dirname(out))),
                             ["m-v1.0.0.zip"], "no .part left behind")

    def test_check_reports_failures_as_an_error_not_an_exit(self):
        # tools/release.py puts its files back on a PreflightError
        with tempfile.TemporaryDirectory() as root:
            write(os.path.join(root, "mod.json"), "{")
            with self.assertRaisesRegex(package.PreflightError, "mod.json"):
                package.check(root)

    def test_missing_cover_stops_before_the_tests_run(self):
        # the in-game uploader refuses a mod without a cover
        with tempfile.TemporaryDirectory() as root:
            for rel in ("mod.json", "strings.json", "_metadata/modinfo.json"):
                write(os.path.join(root, rel), "{}")
            with mock.patch.object(package, "ROOT", root), \
                    mock.patch.object(package.subprocess, "run") as run:
                with self.assertRaises(SystemExit) as cm:
                    package.preflight()
            run.assert_not_called()
        self.assertIn("0.png", str(cm.exception.code))

    def test_allow_no_cover_warns_and_runs_both_lua_suites(self):
        # a zip before the cover is shot is only for looking at; the release
        # tool never passes allow_no_cover
        with tempfile.TemporaryDirectory() as root:
            for rel in ("mod.json", "strings.json"):
                write(os.path.join(root, rel), "{}")
            write(os.path.join(root, "_metadata", "modinfo.json"),
                  '{"name": "n", "summary": "s"}')
            ok = mock.Mock(returncode=0, stdout="all passed\n",
                           stderr="Ran 3 tests\n")
            with mock.patch.object(package.subprocess, "run",
                                   return_value=ok) as run, \
                    mock.patch.object(package.export_public, "check_tree",
                                      return_value=[]):
                lines = package.check(root, allow_no_cover=True)
                with self.assertRaisesRegex(package.PreflightError, "0.png"):
                    package.check(root)
        scripts = [c.args[0][1] for c in run.call_args_list
                   if c.args[0][0] == "luajit"]
        self.assertEqual(scripts, ["tests/run.lua", "tests/run_game.lua"])
        self.assertTrue(any("0.png missing" in l for l in lines), lines)

    def test_private_text_stops_check_before_the_tests_run(self):
        with tempfile.TemporaryDirectory() as root:
            for rel in ("mod.json", "strings.json"):
                write(os.path.join(root, rel), "{}")
            write(os.path.join(root, "_metadata", "modinfo.json"),
                  '{"name": "n", "summary": "s"}')
            write(os.path.join(root, "_metadata", "0.png"), "png")
            # put together, so this public file does not hold the path
            write(os.path.join(root, "content", "a.lua"),
                  "-- /var/" + "home/someone\n")
            real = package.subprocess.run

            def run(cmd, *a, **kw):
                if cmd[0] == "git":  # no checkout here: the walk is used
                    return real(cmd, *a, **kw)
                raise AssertionError("ran %s" % cmd)
            with mock.patch.object(package.subprocess, "run", run):
                with self.assertRaisesRegex(package.PreflightError,
                                            "content/a.lua:1: a home path"):
                    package.check(root)

    # mod.io refused the 58-character name with code 13009 (2026-11-22)
    def modinfo(self, **fields):
        info = {"name": "Mod", "summary": "Summary"}
        info.update(fields)
        return {k: v for k, v in info.items() if v is not None}

    def test_modinfo_name_of_50_characters_passes_51_fails(self):
        package.check_modinfo(self.modinfo(name="a" * 50))
        with self.assertRaisesRegex(package.PreflightError,
                                    r"name is 51 characters.*at most 50"):
            package.check_modinfo(self.modinfo(name="a" * 51))

    def test_modinfo_name_counts_characters_not_bytes(self):
        name = "降" * 50
        self.assertGreater(len(name.encode("utf-8")), 50)
        package.check_modinfo(self.modinfo(name=name))

    def test_modinfo_summary_of_250_characters_passes_251_fails(self):
        package.check_modinfo(self.modinfo(summary="a" * 250))
        with self.assertRaisesRegex(package.PreflightError,
                                    r"summary is 251 characters.*at most 250"):
            package.check_modinfo(self.modinfo(summary="a" * 251))

    def test_modinfo_name_and_summary_must_be_non_empty_strings(self):
        for fields in ({"name": None}, {"name": 5}, {"name": ""},
                       {"summary": None}, {"summary": ["x"]}):
            with self.assertRaisesRegex(package.PreflightError,
                                        "must be a non-empty string"):
                package.check_modinfo(self.modinfo(**fields))
        with self.assertRaises(package.PreflightError):
            package.check_modinfo([])

    def test_long_name_stops_check_before_the_tests_run(self):
        with tempfile.TemporaryDirectory() as root:
            for rel in ("mod.json", "strings.json", "_metadata/0.png"):
                write(os.path.join(root, rel), "{}")
            write(os.path.join(root, "_metadata", "modinfo.json"),
                  '{"name": "%s", "summary": "s"}' % ("a" * 58))
            with mock.patch.object(package.subprocess, "run") as run:
                with self.assertRaisesRegex(package.PreflightError,
                                            "name is 58"):
                    package.check(root)
            run.assert_not_called()

    def test_repo_modinfo_is_within_the_limits(self):
        with open(os.path.join(package.ROOT, "_metadata", "modinfo.json"),
                  encoding="utf-8") as f:
            package.check_modinfo(json.load(f))


if __name__ == "__main__":
    unittest.main()
