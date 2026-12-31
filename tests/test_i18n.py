"""Every language of strings.json against English, its font and the windows'
widths: python3 -m unittest discover -s tests

Each of the game's 13 languages has en's keys and placeholders, uses only
glyphs its font has (the game draws a missing one as "?"), and fits: the
buttons' words on one line, the hint in no more lines than the tallest one
of en and ja, the tooltips' lines in the width past which they run off. The
widths are the fonts' advance widths (tests/fixtures/font_tables.json,
made by tools/font_tables.py) and the sizes layer.css.lua gives, read by
loading it, so a change there is checked too.

    python3 tests/test_i18n.py --report   the room left, language by language
"""
import json
import os
import re
import subprocess
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import font_tables  # noqa: E402

# the game's languages (base/strings/<code>), in strings.json's order
LANGS = ["en", "ja", "de", "es", "fr", "it", "ko", "nl", "pl", "pt_BR", "ru",
         "zh_CN", "zh_TW"]
# drawn with a Noto Sans CJK font and wrapped inside a word: their hints and
# longer reasons break where "\n" stands
CJK = ("ja", "ko", "zh_CN", "zh_TW")
# the languages added to en and ja, whose texts are kept as they were
ADDED = [x for x in LANGS if x not in ("en", "ja")]
NAMES = ("Easy Zoning", "Town Zoning", "Smart Zoning")
USES = ("EZ_USE_R", "EZ_USE_C", "EZ_USE_I", "EZ_USE_N")
HINTS = ("EZ_HINT_IDLE", "EZ_HINT_PICK", "EZ_HINT_SIZE", "EZ_HINT_RECT",
         "EZ_HINT_POLY", "EZ_HINT_EDIT")
TIPS = ("EZ_SNAP", "EZ_SNAP_ONLY_POINTS", "EZ_CLEAR", "EZ_CLEAR_ONLY_N",
        "EZ_TITLE", "EZ_REPLACE_TIP", "EZ_TIP_ROTATE", "EZ_TIP_SWAP")
# font_scaling.css.lua: font-scale-body and -annotation, by the text size
BODY = {"small": 14, "medium": 17, "large": 19}
ANNOTATION = {"small": 12, "medium": 15, "large": 17}
# vanilla's button padding on both sides; a row's gap; the icon in a button
PAD, GAP, ICON = 2 * 8, 4, 24
# in a use's button beside the word: the swatch 4, its margin 6, the gap
SWATCH = 4 + 6 + GAP
# a tooltip does not wrap and runs off past this (its font is the body's size)
TIP_MAX = 800
# the tallest hint of en and ja, and the reasons' and state lines' bound
HINT_LINES, STATE_LINES = 4, 3
# values as long as they come, for the placeholders
LONG = {"town": "Bad Kleinkirchheim", "n": "9999", "k": "999", "r": "2000",
        "id": "9999", "mod": "Smart Zoning", "a": "Town Zoning",
        "b": "Smart Zoning", "key": "W" * 24, "rotate": "Ctrl",
        "swap": "Shift"}

CSS_LUA = """
local env = setmetatable({}, { __index = _G })
env.require = function() return { makeAdder = function() return function(sel, st)
	for _, k in ipairs({ "size", "minSize" }) do
		if st[k] then print(sel .. "\\t" .. k .. "\\t" .. st[k][1]) end
	end
end end } end
local f = assert(loadfile("content/gui/easy_zoning/layer.css.lua"))
setfenv(f, env)()
env.data()
"""


def load_strings():
    with open(os.path.join(ROOT, "strings.json"), encoding="utf-8") as f:
        return json.load(f)


def load_fonts():
    with open(font_tables.OUT, encoding="utf-8") as f:
        return json.load(f)


def placeholders(text):
    return sorted(re.findall(r"\{(\w+)\}", text))


def fill(text):
    """text with LONG's values, as controller.fill does it."""
    return re.sub(r"\{(\w+)\}", lambda m: LONG.get(m.group(1), m.group(0)),
                  text.replace("{mods}", "Town Zoning, Smart Zoning"))


