#!/usr/bin/env python3
"""Proof that Prudent's own Maven wrapper (`server/mvnw`) is retried once (ADR-165, jlogicsoftware/prudent#366).

The retry is jZen's script (`scripts/mvnw-warm.sh`, ADR-161), run by Prudent's `mvnw:warm:server` on
`server/mvnw`, which every Prudent task that calls that wrapper depends on. What is proven here is the
wiring, with the real `task`, the real Taskfile and the real script, and no network: the wrapper is a
stub that fails where the real one would fail to download Maven.

  * a healthy wrapper is called once with `--version` and nothing is retried;
  * one failure is retried exactly once, the retry is announced, the first failure's text is kept and
    the task goes on to its Maven call;
  * two failures exit non-zero after exactly one retry, with both failures in the log and nothing run
    after them;
  * a Maven build that fails is not mistaken for a download failure and is not retried;
  * several tasks that depend on the warm-up download once;
  * no task of Taskfile.yml calls `mvnw` without depending on the warm-up, so a new call cannot go
    back to the old shape.

`test:e2e` and `audit:server` need Supabase and the network to finish, so for them only what happens
before and at the warm-up is asserted (the retry, or the stop after two failures).

A throwaway copy of the Taskfile points `../jZen/` at the framework checkout by absolute path, so the
suite also runs from a git worktree (where the relative include does not resolve, ADR-065).
Needs go-task and a jZen checkout (JZEN_DIR, else ../jZen of the main checkout). Python 3.9.
"""
from __future__ import annotations

import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def jzen_dir() -> Path:
    if os.environ.get("JZEN_DIR"):
        return Path(os.environ["JZEN_DIR"])
    common = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
                            cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()
    for base in (ROOT, Path(common).parent):
        if (base.parent / "jZen" / "Taskfile.app.yml").is_file():
            return base.parent / "jZen"
    raise unittest.SkipTest("no jZen checkout found; set JZEN_DIR")


# A wrapper whose Maven download fails for its first STUB_FAILS `--version` calls (the call that
# makes the wrapper fetch Maven), with the message wget printed in the failures of jZen#334.
FLAKY_MVNW = """#!/bin/sh
echo "mvnw $*" >> "$STUB_LOG"
if [ "$1" = "--version" ]; then
  n=$(cat "$STUB_COUNT" 2>/dev/null || echo 0)
  n=$((n + 1))
  echo "$n" > "$STUB_COUNT"
  if [ "$n" -le "$STUB_FAILS" ]; then
    echo "wget: Failed to fetch https://stub.invalid/maven.zip (attempt $n)" >&2
    exit 1
  fi
fi
if [ "$1" = "-B" ] && [ -n "${STUB_BUILD_FAILS:-}" ]; then
  echo "BUILD ERROR from the stub" >&2
  exit 1
fi
exit 0
"""

# Tasks that run to the end on the stub, and tasks that cannot: test:e2e starts Supabase and
# audit:server queries a vulnerability database, neither of which this suite provides.
COMPLETE = ["build:server", "test:server", "golden:generate", "verify:golden", "build:server:native"]
PARTIAL = ["audit:server", "test:e2e"]
# Runs jZen's own wrapper, not server/mvnw, so jZen's warm-up is the one it needs. It is not run here
# (it would build the real framework); test_verify_jzen_pin.py runs it against a stub.
FRAMEWORK = ["deploy:prepare-jzen"]


def tasks_that_run_maven(taskfile: Path) -> dict:
    """Task name -> body, for the tasks of a Taskfile whose commands call `mvnw`."""
    found = {}
    parts = re.split(r"^  ([A-Za-z0-9:_-]+):[ \t]*$", taskfile.read_text(), flags=re.M)
    for name, body in zip(parts[1::2], parts[2::2]):
        code = [ln for ln in body.splitlines() if not ln.strip().startswith("#")]
        if any("./mvnw" in ln or "/mvnw " in ln or '/mvnw"' in ln for ln in code):
            found[name] = "\n".join(code)
    return found


