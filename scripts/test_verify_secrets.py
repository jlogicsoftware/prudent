#!/usr/bin/env python3
"""Proof that `task verify:secrets` can fail, and that no task reads an individual secret (ADR-171, ADR-172).

jlogicsoftware/prudent#343's acceptance criteria are "exactly one secret, with one enabled version"
(since ADR-172, exactly two, the service's and the migration job's, one enabled version each) and "no
task reads an individual secret". Both are claims about a state of the world that a deploy
can drift away from without any test noticing: a secret created by hand, a rotation that leaves an
older version enabled, a new task that reads `DB_PASSWORD` the old way. This file holds them.

  * scripts/verify_secrets.py, through `task verify:secrets`, against a stub `gcloud` that serves a
    project's secrets and versions from a JSON file: what passes, and every way it fails.
  * the executable text of the repository, which must not read or create an individual secret.

Nothing touches a cloud. The stub fails the test if the audit ever asks for a secret's VALUE, which
is also how "it prints no value" is held: the audit cannot print what it never read.

Run by `task test:deploy-origin`, which CI runs. Written to Python 3.9 like the other scripts.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUNDLE = "PRUDENT_SECRETS"
MIGRATE = "PRUDENT_SECRETS_MIGRATE"
BUNDLES = (BUNDLE, MIGRATE)
OLD_NINE = ("DB_URL", "DB_USERNAME", "DB_PASSWORD", "APP_DB_USERNAME", "APP_DB_PASSWORD",
            "ZEN_JOBS_TRIGGER_TOKEN", "SMTP_USERNAME", "SMTP_PASSWORD", "SUPABASE_SECRET_KEY")

# Serves a project from $STUB_PROJECT, a JSON file {"secrets": [names], "versions": {name: [states]}},
# or fails like gcloud does. `versions access` is a failure of the test: an audit has no use for a value.
GCLOUD_STUB = r"""#!/bin/sh
echo "gcloud $*" >> "$STUB_LOG"
case "$1 $2 $3" in
  "secrets versions access")
    echo "stub: the audit asked for a secret's value: $*" >&2; exit 98 ;;
esac
[ -n "${STUB_FAIL:-}" ] && { echo "stub: $STUB_FAIL" >&2; exit 1; }
exec python3 -I - "$@" <<'PY'
import json, os, sys
args = sys.argv[1:]
project = json.load(open(os.environ["STUB_PROJECT"]))
if os.environ.get("STUB_NOT_JSON"):
    print("<html>not json</html>"); sys.exit(0)
if args[:2] == ["secrets", "list"]:
    print(json.dumps([{"name": "projects/1/secrets/" + n} for n in project["secrets"]]))
elif args[:3] == ["secrets", "versions", "list"]:
    name = args[3]
    print(json.dumps([{"name": "projects/1/secrets/%s/versions/%d" % (name, i + 1), "state": st}
                      for i, st in enumerate(project["versions"].get(name, []))]))
else:
    sys.stderr.write("stub gcloud: unexpected call: %s\n" % " ".join(args)); sys.exit(99)
