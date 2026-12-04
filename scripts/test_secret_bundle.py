#!/usr/bin/env python3
"""Proof that Prudent's one Secret Manager secret is read, checked and refused as ADR-154 says.

Two halves:

  * scripts/secret_bundle.sh, run for real over jZen's own `scripts/zen-secrets.py` against a stub
    `gcloud` that serves one bundle from a file: what `check` accepts, which keys it names when the
    bundle lacks any, that no value ever reaches its output, and what `get` prints.
  * `task deploy:cloudrun`, run through `task` itself against the same stub, up to the first thing
    that costs anything: a bundle with a key removed must fail BEFORE the build, the push and the
    migration, and name the key. The full task builds a native image, so what happens after the
    check is held by test_public_config.py from the Taskfile text.

Nothing touches a cloud or a Docker daemon. The stub records every call, and any call to `docker`
or to `gcloud run` is a failure of the test, because the preflight must have stopped first.

Run by `task test:deploy-origin`, which CI runs. Written to Python 3.9 like the other scripts.
"""

from __future__ import annotations

import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_deploy_origin_tasks  # noqa: E402  (the other suites' copies of the nine names)
import test_public_config  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
HELPER = ROOT / "scripts" / "secret_bundle.sh"

KEYS = ("DB_URL", "DB_USERNAME", "DB_PASSWORD", "APP_DB_USERNAME", "APP_DB_PASSWORD",
        "ZEN_JOBS_TRIGGER_TOKEN", "SMTP_USERNAME", "SMTP_PASSWORD", "SUPABASE_SECRET_KEY")
# Every value carries this, so a test can assert that no output holds any value at all.
MARK = "VALUE-OF-"

# Serves ONE secret, PRUDENT_SECRETS (when the bundle file exists), from $STUB_BUNDLE, and records
# every call. Any other secret is not there, which is how the tests notice a read of a per-key one.
GCLOUD_STUB = r"""#!/bin/sh
echo "gcloud $*" >> "$STUB_LOG"
case "$1 $2 $3" in
  "auth print-access-token "*) echo token ;;
  "secrets list "*)
    if [ -f "$STUB_BUNDLE" ]; then
      echo '[{"name":"projects/1/secrets/PRUDENT_SECRETS"}]'
    else
      echo '[]'
    fi ;;
  "secrets versions access")
    case "$*" in
      *--secret=PRUDENT_SECRETS*) [ -f "$STUB_BUNDLE" ] && cat "$STUB_BUNDLE" || exit 1 ;;
      *) echo "stub: no such secret: $*" >&2; exit 1 ;;
    esac ;;
  *) echo "stub gcloud: unexpected call: $*" >&2; exit 99 ;;
esac
"""
DOCKER_STUB = '#!/bin/sh\necho "docker $*" >> "$STUB_LOG"\nexit 97\n'


def bundle_text(drop=(), blank=(), values=None):
    """A bundle as zen-secrets.py writes it: sorted KEY=value lines."""
    lines = []
    for key in sorted(KEYS):
        if key in drop:
            continue
        value = "" if key in blank else (values or {}).get(key, MARK + key)
        lines.append("%s=%s\n" % (key, value))
    return "".join(lines)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="secret-bundle-"))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        for name, text in (("gcloud", GCLOUD_STUB), ("docker", DOCKER_STUB)):
            path = self.bin / name
            path.write_text(text)
            path.chmod(path.stat().st_mode | stat.S_IXUSR)
        self.log = self.tmp / "calls.log"
        self.log.write_text("")
        self.bundle = self.tmp / "bundle.properties"

    def calls(self):
        return self.log.read_text().splitlines()

    def env(self, **extra):
        env = {
            "PATH": str(self.bin) + os.pathsep + os.environ.get("PATH", ""),
            "HOME": os.environ.get("HOME", ""),
            "STUB_LOG": str(self.log),
            "STUB_BUNDLE": str(self.bundle),
        }
        env.update({k: v for k, v in extra.items() if v is not None})
        return env

    def run_helper(self, *args, **extra):
        p = subprocess.run(["sh", str(HELPER), *args], cwd=ROOT, env=self.env(GCP_PROJECT="proj", **extra),
                           capture_output=True, text=True, timeout=60)
        return p