@unittest.skipUnless(shutil.which("task"), "go-task is not installed")
class ServerMavenDownloadIsRetriedOnce(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        self.jzen = jzen_dir()
        self.app = base / "app"
        (self.app / "server").mkdir(parents=True)
        (self.app / "server" / "pom.xml").write_text("<project/>")
        mvnw = self.app / "server" / "mvnw"
        mvnw.write_text(FLAKY_MVNW)
        mvnw.chmod(0o755)
        text = (ROOT / "Taskfile.yml").read_text().replace("../jZen/", f"{self.jzen}/")
        self.taskfile = self.app / "Taskfile.yml"
        self.taskfile.write_text(text)
        self.log = base / "mvnw.log"
        self.count = base / "count"
        self.env = {**os.environ, "STUB_LOG": str(self.log), "STUB_COUNT": str(self.count),
                    "ZEN_MVN_RETRY_DELAY": "0"}
        self.env.pop("STUB_BUILD_FAILS", None)

    def run_task(self, *names: str, fails: int, build_fails: bool = False) -> subprocess.CompletedProcess:
        for f in (self.log, self.count):
            f.unlink(missing_ok=True)
        env = {**self.env, "STUB_FAILS": str(fails)}
        if build_fails:
            env["STUB_BUILD_FAILS"] = "1"
        return subprocess.run(["task", "-t", str(self.taskfile), "-d", str(self.app), *names],
                              cwd=self.app, env=env, capture_output=True, text=True, timeout=120)

    def calls(self) -> list:
        return self.log.read_text().splitlines() if self.log.exists() else []

    def downloads(self) -> int:
        return sum(1 for c in self.calls() if c == "mvnw --version")

    def maven_calls(self) -> list:
        return [c for c in self.calls() if c != "mvnw --version"]

    def test_a_healthy_download_is_not_retried(self) -> None:
        for name in COMPLETE:
            with self.subTest(task=name):
                r = self.run_task(name, fails=0)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertEqual(self.downloads(), 1, self.calls())
                self.assertNotIn("retrying", r.stdout + r.stderr)
                self.assertTrue(self.maven_calls(), "the task never reached its Maven call")

    def test_one_failure_is_retried_once_and_logged(self) -> None:
        for name in COMPLETE + PARTIAL:
            with self.subTest(task=name):
                r = self.run_task(name, fails=1)
                out = r.stdout + r.stderr
                if name in COMPLETE:
                    self.assertEqual(r.returncode, 0, out)
                    self.assertTrue(self.maven_calls(), "the task never reached its Maven call")
                self.assertEqual(self.downloads(), 2, self.calls())
                self.assertIn("retrying the Maven wrapper once", out)
                # The first failure's message is kept, not discarded with the attempt.
                self.assertIn("Failed to fetch https://stub.invalid/maven.zip (attempt 1)", out)

    def test_a_second_failure_exits_non_zero_after_exactly_one_retry(self) -> None:
        for name in COMPLETE + PARTIAL:
            with self.subTest(task=name):
                r = self.run_task(name, fails=2)
                out = r.stdout + r.stderr
                self.assertNotEqual(r.returncode, 0, out)
                self.assertEqual(self.downloads(), 2, self.calls())  # one attempt, one retry
                self.assertIn("retrying the Maven wrapper once", out)
                self.assertIn("(attempt 1)", out)  # the first failure is still in the log
                self.assertIn("(attempt 2)", out)  # and so is the second
                self.assertIn("failed again", out)
                self.assertEqual(self.maven_calls(), [], self.calls())  # nothing ran after it

    def test_a_failing_build_is_not_mistaken_for_a_download_failure(self) -> None:
        for name in COMPLETE:
            with self.subTest(task=name):
                r = self.run_task(name, fails=0, build_fails=True)
                self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertEqual(self.downloads(), 1, self.calls())
                self.assertNotIn("retrying", r.stdout + r.stderr)
                self.assertEqual(len([c for c in self.maven_calls() if c.startswith("mvnw -B")]), 1, self.calls())

    def test_the_warm_up_runs_once_however_many_tasks_depend_on_it(self) -> None:
        r = self.run_task("build:server", "test:server", "verify:golden", fails=0)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.downloads(), 1, self.calls())
        self.assertEqual(len(self.maven_calls()), 3, self.calls())

    def test_the_warm_up_task_is_the_script_on_the_servers_wrapper(self) -> None:
        r = self.run_task("mvnw:warm:server", fails=1)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.downloads(), 2, self.calls())
        self.assertEqual(self.maven_calls(), [], self.calls())

    def test_no_task_that_runs_maven_bypasses_the_retry(self) -> None:
        # A new `mvnw` call in a task that does not depend on the warm-up would put the download back
        # where one refused request fails the gate.
        found = tasks_that_run_maven(ROOT / "Taskfile.yml")
        self.assertGreaterEqual(len(found), len(COMPLETE + PARTIAL), sorted(found))  # the scan sees them
        for name, body in found.items():
            if name == "mvnw:warm:server":
                continue
            warm = "zen:mvnw:warm" if name in FRAMEWORK else "mvnw:warm:server"
            with self.subTest(task=name):
                self.assertRegex(body, r"deps:\s*\[[^\]]*" + warm, f"{name} runs mvnw without the warm-up")
        self.assertEqual(sorted(n for n in found if n != "mvnw:warm:server"),
                         sorted(COMPLETE + PARTIAL + FRAMEWORK))


if __name__ == "__main__":
    unittest.main()
