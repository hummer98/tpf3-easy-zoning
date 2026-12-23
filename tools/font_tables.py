#!/usr/bin/env python3
"""Make tests/fixtures/font_tables.json from the game's fonts.

    python3 tools/font_tables.py [path/to/locale.zip]

The mod's text may use only glyphs its language's font has: the game draws
a missing glyph as "?" and does not fall back to another font. The font of
each language is the "regular" face of its locale/<code>.lang.lua (Lato for
the Latin-script languages and Russian, a Noto Sans CJK font for Japanese,
Korean and Chinese). The table keeps, per font family, the code points
every face of it has (the UI draws Regular, Medium and Bold), and the
advance widths tests/test_i18n.py measures the texts with: Lato Regular's
letters, and Noto Sans CJK Regular's, which are wider (its ideographs, kana
and hangul are at most 1 em and are left out). The fonts themselves are not kept in the
repository (licence and size); only this small table is.

No third-party module: the cmap, hmtx, hhea and head tables are read with
struct (TrueType and CFF-flavoured OpenType share them).
"""
import json
import os
import re
import struct
import sys
import zipfile

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
OUT = os.path.join(ROOT, "tests", "fixtures", "font_tables.json")
LOCALE_ZIP = os.path.expanduser(
    "~/.local/share/Steam/steamapps/common/Transport Fever 3/base/content/"
    "locale.zip")

# The ranges whose widths are kept: ASCII, Latin-1, Latin Extended-A,
# Cyrillic, the dashes and quotation marks, the ellipsis
WIDTH_RANGES = ((0x0020, 0x007E), (0x00A0, 0x017F), (0x0400, 0x04FF),
                (0x2013, 0x201E), (0x2026, 0x2026))
# the face each family's widths are read from (the four Noto Sans CJK fonts
# have the same Latin letters)
WIDTH_FACE = {"lato": "Lato-Regular.ttf",
              "noto_cjk_jp": "NotoSansCJKjp-Regular.otf"}


def tables(data):
    """The table directory of an sfnt: tag -> (offset, length)."""
    num = struct.unpack(">H", data[4:6])[0]
    out = {}
    for i in range(num):
        tag, _, off, length = struct.unpack(">4sIII", data[12 + 16 * i:28 + 16 * i])
        out[tag.decode("latin-1")] = (off, length)
    return out


def cmap(data, tabs):
    """code point -> glyph id, from the best Unicode subtable."""
    base = tabs["cmap"][0]
    num = struct.unpack(">H", data[base + 2:base + 4])[0]
    subs = {}
    for i in range(num):
        pid, eid, off = struct.unpack(">HHI", data[base + 4 + 8 * i:base + 12 + 8 * i])
        subs[(pid, eid)] = base + off
    for key in ((3, 10), (0, 4), (0, 6), (3, 1), (0, 3)):
        if key in subs:
            return read_subtable(data, subs[key])
    raise ValueError("no Unicode cmap")


def read_subtable(data, at):
    fmt = struct.unpack(">H", data[at:at + 2])[0]
    out = {}
    if fmt == 4:
        segx2 = struct.unpack(">H", data[at + 6:at + 8])[0]
        n = segx2 // 2
        ends = struct.unpack(">%dH" % n, data[at + 14:at + 14 + segx2])
        starts = struct.unpack(">%dH" % n, data[at + 16 + segx2:at + 16 + 2 * segx2])
        deltas = struct.unpack(">%dh" % n, data[at + 16 + 2 * segx2:at + 16 + 3 * segx2])
        ro_at = at + 16 + 3 * segx2
        ros = struct.unpack(">%dH" % n, data[ro_at:ro_at + segx2])
        for i in range(n):
            for c in range(starts[i], ends[i] + 1):
                if c == 0xFFFF:
                    continue
                if ros[i] == 0:
                    g = (c + deltas[i]) & 0xFFFF
                else:
                    p = ro_at + 2 * i + ros[i] + 2 * (c - starts[i])
                    g = struct.unpack(">H", data[p:p + 2])[0]
                    if g:
                        g = (g + deltas[i]) & 0xFFFF
                if g:
                    out[c] = g
    elif fmt == 12:
        n = struct.unpack(">I", data[at + 12:at + 16])[0]
        for i in range(n):
            s, e, g = struct.unpack(">III", data[at + 16 + 12 * i:at + 28 + 12 * i])
            for c in range(s, e + 1):
                if g + c - s:
                    out[c] = g + c - s
    else:
        raise ValueError("cmap format %d" % fmt)
    return out