class Check(Base):
    def test_a_bundle_with_all_nine_passes(self):
        self.bundle.write_text(bundle_text())
        p = self.run_helper("check")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("has every required key (9 keys)", p.stdout)

    def test_a_missing_key_fails_and_names_it(self):
        for key in KEYS:
            with self.subTest(key=key):
                self.bundle.write_text(bundle_text(drop=(key,)))
                p = self.run_helper("check")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn(key, p.stderr)

    def test_every_missing_key_is_named_at_once(self):
        # The two the application would boot without, silently: both have an empty default.
        self.bundle.write_text(bundle_text(drop=("SUPABASE_SECRET_KEY", "ZEN_JOBS_TRIGGER_TOKEN")))
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("SUPABASE_SECRET_KEY", p.stderr)
        self.assertIn("ZEN_JOBS_TRIGGER_TOKEN", p.stderr)

    def test_an_empty_value_counts_as_missing(self):
        self.bundle.write_text(bundle_text(blank=("SMTP_PASSWORD",)))
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("SMTP_PASSWORD", p.stderr)

    def test_the_runtime_role_pair_is_required_not_optional(self):
        # jZen's own default makes APP_DB_* optional. Prudent's runtime login sets APP_DB_PASSWORD on
        # zen_runtime every deploy, and a bundle without it would serve as the DDL role.
        self.bundle.write_text(bundle_text(drop=("APP_DB_USERNAME", "APP_DB_PASSWORD")))
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("APP_DB_USERNAME", p.stderr)
        self.assertIn("APP_DB_PASSWORD", p.stderr)

    def test_supabase_key_is_not_required_because_it_is_public(self):
        # jZen's default list wants it; Prudent passes it as a plain variable (ADR-085).
        self.bundle.write_text(bundle_text())
        self.assertNotIn("SUPABASE_KEY=", self.bundle.read_text())
        self.assertEqual(self.run_helper("check").returncode, 0)

    def test_no_value_reaches_the_output_pass_or_fail(self):
        for drop in ((), ("SUPABASE_SECRET_KEY",)):
            with self.subTest(drop=drop):
                self.bundle.write_text(bundle_text(drop=drop))
                p = self.run_helper("check")
                self.assertNotIn(MARK, p.stdout + p.stderr)

    def test_a_bundle_that_does_not_exist_fails_and_names_it(self):
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("PRUDENT_SECRETS", p.stderr)

    def test_only_the_one_secret_is_ever_read(self):
        self.bundle.write_text(bundle_text())
        self.run_helper("check")
        self.run_helper("get", "DB_URL")
        reads = [c for c in self.calls() if "versions access" in c]
        self.assertTrue(reads)
        for call in reads:
            self.assertIn("--secret=PRUDENT_SECRETS", call)

    def test_without_a_project_it_refuses_rather_than_guess(self):
        self.bundle.write_text(bundle_text())
        p = subprocess.run(["sh", str(HELPER), "check"], cwd=ROOT, env=self.env(), capture_output=True,
                           text=True, timeout=60)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("GCP_PROJECT", p.stderr)
        self.assertEqual(self.calls(), [])

    def test_a_jzen_without_the_script_says_which_revision_it_needs(self):
        self.bundle.write_text(bundle_text())
        p = self.run_helper("check", JZEN_DIR=str(self.tmp / "no-jzen"))
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("f1ecc9a", p.stderr)


class Get(Base):
    def test_it_prints_the_value_and_nothing_else_with_no_newline(self):
        self.bundle.write_text(bundle_text(values={"DB_URL": "jdbc:postgresql://h:5432/postgres"}))
        p = self.run_helper("get", "DB_URL")
        self.assertEqual((p.returncode, p.stdout), (0, "jdbc:postgresql://h:5432/postgres"), p.stderr)

    def test_a_backslash_comes_back_as_it_went_in(self):
        # The bundle writes `\` as `\\`, which is what Quarkus reads too.
        self.bundle.write_text(bundle_text(values={"DB_PASSWORD": "a\\\\b=c"}))
        p = self.run_helper("get", "DB_PASSWORD")
        self.assertEqual(p.stdout, "a\\b=c", p.stderr)

    def test_a_missing_key_fails_names_it_and_prints_no_value(self):
        self.bundle.write_text(bundle_text(drop=("ZEN_JOBS_TRIGGER_TOKEN",)))
        p = self.run_helper("get", "ZEN_JOBS_TRIGGER_TOKEN")
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(p.stdout, "")
        self.assertIn("ZEN_JOBS_TRIGGER_TOKEN", p.stderr)

    def test_it_needs_a_key(self):
        self.bundle.write_text(bundle_text())
        self.assertNotEqual(self.run_helper("get").returncode, 0)