class Measure:
    """Text widths in a language's font, and layer.css.lua's sizes."""

    def __init__(self):
        t = load_fonts()
        self.widths = {
            lang: t["widths"]["lato" if fam == "lato" else "noto_cjk_jp"]
            for lang, fam in t["languages"].items()}
        out = subprocess.run(["luajit", "-e", CSS_LUA], cwd=ROOT, check=True,
                             capture_output=True, text=True).stdout
        self.css = {}
        for line in out.splitlines():
            sel, key, width = line.split("\t")
            self.css[(sel, key)] = float(width)

    def size(self, font, sel, key="size"):
        """The rule's width at a text size: the plain rule at small."""
        return self.css[("" if font == "small" else "!font-%s " % font)
                        + sel, key]

    def width(self, lang, text, px):
        """text's advance width; a character without one counts 1 em."""
        w = self.widths[lang]
        return sum(w.get(str(ord(c)), 1000) for c in text) * px / 1000

    def lines(self, lang, text, px, room):
        """How many lines text takes in room, broken at "\\n" and blanks (a
        no-break space is none), inside a word only when it is too long."""
        n = 0
        for part in text.split("\n"):
            n += 1
            line = ""
            for word in part.split(" "):
                longer = line + " " + word if line else word
                if self.width(lang, longer, px) <= room:
                    line = longer
                    continue
                if line:
                    n += 1
                line = word
                while self.width(lang, line, px) > room and len(line) > 1:
                    cut = len(line) - 1
                    while cut > 1 and self.width(lang, line[:cut], px) > room:
                        cut -= 1
                    line = line[cut:]
                    n += 1
        return n

    def use_room(self, font):
        """The room for a use's word. At small the four share the row, less
        than their minSize, and the word takes some of the padding: there
        en's Commercial is the measure, seen whole in the game."""
        if font == "small":
            return self.width("en", "Commercial", BODY[font])
        return self.size(font, "ToggleButtonGroup!hummer-easy-zoning-uses "
                         "ToggleButton", "minSize") - SWATCH

    def inner(self, font):
        """The width inside the legend's padding: the Auto button's."""
        return self.size(font, "Button!hummer-easy-zoning-auto", "minSize")

    def shapes(self, s, lang, font):
        """The width of the two shapes' buttons."""
        least = self.css["ToggleButtonGroup!hummer-easy-zoning-shapes "
                         "ToggleButton", "minSize"]
        return sum(max(least, self.width(lang, s[lang][k], BODY[font])) + PAD
                   for k in ("EZ_SHAPE_RECT", "EZ_SHAPE_POLY"))

    def shapes_room(self, font):
        """What the snap and clear toggles, 40 wide and 4 apart, leave."""
        return self.inner(font) - 2 * (ICON + PAD + GAP)

    def hint_room(self, font):
        # its text's padding, 4 + 4, taken as inside the size (not measured)
        return self.size(font, "R::Component!hummer-easy-zoning-legend "
                         "R::Component!info-hint-comp "
                         "TextView!info-hint-text!icon") - 8


class StructureTest(unittest.TestCase):
    def setUp(self):
        self.s = load_strings()

    def test_the_games_thirteen_languages(self):
        self.assertEqual(list(self.s), LANGS)
        self.assertEqual(sorted(LANGS), sorted(load_fonts()["languages"]))

    def test_every_language_has_ens_keys_and_placeholders(self):
        en = self.s["en"]
        for lang in LANGS:
            self.assertEqual(list(self.s[lang]), list(en), lang)
            for key, value in self.s[lang].items():
                self.assertTrue(value.strip(), "%s: %s empty" % (lang, key))
                self.assertEqual(value, value.strip(), (lang, key))
                self.assertEqual(placeholders(value), placeholders(en[key]),
                                 (lang, key))
                self.assertEqual(value.count("{"),
                                 len(placeholders(value)), (lang, key))

    def test_the_mods_names_are_not_translated(self):
        for lang in LANGS:
            for key, value in self.s["en"].items():
                for name in NAMES:
                    self.assertEqual(name in value,
                                     name in self.s[lang][key], (lang, key))

    def test_nothing_is_left_in_english(self):
        # a word may be the same in two languages; a sentence is not
        for lang in LANGS[1:]:
            for key, value in self.s["en"].items():
                if " " in value and key not in ("EZ_TITLE", "EZ_MIG_TITLE",
                                                "EZ_ZONE_TITLE"):
                    self.assertNotEqual(self.s[lang][key], value, (lang, key))

    def test_the_no_building_tooltip_names_its_button(self):
        for lang in LANGS:
            self.assertIn(self.s[lang]["EZ_USE_N"],
                          self.s[lang]["EZ_CLEAR_ONLY_N"], lang)


