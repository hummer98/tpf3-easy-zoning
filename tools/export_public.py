#!/usr/bin/env python3
"""Writes the public files of a commit to the branch public, as one commit.

The development repository holds more than the public one may: the design
notes, the internal change notes (docs/history.md) and a history whose messages name
the work around the mod. The GitHub repository gets none of that. Its
master is this tool's branch public: each run takes PUBLIC_PATHS from one
commit (HEAD by default), checks them, and adds one commit on top of the
last public one, so the public history is one commit per export and
nothing from the development history.

Nothing in the working tree or the real index changes: the files are read
from the commit and written with a scratch index under .git. When the
public files are the same as in the last public commit, no commit is made
and the last one is returned.

A run stops (and writes nothing) when a listed path is missing from the
commit, or when a public file holds what must not go out: a home path, the
Steam account number, a mail address other than example.com, the user's
login name, a name of the in-house work roles, a decision number
(D-YYYYMMDD and the like) or a reference to the design notes. The patterns below are
written so they do not match themselves (yamamot[o], not the plain word):
this file is public too.

Usage (from anywhere):
  python3 tools/export_public.py [--source REV] [--message TEXT] [--check]

--check only runs the checks on the source commit and prints the files.
tools/release.py runs the export itself; see docs/release.md.
"""
import argparse
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PUBLIC_REF = "refs/heads/public"
DEFAULT_MESSAGE = "Easy Zoning: public files"
# a directory takes everything under it; anything not listed stays private
# (the design notes, docs/history.md and any new file until it is added)
PUBLIC_PATHS = (
    ".gitignore",
    "CHANGELOG.md",
    "LICENSE",
    "README.md",
    "VERSION",
    "_metadata",
    "content",
    "docs/e2e.md",
    "docs/modio_description.md",
    "docs/release.md",
    "mod.json",
    "strings.json",
    "tests",
    "tools",
)
# (pattern, what it is); a bracket in each keeps the line from matching
# itself
FORBIDDEN = (
    (re.compile(r"/var/hom[e]\b"), "a home path"),
    (re.compile(r"(?<![\w.])/hom[e]/"), "a home path"),
    (re.compile(r"5130544[7]"), "the Steam account number"),
    (re.compile(r"yamamot[o]", re.I), "the login name"),
    # git@github.com is the SSH remote of docs/release.md, not a mailbox
    (re.compile(r"(?<![\w.+-])(?!git@github\.com)[\w.+-]+@"
                r"(?!example\.(?:com|org|net)\b)[\w-]+(?:\.[\w-]+)+"),
     "a mail address"),
    (re.compile(r"\b(?:ao[m]-(?:master|text|ui|telemetry|probe|sound|design|"
                r"ops|scene|env|model|rules)|mod-kee[p]er|tf3-k[b]|"
                r"mod-idea[s]|cc-principle[s])\b"), "a work role's name"),
    (re.compile("[\u7d71][\u62ec]"), "a work role's name"),
    # D- for a decision, E- and the like for a recorded event
    (re.compile(r"\b[A-Z]-20[0-9]{6}\b"), "a decision or record number"),
    (re.compile(r"\bpla[n]\.md\b"), "a reference to the design notes"),
    # the design notes' sections and stages, which the public tree lacks
    (re.compile(r"\b(?:pla[n]|goa[l]) [0-9]", re.I),
     "a reference to the design notes"),
    (re.compile(r"\bsectio[n] [0-9]+\.[0-9]", re.I),
     "a reference to the design notes"),
    (re.compile("\u8a2d\u8a08\u306e\u8a18[\u9332]"),
     "a reference to the design notes"),
    (re.compile("\u30ca\u30ec\u30c3[\u30b8]|tf3_researc[h]|tf3ctl_usag[e]"),
     "a reference to the private notes"),
    (re.compile(r"\bbh[p]\b"), "a work role's name"),
)


class ExportError(Exception):
    pass


def git(root, *args, env=None, stdin=None):
    try:
        r = subprocess.run(["git"] + list(args), cwd=root,
                           capture_output=True, input=stdin,
                           env=env)
    except OSError as e:
        raise ExportError("cannot run git: %s" % e)
    if r.returncode != 0:
        raise ExportError("git %s: %s" % (" ".join(args[:2]),
                                          r.stderr.decode(errors="replace")
                                          .strip()))
    return r.stdout.decode()


