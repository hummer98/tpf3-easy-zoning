"""Tests for strings.json and the mod.io texts:
python3 -m unittest discover -s tests

tests/run.lua checks the keys the Lua code asks for and tests/test_i18n.py
the languages; these check what the files agree on and what the published
pages must say."""
import importlib.util
import json
import os
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LANGS = ["en", "ja", "de", "es", "fr", "it", "ko", "nl", "pl", "pt_BR", "ru",
         "zh_CN", "zh_TW"]
NAME = "Easy Zoning"


def load_json(*parts):
    with open(os.path.join(ROOT, *parts), encoding="utf-8") as f:
        return json.load(f)


def read(*parts):
    with open(os.path.join(ROOT, *parts), encoding="utf-8") as f:
        return f.read()


class StringsTest(unittest.TestCase):
    def test_every_language_has_the_same_non_empty_keys(self):
        s = load_json("strings.json")
        self.assertEqual(list(s), LANGS)
        for lang in LANGS:
            self.assertEqual(sorted(s[lang]), sorted(s["en"]), lang)
            for key, value in s[lang].items():
                self.assertIsInstance(value, str, "%s: %s" % (lang, key))
                self.assertTrue(value.strip(), "%s: %s empty" % (lang, key))

    def test_japanese_ui_text_uses_the_written_verbs(self):
        # UI text says 追加 and 設置, not the spoken 足す and 置く; 配置 is a
        # written word that only looks like 置か, and 置き換える is a word of
        # its own, the button's name
        s, info = load_json("strings.json"), load_json("_metadata",
                                                       "modinfo.json")
        text = ("".join(s["ja"].values()) + info["description"]
                + info["summary"]).replace("配置", "")
        text = text.replace("置き換え", "")
        for w in ("足す", "足し", "足さ", "置く", "置き", "置か", "置い",
                  "既定"):
            self.assertNotIn(w, text)


class ModInfoTest(unittest.TestCase):
    def setUp(self):
        self.info = load_json("_metadata", "modinfo.json")
        self.page = read("docs", "modio_description.md")

    def test_name_and_authors(self):
        # the mod.io name is English only
        self.assertEqual(self.info["name"], NAME)
        self.assertEqual(self.info["authors"], [{"name": "hummer",
                                                 "role": "CREATOR"}])

    def test_mod_io_limits(self):
        # mod.io refuses a name over 50 characters and a summary over 250
        self.assertLessEqual(len(self.info["name"]), 50)
        self.assertLessEqual(len(self.info["summary"]), 250)

    def test_both_languages_and_the_mid_game_note(self):
        en, ja = self.info["description"].split("\n\n[日本語]\n")
        self.assertTrue(en.startswith("[English]\n"), en)
        self.assertIn("You can add this mod to a game already in progress.", en)
        self.assertIn("遊んでいる途中のゲームにも導入できます。", ja)

    def test_the_page_carries_the_summary_and_the_mid_game_note(self):
        self.assertIn("**Summary:** %s\n" % self.info["summary"], self.page)
        self.assertIn("## English: %s\n" % NAME, self.page)
        self.assertIn("## 日本語: %s\n" % NAME, self.page)
        self.assertIn("**Can I add it to a game I am already playing?** Yes.",
                      self.page)
        self.assertIn("**遊んでいる途中のゲームに入れられますか？** "
                      "入れられます。", self.page)

    def test_the_pages_say_which_texts_are_machine_translated(self):
        for text in (self.page, read("README.md")):
            self.assertIn("all but English and Japanese are machine "
                          "translations", " ".join(text.split()))
            self.assertIn("英語と日本語のほかは機械の訳です", text)

    def test_paused_time_is_the_first_faq_in_both_languages(self):
        # the most likely misreading: nothing is removed while paused
        for heading, words in (("### FAQ\n", ("paused", "time")),
                               ("### よくある質問\n", ("一時停止", "時間"))):
            self.assertIn(heading, self.page)
            first = self.page.split(heading, 1)[1].lstrip("\n").split(
                "\n\n**", 1)[0]
            for w in words:
                self.assertIn(w, first, heading)

    def test_release_title_is_the_mod_name(self):
        # the GitHub release and the tag message carry the mod's name
        spec = importlib.util.spec_from_file_location(
            "ez_release_title", os.path.join(ROOT, "tools", "release.py"))
        release = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(release)
        self.assertEqual(release.TITLE, self.info["name"])


if __name__ == "__main__":
    unittest.main()
