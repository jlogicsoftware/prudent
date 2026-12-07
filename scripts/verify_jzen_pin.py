#!/usr/bin/env python3
"""Refuse a deploy built from a jZen checkout that is not the one this commit names (ADR-175).

Prudent builds jZen from the sibling checkout `../jZen`, which is also where work on jZen happens, so
at any moment it can hold another branch or uncommitted edits. The deployed image is tagged with
Prudent's commit, and that commit names a jZen revision only through `JZEN_REF` in
`.github/workflows/ci.yml`. So the checkout must be at that revision, with a clean tree.

WHAT THIS LOOKS AT: HEAD and `git status` of `../jZen`, at the moment it runs. Nothing else. It does
not see ignored files, a change made and undone between two runs, or the jars in the local Maven
repository (`deploy:prepare-jzen` rebuilds those from the checked tree).

There is no argument and no environment variable that turns it off. To deploy another jZen revision,
change JZEN_REF and commit.

Run by `task deploy:check-jzen`. Written to Python 3.9 like the other scripts.
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PIN_FILE = ".github/workflows/ci.yml"
# A `JZEN_REF:` definition. `ref: ${{ env.JZEN_REF }}` lines are uses and do not match.
DEFINITION = re.compile(r"^[ \t]*JZEN_REF:(.*)$", re.M)
SHOWN_PATHS = 10


class Refusal(Exception):
    pass


def read_pin(root: Path) -> str:
    try:
        text = (root / PIN_FILE).read_text()
    except OSError as e:
        raise Refusal("Cannot read the pinned jZen revision: %s" % e)
    values = [v.split("#", 1)[0].strip().strip("'\"") for v in DEFINITION.findall(text)]
    if len(values) != 1:
        raise Refusal("%s must define JZEN_REF exactly once; it defines it %d times."
                      % (PIN_FILE, len(values)))
    # A full hash only: a branch or a tag can move, and a short hash can become ambiguous.
    if not re.fullmatch(r"[0-9a-f]{40}", values[0]):
        raise Refusal("JZEN_REF in %s is %r, not a full 40-character commit hash." % (PIN_FILE, values[0]))
    return values[0]


def git(checkout: Path, *args: str) -> subprocess.CompletedProcess:
    # GIT_DIR and its kin override `-C` and would answer for another repository.
    env = {k: v for k, v in os.environ.items()
           if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR")}
    return subprocess.run(["git", "-C", str(checkout), *args], capture_output=True, text=True, env=env)


def answer(checkout: Path, *args: str) -> str:
    p = git(checkout, *args)
    if p.returncode != 0:
        raise Refusal("`git -C %s %s` failed:\n%s" % (checkout, " ".join(args), p.stderr.strip()))
    return p.stdout.rstrip("\n")


def check(root: Path) -> str:
    """The pinned revision if the sibling checkout is exactly it; Refusal otherwise."""
    pin = read_pin(root)
    checkout = (root.parent / "jZen").resolve()
    if not checkout.is_dir():
        raise Refusal("There is no jZen checkout at %s." % checkout)
    # A plain directory inside some other repository would answer with that repository's state.
    top = git(checkout, "rev-parse", "--show-toplevel")
    if top.returncode != 0 or Path(top.stdout.strip()).resolve() != checkout:
        raise Refusal("%s is not a git checkout, so its revision cannot be known." % checkout)

    head = answer(checkout, "rev-parse", "HEAD")
    # --untracked-files is explicit: a `status.showUntrackedFiles=no` in someone's config would
    # hide a new source file that the build compiles.
    dirty = answer(checkout, "status", "--porcelain", "--untracked-files=normal").splitlines()
    if head == pin and not dirty:
        return pin

    lines = ["THE jZen CHECKOUT IS NOT WHAT THIS COMMIT PINS. Nothing has been pushed or deployed.",
             "",
             "  checkout:  %s" % checkout,
             "  its HEAD:  %s  %s" % (head, answer(checkout, "log", "-1", "--format=%s")),
             "  JZEN_REF:  %s  (%s)" % (pin, PIN_FILE)]
    if dirty:
        lines.append("  and its tree has %d uncommitted path(s):" % len(dirty))
        lines += ["    " + entry for entry in dirty[:SHOWN_PATHS]]
        if len(dirty) > SHOWN_PATHS:
            lines.append("    ... and %d more (git -C ../jZen status)" % (len(dirty) - SHOWN_PATHS))
    lines += ["", "To fix, from Prudent's root:"]
    if dirty:
        lines.append("  - The uncommitted changes may be work in progress: do not discard them. Commit them")
        lines.append("    in jZen first, or leave this checkout alone (last point).")
    if head != pin:
        if git(checkout, "cat-file", "-e", pin + "^{commit}").returncode != 0:
            lines.append("  - The checkout does not have the pinned commit yet:  git -C ../jZen fetch origin")
        lines.append("  - To deploy the pinned revision:  git -C ../jZen checkout --detach %s" % pin)
        lines.append("  - If HEAD is what you mean to ship, set JZEN_REF to it in %s (and audit.yml)," % PIN_FILE)
        lines.append("    commit that, and deploy the commit. CI can only fetch a revision jZen has pushed.")
    lines.append("  - If other work is using ../jZen, deploy from a fresh pair of clones instead")
    lines.append("    (`task deploy:cloudrun --summary`, \"WHICH jZen IS SHIPPED\").")
    lines.append("There is no override: the image is tagged with Prudent's commit, which must name what it holds.")
    raise Refusal("\n".join(lines))


def main() -> int:
    try:
        pin = check(ROOT)
    except Refusal as refusal:
        print(refusal, file=sys.stderr)
        return 1
    print("  ok    ../jZen is at JZEN_REF %s with a clean tree" % pin[:12])
    return 0


if __name__ == "__main__":
    sys.exit(main())