def advances(data, tabs):
    """glyph id -> advance width, and unitsPerEm."""
    upem = struct.unpack(">H", data[tabs["head"][0] + 18:tabs["head"][0] + 20])[0]
    nh = struct.unpack(">H", data[tabs["hhea"][0] + 34:tabs["hhea"][0] + 36])[0]
    at = tabs["hmtx"][0]
    adv = [struct.unpack(">H", data[at + 4 * i:at + 4 * i + 2])[0] for i in range(nh)]
    return adv, upem


def ranges(cps):
    """Sorted code points as [first, last] runs."""
    out = []
    for c in sorted(cps):
        if out and out[-1][1] == c - 1:
            out[-1][1] = c
        else:
            out.append([c, c])
    return out


def lang_fonts(z):
    """language code -> the file of its regular face (locale/...)."""
    out = {}
    for name in z.namelist():
        m = re.match(r"locale/([A-Za-z_]+)\.lang\.lua$", name)
        if not m:
            continue
        src = z.read(name).decode("utf-8")
        fm = re.search(r"fontMap\s*=\s*\{(.*?)\}", src, re.S)
        reg = re.search(r'regular\s*=\s*"([^"]+)"', fm.group(1))
        out[m.group(1)] = "locale/" + reg.group(1)
    return out


def family(path):
    """Lato2OFL/Lato-Regular.ttf -> lato, Noto/NotoSansCJKkr-Bold.otf ->
    noto_cjk_kr"""
    base = os.path.basename(path)
    m = re.match(r"NotoSansCJK([a-z]+)-", base)
    if m:
        return "noto_cjk_" + m.group(1)
    if base.startswith("Lato-"):
        return "lato"
    raise ValueError(path)


def build(zip_path):
    with zipfile.ZipFile(zip_path) as z:
        langs = lang_fonts(z)
        fams = sorted({family(p) for p in langs.values()})
        faces = {}
        for name in z.namelist():
            if not name.endswith((".ttf", ".otf")):
                continue
            base = os.path.basename(name)
            if not re.match(r"(Lato|NotoSansCJK[a-z]+)-(Regular|Medium|Bold)\.", base):
                continue
            faces.setdefault(family(name), []).append(name)
        charsets, widths = {}, {}
        for fam in fams:
            common = None
            for name in sorted(faces[fam]):
                data = z.read(name)
                tabs = tables(data)
                cm = cmap(data, tabs)
                common = set(cm) if common is None else common & set(cm)
                if fam in WIDTH_FACE and name.endswith(WIDTH_FACE[fam]):
                    adv, upem = advances(data, tabs)
                    w = widths[fam] = {}
                    for lo, hi in WIDTH_RANGES:
                        for c in range(lo, hi + 1):
                            if c in cm:
                                g = cm[c]
                                a = adv[g] if g < len(adv) else adv[-1]
                                w[str(c)] = a * 1000 // upem
            charsets[fam] = ranges(common)
    # families with the same code points share one list (the four Noto
    # Sans CJK fonts have one charset): charset_of names it
    unique, charset_of = {}, {}
    for fam in fams:
        key = next((k for k, v in unique.items() if v == charsets[fam]), fam)
        unique[key] = charsets[fam]
        charset_of[fam] = key
    return {
        "about": "made by tools/font_tables.py from the game's locale.zip; "
                 "charsets: code points every Regular, Medium and Bold face "
                 "of the family has (charset_of: family -> its list); "
                 "widths: a Regular face's advance widths in 1/1000 em",
        "languages": {k: family(v) for k, v in sorted(langs.items())},
        "charset_of": charset_of,
        "charsets": unique,
        "widths": widths,
    }


def main(argv):
    zip_path = argv[1] if len(argv) > 1 else LOCALE_ZIP
    out = build(zip_path)
    with open(OUT, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=True, separators=(",", ":"), sort_keys=True)
        f.write("\n")
    print("wrote %s: %d languages, %s" % (
        os.path.relpath(OUT, ROOT), len(out["languages"]),
        ", ".join("%s %d runs" % (k, len(v)) for k, v in sorted(out["charsets"].items()))))


if __name__ == "__main__":
    main(sys.argv)
