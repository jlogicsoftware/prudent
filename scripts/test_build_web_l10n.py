#!/usr/bin/env python3
"""Proof that `task build:web` generates the localizations before it compiles.

The generated localizations are not committed, and `flutter build web` does not regenerate those of
a path dependency, so a checkout whose packages/prudent_ui output was older than its ARB files failed
to compile in the middle of a deploy. This runs the real task against a stub `flutter` that records
what it was asked to do and where; the stub fails the compile, so nothing is built or staged.
CLIENT_DIR is pointed at an empty directory because build:web discards the previous build there.

Run by `task test:deploy-origin`, which CI runs. Written to Python 3.9 like the other scripts.
"""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

FLUTTER_STUB = """#!/bin/sh
printf '%s|%s\\n' "$1" "$(pwd -P)" >> "$STUB_LOG"
case "$1" in
  gen-l10n) [ -z "${STUB_FAIL_L10N:-}" ] || exit 1 ;;
  *) exit 1 ;;
esac
"""


class BuildWebLocalizations(unittest.TestCase):
    def setUp(self):
        # Missing go-task must FAIL, not skip: a gate that skips itself is decoration.
        self.task = shutil.which("task")
        self.assertIsNotNone(self.task, "go-task ('task') is required to run these tests")
        self.tmp = Path(tempfile.mkdtemp(prefix="stub-flutter-"))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        stub = self.tmp / "flutter"
        stub.write_text(FLUTTER_STUB)
        stub.chmod(stub.stat().st_mode | stat.S_IXUSR)
        (self.tmp / "client").mkdir()

    def build_web(self, **env):
        log = self.tmp / "calls"
        base = {
            "PATH": str(self.tmp) + os.pathsep + os.environ.get("PATH", ""),
            "HOME": os.environ.get("HOME", ""),
            "STUB_LOG": str(log),
        }
        base.update(env)
        p = subprocess.run(
            [self.task, "build:web", "WEB_API_URL=https://prudent.invalid",
             "CLIENT_DIR=" + str(self.tmp / "client")],
            cwd=ROOT, env=base, capture_output=True, text=True, timeout=180)
        calls = [line.split("|", 1) for line in log.read_text().splitlines()] if log.exists() else []
        return p.returncode, calls, p.stdout + p.stderr

    def test_the_shared_package_is_generated_before_the_compile(self):
        rc, calls, out = self.build_web()
        # The stub fails the compile, so a task that reported success would be hiding it.
        self.assertNotEqual(rc, 0, out)
        shared = ["gen-l10n", str((ROOT / "packages" / "prudent_ui").resolve())]
        self.assertIn(shared, calls, out)
        self.assertEqual("build", calls[-1][0], out)
        self.assertLess(calls.index(shared), len(calls) - 1, out)

    def test_a_generator_that_fails_stops_before_the_compile(self):
        rc, calls, out = self.build_web(STUB_FAIL_L10N="1")
        self.assertNotEqual(rc, 0, out)
        self.assertTrue(calls, out)
        self.assertNotIn("build", [command for command, _ in calls], out)


if __name__ == "__main__":
    unittest.main()
