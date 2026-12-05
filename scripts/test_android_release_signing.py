#!/usr/bin/env python3
"""Proves scripts/android_release_signing.py refuses every Android release build that has no way to be
signed, or deliberately unsigned (ADR-158). Run by `task verify:local-release`.

A value is never allowed in the output: every refusal here is checked for the secret that was set.
"""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "android_release_signing.py"
sys.path.insert(0, str(SCRIPT.parent))
import android_release_signing as signing  # noqa: E402

SECRET = "s3cr3t-value"


def run(env: dict) -> subprocess.CompletedProcess:
    clean = {k: v for k, v in os.environ.items() if k not in signing.ALL_VARIABLES}
    return subprocess.run([sys.executable, "-I", str(SCRIPT), "check"], capture_output=True, text=True,
                          env={**clean, **env})


class Preflight(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.keystore = Path(self.tmp.name) / "release.jks"
        self.keystore.write_bytes(b"not a real keystore")  # the preflight checks presence, Gradle opens it

    def full(self, **over):
        env = {signing.KEYSTORE: str(self.keystore), signing.KEY_ALIAS: "upload",
               signing.KEYSTORE_PASSWORD: SECRET, signing.KEY_PASSWORD: SECRET}
        env.update(over)
        return {k: v for k, v in env.items() if v is not None}

    def refused(self, env, fragment):
        r = run(env)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn(fragment, r.stderr)
        self.assertNotIn(SECRET, r.stdout + r.stderr, "a secret reached the output")
        self.assertNotIn(str(self.keystore), r.stdout + r.stderr, "a keystore path was echoed")

    def test_nothing_configured_fails_and_names_the_way_out(self):
        r = run({})
        self.assertEqual(r.returncode, 1)
        for name in signing.SIGNING_VARIABLES + (signing.UNSIGNED_PROBE,):
            self.assertIn(name, r.stderr)
        self.assertIn("never used for a release build", r.stderr)

    def test_a_full_configuration_passes(self):
        r = run(self.full())
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_the_unsigned_probe_passes_and_says_so(self):
        r = run({signing.UNSIGNED_PROBE: "1"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("UNSIGNED probe", r.stdout)

    def test_each_missing_variable_fails_by_name(self):
        for name in signing.SIGNING_VARIABLES:
            self.refused(self.full(**{name: None}), name)

    def test_an_empty_variable_counts_as_missing(self):
        self.refused(self.full(**{signing.KEY_PASSWORD: ""}), signing.KEY_PASSWORD)

    def test_probe_together_with_a_keystore_is_ambiguous(self):
        self.refused(self.full(**{signing.UNSIGNED_PROBE: "1"}), "set one or the other")

    def test_a_probe_value_other_than_one_fails(self):
        for value in ("0", "true", "yes"):
            self.refused({signing.UNSIGNED_PROBE: value}, "must be 1 or unset")

    def test_a_relative_or_missing_keystore_fails(self):
        self.refused(self.full(**{signing.KEYSTORE: "release.jks"}), "absolute path")
        self.refused(self.full(**{signing.KEYSTORE: str(Path(self.tmp.name) / "none.jks")}), "existing file")

    def test_a_keystore_inside_the_repository_fails(self):
        inside = signing.REPO_ROOT / "scripts" / "__planted_release.jks"
        inside.write_bytes(b"x")
        self.addCleanup(inside.unlink)
        r = run(self.full(**{signing.KEYSTORE: str(inside)}))
        self.assertEqual(r.returncode, 1)
        self.assertIn("inside the repository", r.stderr)
        self.assertNotIn(SECRET, r.stdout + r.stderr)

    def test_a_symlink_into_the_repository_does_not_hide_it(self):
        target = signing.REPO_ROOT / "scripts" / "__planted_target.jks"
        target.write_bytes(b"x")
        self.addCleanup(target.unlink)
        link = Path(self.tmp.name) / "link.jks"
        link.symlink_to(target)
        self.assertEqual(run(self.full(**{signing.KEYSTORE: str(link)})).returncode, 1)

    def name_probe(self, env, files=("app-release.apk",)):
        apks = Path(self.tmp.name) / "apks"
        apks.mkdir(exist_ok=True)
        for name in files:
            (apks / name).write_bytes(b"apk")
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), "name-probe"], capture_output=True, text=True,
                           env={**{k: v for k, v in os.environ.items() if k not in signing.ALL_VARIABLES},
                                signing.APK_DIR: str(apks), **env})
        return r, apks

    def test_a_probes_apk_is_renamed_so_it_cannot_pass_for_a_release(self):
        r, apks = self.name_probe({signing.UNSIGNED_PROBE: "1"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse((apks / "app-release.apk").exists())
        self.assertTrue((apks / "app-release-unsigned-probe.apk").is_file())
        self.assertIn("UNSIGNED PROBE", r.stdout)

    def test_a_signed_builds_apk_keeps_its_name(self):
        r, apks = self.name_probe(self.full())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue((apks / "app-release.apk").is_file())
        self.assertFalse((apks / "app-release-unsigned-probe.apk").exists())

    def test_a_probe_that_left_no_apk_is_a_failure(self):
        r, _ = self.name_probe({signing.UNSIGNED_PROBE: "1"}, files=())
        self.assertEqual(r.returncode, 1)
        self.assertIn("left no app-release.apk", r.stderr)

    def test_unknown_arguments_are_a_usage_error(self):
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), "bogus"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main()