PY
"""


class Audit(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="verify-secrets-"))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir()
        stub = bin_dir / "gcloud"
        stub.write_text(GCLOUD_STUB)
        stub.chmod(stub.stat().st_mode | stat.S_IXUSR)
        self.bin = bin_dir
        self.log = self.tmp / "calls.log"
        self.log.write_text("")
        self.project = self.tmp / "project.json"

    def serve(self, secrets=BUNDLES, versions=None):
        self.project.write_text(json.dumps(
            {"secrets": list(secrets),
             "versions": {BUNDLE: ["ENABLED"], MIGRATE: ["ENABLED"]} if versions is None else versions}))

    def run_task(self, **extra):
        task = shutil.which("task")
        self.assertIsNotNone(task, "go-task ('task') is required to run these tests")
        env = {"PATH": str(self.bin) + os.pathsep + os.environ.get("PATH", ""),
               "HOME": os.environ.get("HOME", ""), "STUB_LOG": str(self.log),
               "STUB_PROJECT": str(self.project), "GCP_PROJECT": "proj"}
        env.update({k: v for k, v in extra.items() if v is not None})
        p = subprocess.run([task, "verify:secrets"], cwd=ROOT, env=env, capture_output=True, text=True,
                           timeout=120)
        return p.returncode, p.stdout + p.stderr

    def test_the_two_secrets_with_one_enabled_version_each_pass(self):
        self.serve()
        rc, out = self.run_task()
        self.assertEqual(rc, 0, out)
        self.assertIn("exactly 2 secret(s), %s, %s, each with exactly one active version" % BUNDLES, out)

    def test_destroyed_versions_are_not_billed_and_are_ignored(self):
        # What `zen:secrets:set` leaves behind after a rotation: the old versions, destroyed.
        self.serve(versions={BUNDLE: ["DESTROYED", "DESTROYED", "ENABLED"], MIGRATE: ["DESTROYED", "ENABLED"]})
        rc, out = self.run_task()
        self.assertEqual(rc, 0, out)

    def test_the_nine_old_secrets_still_there_fail_and_each_is_named(self):
        # The state between the deploy and the deletion, which is the one this task exists to end.
        self.serve(secrets=BUNDLES + OLD_NINE)
        rc, out = self.run_task()
        self.assertNotEqual(rc, 0, out)
        for name in OLD_NINE:
            with self.subTest(name=name):
                self.assertIn(name, out)

    def test_one_leftover_secret_fails(self):
        self.serve(secrets=BUNDLES + ("SMTP_PASSWORD",))
        rc, out = self.run_task()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("SMTP_PASSWORD", out)

    def test_a_project_without_the_bundles_fails_and_names_both(self):
        self.serve(secrets=(), versions={})
        rc, out = self.run_task()
        self.assertNotEqual(rc, 0, out)
        for name in BUNDLES:
            self.assertIn("the secret %s does not exist" % name, out)

    def test_each_bundle_missing_alone_is_named(self):
        # The state of #343 as merged (one secret), which is no longer the whole of it.
        for have, lacks in ((BUNDLE, MIGRATE), (MIGRATE, BUNDLE)):
            with self.subTest(lacks=lacks):
                self.serve(secrets=(have,), versions={have: ["ENABLED"]})
                rc, out = self.run_task()
                self.assertNotEqual(rc, 0, out)
                self.assertIn("the secret %s does not exist" % lacks, out)
                self.assertNotIn("the secret %s does not exist" % have, out)

    def test_a_second_enabled_version_of_either_fails_because_it_keeps_billing(self):
        # A rotation that added a version and did not destroy the old one.
        for name in BUNDLES:
            with self.subTest(name=name):
                versions = {BUNDLE: ["ENABLED"], MIGRATE: ["ENABLED"]}
                versions[name] = ["ENABLED", "ENABLED"]
                self.serve(versions=versions)
                rc, out = self.run_task()
                self.assertNotEqual(rc, 0, out)
                self.assertIn("%s has 2 active version(s)" % name, out)

    def test_a_disabled_version_bills_like_an_enabled_one(self):
        self.serve(versions={BUNDLE: ["ENABLED"], MIGRATE: ["DISABLED", "ENABLED"]})
        rc, out = self.run_task()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("%s has 2 active version(s)" % MIGRATE, out)

    def test_a_bundle_whose_only_version_is_not_enabled_fails(self):
        for name in BUNDLES:
            for state in ("DISABLED", "DESTROYED"):
                with self.subTest(name=name, state=state):
                    versions = {BUNDLE: ["ENABLED"], MIGRATE: ["ENABLED"]}
                    versions[name] = [state]
                    self.serve(versions=versions)
                    rc, out = self.run_task()
                    self.assertNotEqual(rc, 0, out)

    def test_every_problem_is_reported_not_only_the_first(self):
        self.serve(secrets=BUNDLES + ("DB_URL",),
                   versions={BUNDLE: ["ENABLED", "ENABLED"], MIGRATE: ["ENABLED", "DISABLED"]})
        rc, out = self.run_task()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("DB_URL", out)
        self.assertIn("%s has 2 active version(s)" % BUNDLE, out)
        self.assertIn("%s has 2 active version(s)" % MIGRATE, out)

    def test_a_read_that_fails_is_a_failure_and_not_an_empty_project(self):
        self.serve()
        rc, out = self.run_task(STUB_FAIL="PERMISSION_DENIED")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("PERMISSION_DENIED", out)
        self.assertNotIn("ok ", out)

    def test_an_answer_that_is_not_json_is_a_failure(self):
        self.serve()
        rc, out = self.run_task(STUB_NOT_JSON="1")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("did not answer JSON", out)

    def test_it_reads_names_and_states_and_never_a_value(self):
        self.serve()
        self.run_task()
        calls = self.log.read_text().splitlines()
        self.assertTrue(calls)
        for call in calls:
            self.assertNotIn("versions access", call)
            self.assertRegex(call, r"gcloud secrets (list|versions list) ")

    def test_without_a_project_it_refuses_rather_than_guess(self):
        self.serve()
        rc, out = self.run_task(GCP_PROJECT="")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("GCP_PROJECT", out)
        self.assertEqual(self.log.read_text(), "")

    def test_a_placeholder_project_is_refused(self):
        self.serve()
        rc, out = self.run_task(GCP_PROJECT="CHANGEME-project")
        self.assertNotEqual(rc, 0, out)
        self.assertEqual(self.log.read_text(), "")

    def test_the_audited_names_are_the_ones_the_deploy_mounts(self):
        # One owner (scripts/secret_bundle.sh): if a mount's name moved and the audit's did not, the
        # audit would pass over a bundle nothing reads.
        for which, name in (("service", BUNDLE), ("migrate", MIGRATE)):
            with self.subTest(which=which):
                p = subprocess.run(["sh", str(ROOT / "scripts" / "secret_bundle.sh"), "name", which],
                                   capture_output=True, text=True, env={"PATH": os.environ.get("PATH", "")})
                self.assertEqual(p.stdout.strip(), name)
                self.assertIn("=%s:latest" % name, (ROOT / "Taskfile.yml").read_text())


class NoIndividualSecretIsReadOrMade(unittest.TestCase):
    """Acceptance criterion 4: "no task reads an individual secret".

    A task that read `DB_PASSWORD` the old way would work (until the old secret is deleted) and keep
    billing, and nothing else would notice. The Taskfile's prose is held to it too: a runbook that
    tells the operator to create a secret per key is the same regression. Reading `secrets list`, which
    verify:secrets does, and `secrets delete`, which the runbook's one-time move names, are not it.
    """

    # What reads one secret's value, or makes or versions a secret.
    FORBIDDEN = re.compile(r"gcloud\s+secrets\s+(create|versions\s+(access|add))\b")

    def files(self):
        scripts = [p for p in sorted((ROOT / "scripts").iterdir())
                   if p.suffix in (".sh", ".py") and not p.name.startswith("test_")]
        return ([ROOT / "Taskfile.yml"] + scripts + sorted((ROOT / ".github" / "workflows").glob("*.yml")))

    def test_no_task_script_or_workflow_reads_or_creates_an_individual_secret(self):
        found = []
        for path in self.files():
            for number, line in enumerate(path.read_text().splitlines(), 1):
                if self.FORBIDDEN.search(line):
                    found.append("%s:%d: %s" % (path.relative_to(ROOT), number, line.strip()))
        self.assertEqual(found, [])

    def test_the_pattern_would_catch_the_old_ways(self):
        # The control: a scan that cannot fail proves nothing.
        for line in ("gcloud secrets versions access latest --secret=DB_PASSWORD",
                     "  gcloud secrets create DB_PASSWORD --data-file=-",
                     "gcloud secrets versions add DB_PASSWORD --data-file=-"):
            with self.subTest(line=line):
                self.assertTrue(self.FORBIDDEN.search(line))
        for line in ("gcloud secrets list --project=P", 'gcloud secrets delete "$s" --project=P'):
            with self.subTest(line=line):
                self.assertFalse(self.FORBIDDEN.search(line))


if __name__ == "__main__":
    unittest.main()
