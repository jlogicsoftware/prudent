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


class KeyList(Base):
    """The nine keys are written once, by `secret_bundle.sh`, and everything else agrees with it."""

    def keys(self):
        # No GCP_PROJECT and no jZen: the list is a fact about Prudent, not about a bundle.
        p = subprocess.run(["sh", str(HELPER), "keys"], cwd=ROOT, env={"PATH": os.environ.get("PATH", "")},
                           capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout.split()

    def taskfile(self):
        return (ROOT / "Taskfile.yml").read_text()

    def test_the_helper_lists_exactly_the_nine(self):
        self.assertEqual(sorted(self.keys()), sorted(KEYS))

    def test_the_other_suites_copies_name_the_same_keys(self):
        self.assertEqual(sorted(test_public_config.SECRETS), sorted(self.keys()))
        self.assertEqual(sorted(test_deploy_origin_tasks.SECRET_KEYS), sorted(self.keys()))

    def test_the_runbooks_bundle_command_names_the_same_keys(self):
        m = re.search(r'task zen:secrets:bundle \\\s*\n\s*FROM="([^"]*)"', self.taskfile())
        self.assertIsNotNone(m, "the runbook's `zen:secrets:bundle FROM=...` is gone or changed shape")
        self.assertEqual(sorted(m.group(1).split()), sorted(self.keys()))

    def test_the_runbooks_delete_loop_names_the_same_keys(self):
        m = re.search(r"for s in ((?:[A-Z_]+ *\\?\s*)+); do\s*\n\s*gcloud secrets delete", self.taskfile())
        self.assertIsNotNone(m, "the runbook's `for s in ...; do gcloud secrets delete` is gone or changed shape")
        self.assertEqual(sorted(m.group(1).replace("\\", " ").split()), sorted(self.keys()))

    def test_verify_deploy_reads_the_list_and_does_not_spell_it_out(self):
        text = self.taskfile()
        body = text[text.index("\n  verify:deploy:"):]
        self.assertIn("r_keys=$(sh scripts/secret_bundle.sh keys)", body)
        self.assertNotIn("for n in SMTP_USERNAME", text)
        self.assertNotRegex(text, r"for n in [A-Z_]*(DB_URL|DB_PASSWORD|SUPABASE_SECRET_KEY)")

    def test_the_check_requires_every_one_of_them(self):
        for key in self.keys():
            with self.subTest(key=key):
                self.bundle.write_text(bundle_text(drop=(key,)))
                p = self.run_helper("check")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn(key, p.stderr)


class JavaFixture(unittest.TestCase):
    """SecretBundleConfigTest reads a bundle, and that bundle must be what jZen's script writes.

    A hand-written fixture would prove how Quarkus reads the text its author imagined; this one is
    `render()`'s own output for the values below, and Java expects exactly these values back.
    """

    FIXTURE = ROOT / "server" / "src" / "test" / "resources" / "secret-bundle.properties"
    VALUES = {
        "DB_URL": "jdbc:postgresql://pooler:5432/postgres",
        "DB_USERNAME": "postgres.ref",
        "DB_PASSWORD": "ddl\\pass=word # not a comment",
        "APP_DB_USERNAME": "zen_runtime.ref",
        "APP_DB_PASSWORD": " runtime$pass",
        "ZEN_JOBS_TRIGGER_TOKEN": "tok+en/==",
        "SMTP_USERNAME": "smtp-user",
        "SMTP_PASSWORD": "smtp-pass",
        "SUPABASE_SECRET_KEY": "sb_secret_abc",
    }

    @classmethod
    def setUpClass(cls):
        import importlib.util
        script = (ROOT.parent / "jZen" / "scripts" / "zen-secrets.py").resolve()
        spec = importlib.util.spec_from_file_location("zen_secrets_under_test", script)
        cls.zen = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.zen)

    def test_the_fixture_is_exactly_what_the_script_renders(self):
        self.assertEqual(self.FIXTURE.read_text(encoding="utf-8"), self.zen.render(self.VALUES))

    def test_the_fixture_reads_back_as_the_values_java_expects(self):
        self.assertEqual(self.zen.parse(self.FIXTURE.read_text(encoding="utf-8")), self.VALUES)

    def test_it_holds_the_nine_keys(self):
        self.assertEqual(sorted(self.VALUES), sorted(KEYS))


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
    """`task deploy:cloudrun` reads the bundle first and stops, naming the key.

    The configuration here is COMPLETE and the working tree is clean, so that nothing but the bundle
    check can stop the deploy before it prints `>> image:`, the line that starts the real work. A
    run that fails for any other reason (a missing public value, a dirty tree) would show the check's
    own stderr and pass for the wrong cause: a preflight turned into `check || true` was not caught
    while these tests ran against the real, dirty checkout with half the public values unset.
    """

    PUBLIC = dict(SUPABASE_URL="https://ref.supabase.co", SUPABASE_KEY="sb_publishable_testkey123",
                  AUTH_REDIRECT_URIS="prudent://auth-callback", SMTP_HOST="smtp.example.org",
                  SMTP_FROM="noreply@example.org")
    FACTS = dict(GCP_PROJECT="proj", GCP_REGION="reg", SERVICE_NAME="svc", ARTIFACT_REPO="repo",
                 RUNTIME_SERVICE_ACCOUNT="sa@proj.iam.gserviceaccount.com",
                 WEB_API_URL="https://svc-1.reg.run.app", **PUBLIC)
    # What the deploy prints once its preflight has passed and it starts to build.
    STARTED = ">> image:"

    def setUp(self):
        super().setUp()
        # A clean throwaway repository holding only what `task deploy:cloudrun` reads before the
        # build, next to the jZen checkout its includes resolve (`../jZen`). The real checkout is
        # usually dirty while this runs, and the deploy refuses a dirty tree after the preflight.
        jzen = (ROOT.parent / "jZen").resolve()
        self.assertTrue((jzen / "Taskfile.app.yml").is_file(), "no jZen checkout at %s" % jzen)
        self.project = self.tmp / "work" / "prudent"
        self.project.mkdir(parents=True)
        (self.tmp / "work" / "jZen").symlink_to(jzen)
        shutil.copy(ROOT / "Taskfile.yml", self.project / "Taskfile.yml")
        for name in ("scripts", "deploy"):
            shutil.copytree(ROOT / name, self.project / name, ignore=shutil.ignore_patterns("__pycache__"))
        for args in (["init", "-q"], ["add", "-A"],
                     ["-c", "user.name=t", "-c", "user.email=t@example.org", "commit", "-q", "-m", "fixture"]):
            subprocess.run(["git", *args], cwd=self.project, check=True, capture_output=True,
                           env={**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull})

    def run_deploy(self, **extra):
        task = shutil.which("task")
        self.assertIsNotNone(task, "go-task ('task') is required to run these tests")
        p = subprocess.run([task, "deploy:cloudrun"], cwd=self.project,
                           env=self.env(**{**self.FACTS, **extra}),
                           capture_output=True, text=True, timeout=180)
        return p.returncode, p.stdout + p.stderr

    def assertNothingRan(self):
        for call in self.calls():
            self.assertFalse(call.startswith("docker "), call)
            self.assertNotIn("gcloud run ", call)
            self.assertNotIn("gcloud artifacts", call)

    def test_a_complete_bundle_gets_past_the_preflight_and_starts(self):
        # The control that keeps the other tests honest: with the same configuration and a bundle
        # that is whole, the deploy DOES reach the build. It then stops at the first call this stub
        # does not know, which is not what is being tested.
        self.bundle.write_text(bundle_text())
        rc, out = self.run_deploy()
        self.assertIn("has every required key", out)
        self.assertIn(self.STARTED, out)

    def test_a_key_removed_from_the_bundle_fails_before_anything_runs_and_names_it(self):
        for key in KEYS:
            with self.subTest(key=key):
                self.log.write_text("")
                self.bundle.write_text(bundle_text(drop=(key,)))
                rc, out = self.run_deploy()
                self.assertNotEqual(rc, 0, out)
                self.assertIn(key, out)
                self.assertNotIn(MARK, out)
                # Stopped by the check itself: had it been swallowed, the deploy would have gone on
                # to print this, because nothing else in this configuration can stop it.
                self.assertNotIn(self.STARTED, out)
                self.assertNothingRan()

    def test_a_bundle_that_does_not_exist_fails_before_anything_runs(self):
        rc, out = self.run_deploy()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("PRUDENT_SECRETS", out)
        self.assertNotIn(self.STARTED, out)
        self.assertNothingRan()

    def test_the_bundle_is_checked_before_the_public_configuration(self):
        # With both wrong the bundle is what is named first: it is read before anything else.
        self.bundle.write_text(bundle_text(drop=("SUPABASE_SECRET_KEY",)))
        rc, out = self.run_deploy(SUPABASE_URL=None)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("SUPABASE_SECRET_KEY", out)
        self.assertNotIn("MISSING: SUPABASE_URL", out)
        self.assertNothingRan()


if __name__ == "__main__":
    unittest.main()