def rev(root, name):
    """The commit name points at, or None."""
    r = subprocess.run(["git", "rev-parse", "-q", "--verify",
                        name + "^{commit}"], cwd=root, capture_output=True,
                       text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def scan(text):
    """The FORBIDDEN hits in text, as (line number, what, the match)."""
    hits = []
    for n, line in enumerate(text.splitlines(), 1):
        for pattern, what in FORBIDDEN:
            for m in pattern.finditer(line):
                hits.append((n, what, m.group(0)))
    return hits


def entries(root, commit, paths=PUBLIC_PATHS):
    """[(mode, sha, path)] of the blobs under paths in commit; raises when
    a path is missing (a renamed file would otherwise drop out quietly)."""
    for p in paths:
        r = subprocess.run(["git", "cat-file", "-e", "%s:%s" % (commit, p)],
                           cwd=root, capture_output=True)
        if r.returncode != 0:
            raise ExportError("%s is not in %s" % (p, commit[:12]))
    out = git(root, "ls-tree", "-r", "-z", "--full-tree", commit, "--",
              *paths)
    found = []
    for item in out.split("\0"):
        if not item:
            continue
        meta, path = item.split("\t", 1)
        mode, kind, sha = meta.split()
        if kind != "blob":  # a submodule has no content to publish
            raise ExportError("%s is a %s, not a file" % (path, kind))
        found.append((mode, sha, path))
    return found


def check(root, commit, paths=PUBLIC_PATHS):
    """The entries after the content checks; raises ExportError with every
    hit at once."""
    found = entries(root, commit, paths)
    problems = []
    for mode, sha, path in found:
        data = subprocess.run(["git", "cat-file", "blob", sha], cwd=root,
                              capture_output=True, check=True).stdout
        if b"\0" in data:  # a picture or a model: no text to read
            continue
        for n, what, hit in scan(data.decode("utf-8", errors="replace")):
            problems.append("%s:%d: %s (%s)" % (path, n, what, hit))
    for _, _, path in found:
        for n, what, hit in scan(path):
            problems.append("%s: %s in the path (%s)" % (path, what, hit))
    if problems:
        raise ExportError("not public:\n  " + "\n  ".join(problems))
    return found


def tree_files(root, paths=PUBLIC_PATHS):
    """The files under paths as they are on disk: git's view (tracked and
    untracked, the ignored left out) in a checkout, every file elsewhere.
    A missing path is skipped; the export itself refuses it."""
    r = subprocess.run(["git", "ls-files", "-z", "--cached", "--others",
                        "--exclude-standard", "--"] + list(paths), cwd=root,
                       capture_output=True)
    if r.returncode == 0:
        names = sorted(set(n for n in r.stdout.decode().split("\0") if n))
        return [n for n in names if os.path.isfile(os.path.join(root, n))]
    names = []
    for p in paths:
        full = os.path.join(root, p)
        if os.path.isfile(full):
            names.append(p)
        for dirpath, dirnames, filenames in os.walk(full):
            dirnames.sort()
            for f in sorted(filenames):
                names.append(os.path.relpath(os.path.join(dirpath, f), root)
                             .replace(os.sep, "/"))
    return names


def check_tree(root, paths=PUBLIC_PATHS):
    """The FORBIDDEN hits in the working tree's public files, as lines
    "path:line: what (match)"; tools/package.py runs it before a build, so
    a cut stops before its commit rather than at the export."""
    problems = []
    for name in tree_files(root, paths):
        with open(os.path.join(root, name), "rb") as f:
            data = f.read()
        if b"\0" in data:
            continue
        for n, what, hit in scan(data.decode("utf-8", errors="replace")):
            problems.append("%s:%d: %s (%s)" % (name, n, what, hit))
    return problems


def export(root=ROOT, source="HEAD", message=DEFAULT_MESSAGE, ref=PUBLIC_REF,
           paths=PUBLIC_PATHS, out=print):
    """The public commit for source: a new one on ref, or ref's own when the
    files did not change."""
    commit = rev(root, source)
    if not commit:
        raise ExportError("no commit %s" % source)
    found = check(root, commit, paths)
    index = git(root, "rev-parse", "--git-path", "export-public-index").strip()
    index = os.path.join(root, index)
    env = dict(os.environ, GIT_INDEX_FILE=index)
    try:
        git(root, "read-tree", "--empty", env=env)
        listing = "".join("%s %s\t%s\0" % e for e in found)
        git(root, "update-index", "-z", "--index-info", env=env,
            stdin=listing.encode())
        tree = git(root, "write-tree", env=env).strip()
    finally:
        if os.path.exists(index):
            os.remove(index)
    parent = rev(root, ref)
    if parent and git(root, "rev-parse", parent + "^{tree}").strip() == tree:
        out("public files unchanged: %s stays at %s" % (ref, parent[:12]))
        return parent
    args = ["commit-tree", tree, "-m", message]
    if parent:
        args += ["-p", parent]
    new = git(root, *args).strip()
    # the old value guards against a second export run at the same time
    git(root, "update-ref", ref, new, parent or "0" * 40)
    out("exported %d files of %s to %s: %s"
        % (len(found), commit[:12], ref, new[:12]))
    return new


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--source", default="HEAD",
                    help="the commit to take the files from (default HEAD)")
    ap.add_argument("--message", default=DEFAULT_MESSAGE,
                    help="the public commit's message")
    ap.add_argument("--check", action="store_true",
                    help="only check the source's public files")
    args = ap.parse_args(argv)
    try:
        if args.check:
            commit = rev(ROOT, args.source)
            if not commit:
                raise ExportError("no commit %s" % args.source)
            found = check(ROOT, commit)
            for _, _, path in found:
                print(path)
            print("%d public files, no problems" % len(found))
        else:
            export(ROOT, args.source, args.message)
    except ExportError as e:
        sys.exit("export_public: %s" % e)


if __name__ == "__main__":
    main()