class GlyphTest(unittest.TestCase):
    def setUp(self):
        self.t = load_fonts()

    def missing(self, lang, text):
        t = self.t
        runs = t["charsets"][t["charset_of"][t["languages"][lang]]]
        return sorted({c for c in text if c != "\n" and not any(
            a <= ord(c) <= b for a, b in runs)})

    def test_every_character_is_in_the_languages_font(self):
        s = load_strings()
        for lang in LANGS:
            for key, value in s[lang].items():
                self.assertEqual(self.missing(lang, value), [], (lang, key))

    def test_a_missing_glyph_is_found(self):
        # Lato has no non-breaking hyphen, no hangul and no kana
        self.assertEqual(self.missing("de", "a\u2011\ud55c"),
                         ["\u2011", "\ud55c"])
        self.assertEqual(self.missing("ru", "\u3042\u0416"), ["\u3042"])
        self.assertEqual(self.missing("ko", "\ud55c a"), [])

    @unittest.skipUnless(os.path.exists(font_tables.LOCALE_ZIP),
                         "the game is not installed")
    def test_the_table_is_the_installed_games(self):
        self.assertEqual(font_tables.build(font_tables.LOCALE_ZIP), self.t,
                         "run python3 tools/font_tables.py")


class WidthTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = load_strings()
        cls.m = Measure()

    def each(self):
        for lang in LANGS:
            for font in BODY:
                yield lang, font, BODY[font]

    def fits(self, width, room, what):
        self.assertLessEqual(width, room + 0.01, what)

    def test_the_four_uses_words(self):
        for lang, font, px in self.each():
            for key in USES:
                self.fits(self.m.width(lang, self.s[lang][key], px),
                          self.m.use_room(font), (lang, font, key))

    def test_the_auto_button(self):
        for lang, font, px in self.each():
            for key in ("EZ_ADD_AUTO", "EZ_AUTO_CANCEL"):
                self.fits(ICON + GAP + PAD
                          + self.m.width(lang, self.s[lang][key], px),
                          self.m.inner(font), (lang, font, key))

    def test_the_shapes_beside_the_two_toggles(self):
        for lang, font, _ in self.each():
            self.fits(self.m.shapes(self.s, lang, font),
                      self.m.shapes_room(font), (lang, font))

    def test_the_lines_that_do_not_wrap(self):
        for lang, font, px in self.each():
            for key in ("EZ_ADD", "EZ_SIZE"):
                self.fits(self.m.width(lang, fill(self.s[lang][key]), px),
                          self.m.inner(font), (lang, font, key))

    def test_the_zone_window(self):
        # 420 wide at every text size: a no-building zone's type beside its
        # picture, and Remove with its trash bin (the pictures' size is not
        # measured: 64 is a guess on the large side); the others' three type
        # buttons in one row, by their words: the minSize gives way where the
        # row is short, as the panel's four do at small (use_room)
        room = self.m.inner("small")
        for lang, font, px in self.each():
            row = sum(PAD + SWATCH + self.m.width(lang, self.s[lang][key], px)
                      for key in USES[:3])
            self.fits(row + 2 * GAP, room, (lang, font, "types"))
            for key in ("EZ_USE_N", "EZ_REMOVE", "EZ_REPLACE"):
                self.fits(64 + GAP + PAD
                          + self.m.width(lang, self.s[lang][key], px),
                          room, (lang, font, key))
            # the answer's line: a TextView without a width of its own, so
            # each of its lines is to fit as it stands
            for key in ("EZ_REPLACED", "EZ_REPLACED_NONE",
                        "EZ_REPLACED_KEPT", "EZ_REPLACED_UNREAD"):
                for line in fill(self.s[lang][key]).split("\n"):
                    self.fits(self.m.width(lang, line, px), room,
                              (lang, font, key, line))

    def test_the_hints_height(self):
        for lang, font, px in self.each():
            for key in HINTS:
                n = self.m.lines(lang, fill(self.s[lang][key]), px,
                                 self.m.hint_room(font))
                self.assertLessEqual(n, HINT_LINES, (lang, font, key))

    def test_the_cjk_hints_and_reasons_break_only_where_told(self):
        for lang, font, px in self.each():
            if lang not in CJK or lang == "ja":  # ja: tests/run.lua
                continue
            for key, value in self.s[lang].items():
                if key in HINTS:
                    room = self.m.hint_room(font)
                    self.assertIn("\n", value, (lang, key))
                elif key.startswith("EZ_WHY_"):
                    room = self.m.inner(font)
                else:
                    continue
                for line in fill(value).split("\n"):
                    self.fits(self.m.width(lang, line, px), room,
                              (lang, font, key, line))

    def test_the_reasons_and_the_waiting_line(self):
        for lang, font, px in self.each():
            for key, value in self.s[lang].items():
                if key.startswith("EZ_WHY_"):
                    n = self.m.lines(lang, fill(value), px, self.m.inner(font))
                elif key == "EZ_WAITING":
                    n = self.m.lines(lang, fill(value), ANNOTATION[font],
                                     self.m.inner(font))
                else:
                    continue
                self.assertLessEqual(n, STATE_LINES, (lang, font, key))

    def test_the_tooltips_lines(self):
        for lang in ADDED:
            for key in TIPS:
                for line in fill(self.s[lang][key]).split("\n"):
                    self.fits(self.m.width(lang, line, BODY["large"]),
                              TIP_MAX, (lang, key, line))

    def test_the_dialogs_buttons(self):
        # side by side in the text's 400, each with its margin 4 + 4
        for lang, font, px in self.each():
            total = sum(self.m.width(lang, self.s[lang][k], px) + PAD + 8
                        for k in ("EZ_MIG_ADD", "EZ_MIG_SKIP"))
            self.fits(total, 400, (lang, font))

    def test_lines_counts(self):
        # the counting itself: blanks, "\n", a no-break space, a long word
        m = self.m
        w = m.width("en", "aaaa", 10)
        self.assertEqual(m.lines("en", "aaaa", 10, w), 1)
        self.assertEqual(m.lines("en", "aaaa aaaa", 10, w), 2)
        self.assertEqual(m.lines("en", "a\na", 10, w), 2)
        self.assertEqual(m.lines("en", "aa\u00a0aa", 10, w), 2)
        self.assertEqual(m.lines("en", "a" * 12, 10, w), 3)


def report():
    s, m = load_strings(), Measure()
    for lang in LANGS:
        row = []
        for font, px in BODY.items():
            key = max(USES, key=lambda k: m.width(lang, s[lang][k], px))
            hint = max(HINTS, key=lambda k: m.lines(lang, s[lang][k], px,
                                                    m.hint_room(font)))
            row.append("%s: use %+.1f (%s) shapes %+.0f hint %d (%s)" % (
                font, m.use_room(font) - m.width(lang, s[lang][key], px),
                s[lang][key], m.shapes_room(font) - m.shapes(s, lang, font),
                m.lines(lang, s[lang][hint], px, m.hint_room(font)), hint))
        print("%-6s%s" % (lang, "\n      ".join(row)))


if __name__ == "__main__":
    if "--report" in sys.argv:
        report()
    else:
        unittest.main()