class DeployPreflight(Base):
    """`task deploy:cloudrun` reads the bundle first and stops, naming the key."""

    # A COMPLETE, VALID public configuration, so that the bundle check is the only thing that can
    # stop the deploy before its first gcloud call. With these unset, a check that was swallowed
    # (`check || true`) would still be followed by a failure in public_config.sh, and the check's
    # own stderr would still name the key: the test could not tell a stopped preflight from a
    # swallowed one.
    FACTS = dict(GCP_PROJECT="proj", GCP_REGION="reg", SERVICE_NAME="svc", ARTIFACT_REPO="repo",
                 RUNTIME_SERVICE_ACCOUNT="sa@proj.iam.gserviceaccount.com",
                 WEB_API_URL="https://svc-1.reg.run.app",
                 SUPABASE_URL="https://ref.supabase.co",
                 SUPABASE_KEY="sb_publishable_testkey123_-abc",
                 AUTH_REDIRECT_URIS="prudent://auth-callback",
                 SMTP_HOST="smtp.example.org", SMTP_FROM="noreply@prudent.example.org")

    def run_deploy(self, **extra):
        task = shutil.which("task")
        self.assertIsNotNone(task, "go-task ('task') is required to run these tests")
        p = subprocess.run([task, "deploy:cloudrun"], cwd=ROOT, env=self.env(**{**self.FACTS, **extra}),
                           capture_output=True, text=True, timeout=180)
        return p.returncode, p.stdout + p.stderr

    def reached_past_the_preflight(self):
        """The first gcloud call after the bundle check and the public configuration."""
        return any(c.startswith("gcloud auth print-access-token") for c in self.calls())

    def assertNothingRan(self):
        for call in self.calls():
            self.assertFalse(call.startswith("docker "), call)
            self.assertNotIn("gcloud run ", call)
            self.assertNotIn("gcloud artifacts", call)

    def test_a_key_removed_from_the_bundle_fails_before_anything_runs_and_names_it(self):
        for key in KEYS:
            with self.subTest(key=key):
                self.log.write_text("")
                self.bundle.write_text(bundle_text(drop=(key,)))
                rc, out = self.run_deploy()
                self.assertNotEqual(rc, 0, out)
                self.assertIn(key, out)
                self.assertNotIn(MARK, out)
                # The deploy stopped AT the check: the next thing it does, `gcloud auth`, never ran.
                # A swallowed check would reach it, because the public configuration is complete.
                self.assertFalse(self.reached_past_the_preflight(), self.calls())
                self.assertNothingRan()

    def test_a_bundle_that_does_not_exist_fails_before_anything_runs(self):
        rc, out = self.run_deploy()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("PRUDENT_SECRETS", out)
        self.assertFalse(self.reached_past_the_preflight(), self.calls())
        self.assertNothingRan()

    def test_a_complete_bundle_gets_past_the_preflight(self):
        # The positive control for the two above: with the bundle whole, the same task goes on to
        # its first gcloud call, so "never reached it" really does mean "stopped at the check". It
        # is stopped later still, before any build, by a stub that answers nothing else.
        self.bundle.write_text(bundle_text())
        rc, out = self.run_deploy()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("has every required key", out)
        self.assertTrue(self.reached_past_the_preflight(), self.calls())
        self.assertNothingRan()

    def test_the_check_is_the_bare_command_so_its_failure_stops_the_task(self):
        # Belt to the behavioural tests' braces: `check || true`, `check; …` or a discarded status
        # would make a failing check cost nothing.
        text = (ROOT / "Taskfile.yml").read_text()
        self.assertEqual(len(re.findall(r"(?m)^        sh scripts/secret_bundle\.sh check$", text)), 1)
        self.assertNotRegex(text, r"secret_bundle\.sh check[^\n]*(\|\||;|&)")


class OneListOfNine(unittest.TestCase):
    """The nine key names are written in several places. A tenth added to one and not the others
    would be required by the preflight and invisible to verify:deploy, or the reverse."""

    NINE = set(KEYS)

    def words(self, text, pattern):
        m = re.search(pattern, text, re.S)
        self.assertIsNotNone(m, pattern)
        return set(re.sub(r"[\\;\n]", " ", m.group(1)).split())

    def test_every_place_names_the_same_nine(self):
        helper = (ROOT / "scripts/secret_bundle.sh").read_text()
        taskfile = (ROOT / "Taskfile.yml").read_text()
        places = {
            "secret_bundle.sh REQUIRED": set(re.search(r"(?m)^REQUIRED=(\S+)$", helper).group(1).split(",")),
            "verify:deploy loop": self.words(taskfile, r"for n in (SMTP_USERNAME [^\n]*?); do"),
            "runbook bundle FROM=": self.words(taskfile, r'FROM="([^"]+)"'),
            "runbook delete loop": self.words(taskfile, r"for s in (DB_URL .*?); do"),
            "test_public_config.SECRETS": set(test_public_config.SECRETS),
            "test_deploy_origin_tasks.SECRET_KEYS": set(test_deploy_origin_tasks.SECRET_KEYS),
        }
        for where, names in places.items():
            with self.subTest(where=where):
                self.assertEqual(names, self.NINE)


if __name__ == "__main__":
    unittest.main()
