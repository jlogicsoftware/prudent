#!/usr/bin/env python3
"""Proof that Prudent's two Secret Manager secrets are read, checked and refused as ADR-154 and ADR-172 say.

The service's bundle (PRUDENT_SECRETS) holds no DDL key and the migration job's (PRUDENT_SECRETS_MIGRATE)
holds nothing of the service's, so a compromised service cannot use the role that bypasses row-level
security (jlogicsoftware/prudent#156).

Two halves:

  * scripts/secret_bundle.sh, run for real over jZen's own `scripts/zen-secrets.py` against a stub
    `gcloud` that serves two bundles from files: what `check` accepts, which keys it names when a
    bundle lacks any or holds one that belongs to the other, a DB_URL that differs, that no value ever
    reaches its output, and what `get` and `set` do.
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

SERVICE_KEYS = ("DB_URL", "APP_DB_USERNAME", "APP_DB_PASSWORD", "ZEN_JOBS_TRIGGER_TOKEN", "SMTP_USERNAME",
                "SMTP_PASSWORD", "SUPABASE_SECRET_KEY")
MIGRATE_KEYS = ("DB_URL", "DB_USERNAME", "DB_PASSWORD")
DDL_KEYS = ("DB_USERNAME", "DB_PASSWORD")
# The nine secrets of ADR-070 and ADR-073, whichever bundle holds each. DB_URL is in both.
KEYS = tuple(sorted(set(SERVICE_KEYS) | set(MIGRATE_KEYS)))
# Every value carries this, so a test can assert that no output holds any value at all.
MARK = "VALUE-OF-"

# Serves the two secrets, PRUDENT_SECRETS (the service's) from $STUB_BUNDLE and PRUDENT_SECRETS_MIGRATE
# (the job's) from $STUB_MIGRATE, each when its file exists, and records every call. Any other secret is
# not there, which is how the tests notice a read of a per-key one. `secrets create` and `versions add`
# keep the payload they were given in <log>.created.NAME and <log>.added.NAME, so `set` can be read back.
GCLOUD_STUB = r"""#!/bin/sh
echo "gcloud $*" >> "$STUB_LOG"
list() {
  out=
  for pair in "PRUDENT_SECRETS:$STUB_BUNDLE" "PRUDENT_SECRETS_MIGRATE:$STUB_MIGRATE"; do
    if [ -f "${pair#*:}" ]; then out="$out${out:+,}{\"name\":\"projects/1/secrets/${pair%%:*}\"}"; fi
  done
  echo "[$out]"
}
case "$1 $2 $3" in
  "auth print-access-token "*) echo token ;;
  "secrets list "*) list ;;
  "secrets versions list") echo '[{"name":"projects/1/secrets/x/versions/1","state":"ENABLED"}]' ;;
  "secrets versions access")
    case "$*" in
      *--secret=PRUDENT_SECRETS_MIGRATE*) [ -f "$STUB_MIGRATE" ] && cat "$STUB_MIGRATE" || exit 1 ;;
      *--secret=PRUDENT_SECRETS*) [ -f "$STUB_BUNDLE" ] && cat "$STUB_BUNDLE" || exit 1 ;;
      # A per-key secret, as the move from one secret per key reads them, when the test says there are some.
      *) if [ -n "${STUB_PERKEY:-}" ]; then printf 'stored-value'; else echo "stub: no such secret: $*" >&2; exit 1; fi ;;
    esac ;;
  "secrets create "*) cat > "$STUB_LOG.created.$3" ;;
  "secrets versions add") cat > "$STUB_LOG.added.$4" ;;
  "secrets versions destroy") : ;;
  *) echo "stub gcloud: unexpected call: $*" >&2; exit 99 ;;
esac
"""
DOCKER_STUB = '#!/bin/sh\necho "docker $*" >> "$STUB_LOG"\nexit 97\n'


def bundle_text(drop=(), blank=(), values=None, add=()):
    """The SERVICE's bundle as zen-secrets.py writes it: sorted KEY=value lines. `add` puts in a key
    that does not belong there."""
    return _text(SERVICE_KEYS, drop, blank, values, add)


def migrate_text(drop=(), blank=(), values=None, add=()):
    """The migration job's bundle."""
    return _text(MIGRATE_KEYS, drop, blank, values, add)


def _text(keys, drop, blank, values, add):
    lines = []
    for key in sorted(set(keys) | set(add)):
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
        self.migrate = self.tmp / "migrate.properties"

    def both(self, service=None, migrate=None):
        """Put the two bundles in place, whole unless given otherwise."""
        self.bundle.write_text(bundle_text() if service is None else service)
        self.migrate.write_text(migrate_text() if migrate is None else migrate)

    def calls(self):
        return self.log.read_text().splitlines()

    def env(self, **extra):
        env = {
            "PATH": str(self.bin) + os.pathsep + os.environ.get("PATH", ""),
            "HOME": os.environ.get("HOME", ""),
            "STUB_LOG": str(self.log),
            "STUB_BUNDLE": str(self.bundle),
            "STUB_MIGRATE": str(self.migrate),
        }
        env.update({k: v for k, v in extra.items() if v is not None})
        return env

    def run_helper(self, *args, **extra):
        p = subprocess.run(["sh", str(HELPER), *args], cwd=ROOT, env=self.env(GCP_PROJECT="proj", **extra),
                           capture_output=True, text=True, timeout=60)
        return p


class Check(Base):
    def test_two_whole_bundles_pass(self):
        self.both()
        p = self.run_helper("check")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("PRUDENT_SECRETS in proj has every required key (%d keys)" % len(SERVICE_KEYS), p.stdout)
        self.assertIn("PRUDENT_SECRETS_MIGRATE in proj has every required key (%d keys)" % len(MIGRATE_KEYS), p.stdout)
        self.assertIn("DB_URL is the same in both bundles", p.stdout)

    def test_a_missing_key_fails_and_names_it_in_either_bundle(self):
        for key in SERVICE_KEYS:
            with self.subTest(bundle="service", key=key):
                self.both(service=bundle_text(drop=(key,)))
                p = self.run_helper("check")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn(key, p.stderr)
        for key in MIGRATE_KEYS:
            with self.subTest(bundle="migrate", key=key):
                self.both(migrate=migrate_text(drop=(key,)))
                p = self.run_helper("check")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn(key, p.stderr)

    def test_every_missing_key_is_named_at_once_across_both_bundles(self):
        # The two the application would boot without, silently: both have an empty default. And a key of
        # the job's bundle, so one run names what is wrong in each.
        self.both(service=bundle_text(drop=("SUPABASE_SECRET_KEY", "ZEN_JOBS_TRIGGER_TOKEN")),
                  migrate=migrate_text(drop=("DB_PASSWORD",)))
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        for key in ("SUPABASE_SECRET_KEY", "ZEN_JOBS_TRIGGER_TOKEN", "DB_PASSWORD"):
            self.assertIn(key, p.stderr)

    def test_an_empty_value_counts_as_missing(self):
        self.both(service=bundle_text(blank=("SMTP_PASSWORD",)))
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("SMTP_PASSWORD", p.stderr)

    def test_the_runtime_role_pair_is_required_of_the_service_not_optional(self):
        # jZen's own default makes APP_DB_* optional. Prudent's runtime login sets APP_DB_PASSWORD on
        # zen_runtime every deploy, and a service bundle without it has no role to open its datasource as.
        self.both(service=bundle_text(drop=("APP_DB_USERNAME", "APP_DB_PASSWORD")))
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("APP_DB_USERNAME", p.stderr)
        self.assertIn("APP_DB_PASSWORD", p.stderr)

    def test_supabase_key_is_not_required_because_it_is_public(self):
        # jZen's default list wants it; Prudent passes it as a plain variable (ADR-085).
        self.both()
        self.assertNotIn("SUPABASE_KEY=", self.bundle.read_text() + self.migrate.read_text())
        self.assertEqual(self.run_helper("check").returncode, 0)

    # ---- the point of ADR-172: the DDL pair is the job's alone

    def test_a_ddl_key_in_the_service_bundle_fails_and_names_it(self):
        for key in DDL_KEYS:
            with self.subTest(key=key):
                self.both(service=bundle_text(add=(key,)))
                p = self.run_helper("check")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn("PRUDENT_SECRETS must not hold", p.stderr)
                self.assertIn(key, p.stderr)
                self.assertNotIn(MARK, p.stdout + p.stderr)

    def test_both_ddl_keys_in_the_service_bundle_are_named_together(self):
        self.both(service=bundle_text(add=DDL_KEYS))
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        for key in DDL_KEYS:
            self.assertIn(key, p.stderr)

    def test_a_service_key_in_the_job_bundle_fails_and_names_it(self):
        # Above all APP_DB_*: with them in its file the job's datasource would open as the role that
        # cannot do DDL (`${APP_DB_USERNAME:${DB_USERNAME}}`). The rest is the service's least privilege.
        for key in tuple(k for k in SERVICE_KEYS if k != "DB_URL"):
            with self.subTest(key=key):
                self.both(migrate=migrate_text(add=(key,)))
                p = self.run_helper("check")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn("PRUDENT_SECRETS_MIGRATE must not hold", p.stderr)
                self.assertIn(key, p.stderr)

    def test_a_db_url_that_differs_fails_and_prints_neither_value(self):
        self.both(service=bundle_text(values={"DB_URL": "jdbc:postgresql://one:5432/postgres"}),
                  migrate=migrate_text(values={"DB_URL": "jdbc:postgresql://two:5432/postgres"}))
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("DB_URL", p.stderr)
        self.assertNotIn("one:5432", p.stdout + p.stderr)
        self.assertNotIn("two:5432", p.stdout + p.stderr)

    def test_one_bundle_can_be_checked_alone(self):
        self.both(migrate=migrate_text(drop=("DB_USERNAME",)))
        self.assertEqual(self.run_helper("check", "service").returncode, 0)
        p = self.run_helper("check", "migrate")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("DB_USERNAME", p.stderr)

    def test_no_value_reaches_the_output_pass_or_fail(self):
        for service, migrate in ((None, None), (bundle_text(drop=("SUPABASE_SECRET_KEY",)), migrate_text(add=("APP_DB_PASSWORD",))),
                                 (bundle_text(add=("DB_PASSWORD",)), None)):
            with self.subTest(service=service, migrate=migrate):
                self.both(service=service, migrate=migrate)
                p = self.run_helper("check")
                self.assertNotIn(MARK, p.stdout + p.stderr)

    def test_a_bundle_that_does_not_exist_fails_and_names_it(self):
        self.migrate.write_text(migrate_text())
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("PRUDENT_SECRETS ", p.stderr)
        self.bundle.write_text(bundle_text())
        self.migrate.unlink()
        p = self.run_helper("check")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("PRUDENT_SECRETS_MIGRATE", p.stderr)

    def test_only_the_two_secrets_are_ever_read(self):
        self.both()
        self.run_helper("check")
        self.run_helper("get", "service", "DB_URL")
        self.run_helper("get", "migrate", "DB_PASSWORD")
        reads = [c for c in self.calls() if "versions access" in c]
        self.assertTrue(reads)
        for call in reads:
            self.assertRegex(call, r"--secret=PRUDENT_SECRETS(_MIGRATE)?( |$)")

    def test_without_a_project_it_refuses_rather_than_guess(self):
        self.both()
        p = subprocess.run(["sh", str(HELPER), "check"], cwd=ROOT, env=self.env(), capture_output=True,
                           text=True, timeout=60)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("GCP_PROJECT", p.stderr)
        self.assertEqual(self.calls(), [])

    def test_a_jzen_without_the_script_says_which_revision_it_needs(self):
        self.both()
        p = self.run_helper("check", JZEN_DIR=str(self.tmp / "no-jzen"))
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("f1ecc9a", p.stderr)


class Lists(Base):
    """The keys are written once, by `secret_bundle.sh`, and everything else agrees with it."""

    def helper(self, *args):
        # No GCP_PROJECT and no jZen: the lists are facts about Prudent, not about a bundle.
        p = subprocess.run(["sh", str(HELPER), *args], cwd=ROOT, env={"PATH": os.environ.get("PATH", "")},
                           capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout.split()

    def taskfile(self):
        return (ROOT / "Taskfile.yml").read_text()

    def test_the_helper_lists_exactly_the_keys_of_each_bundle(self):
        self.assertEqual(sorted(self.helper("keys", "service")), sorted(SERVICE_KEYS))
        self.assertEqual(sorted(self.helper("keys", "migrate")), sorted(MIGRATE_KEYS))

    def test_every_secret_has_one_home_but_db_url_which_has_two(self):
        service, migrate = set(self.helper("keys", "service")), set(self.helper("keys", "migrate"))
        self.assertEqual(service & migrate, {"DB_URL"})
        self.assertEqual(service | migrate, set(KEYS))
        self.assertEqual(len(KEYS), 9, "the nine secrets of ADR-073")

    def test_what_each_bundle_must_not_hold_is_the_other_ones_keys(self):
        service, migrate = set(self.helper("keys", "service")), set(self.helper("keys", "migrate"))
        # The DDL pair is the job's alone; the job holds none of the service's but the shared address.
        self.assertEqual(set(self.helper("forbidden", "service")), migrate - {"DB_URL"})
        self.assertEqual(set(self.helper("forbidden", "service")), set(DDL_KEYS))
        self.assertEqual(set(self.helper("forbidden", "migrate")), service - {"DB_URL"})
        for which in ("service", "migrate"):
            self.assertFalse(set(self.helper("keys", which)) & set(self.helper("forbidden", which)))

    def test_the_names(self):
        self.assertEqual(self.helper("name", "service"), ["PRUDENT_SECRETS"])
        self.assertEqual(self.helper("name", "migrate"), ["PRUDENT_SECRETS_MIGRATE"])

    def test_the_placeholder_is_no_credential_and_has_no_shell_or_quarkus_syntax(self):
        (value,) = self.helper("placeholder")
        self.assertRegex(value, r"^[a-z0-9-]+$")
        self.assertNotIn("$", value)

    def test_a_bundle_must_be_named(self):
        for args in (("keys",), ("forbidden",), ("name",), ("keys", "both")):
            with self.subTest(args=args):
                p = subprocess.run(["sh", str(HELPER), *args], cwd=ROOT, env={"PATH": os.environ.get("PATH", "")},
                                   capture_output=True, text=True, timeout=60)
                self.assertNotEqual(p.returncode, 0)

    def test_the_other_suites_copies_name_the_same_nine_keys(self):
        self.assertEqual(sorted(test_public_config.SECRETS), sorted(KEYS))
        self.assertEqual(sorted(test_deploy_origin_tasks.SECRET_KEYS), sorted(KEYS))

    def test_the_runbook_names_no_list_of_its_own_for_the_move(self):
        # `bundle service|migrate` takes the keys from the helper's lists; a hand-typed FROM= list given
        # to jZen's task is a second copy to drift.
        text = self.taskfile()
        self.assertIn("sh scripts/secret_bundle.sh bundle service", text)
        self.assertIn("sh scripts/secret_bundle.sh bundle migrate", text)
        block = text[text.index("\n  deploy:cloudrun:"):text.index("\n  deploy:check-origin-config:")]
        self.assertNotRegex(block, r"task zen:secrets:bundle\s")
        self.assertNotIn('FROM="', block)

    def test_the_runbooks_delete_loop_names_the_nine(self):
        m = re.search(r"for s in ((?:[A-Z_]+ *\\?\s*)+); do\s*\n\s*gcloud secrets delete", self.taskfile())
        self.assertIsNotNone(m, "the runbook's `for s in ...; do gcloud secrets delete` is gone or changed shape")
        self.assertEqual(sorted(m.group(1).replace("\\", " ").split()), sorted(KEYS))

    def test_verify_deploy_reads_the_lists_and_does_not_spell_them_out(self):
        text = self.taskfile()
        body = text[text.index("\n  verify:deploy:"):]
        self.assertIn("r_keys_service=$(sh scripts/secret_bundle.sh keys service)", body)
        self.assertIn("r_keys_migrate=$(sh scripts/secret_bundle.sh keys migrate)", body)
        self.assertNotIn("for n in SMTP_USERNAME", text)
        self.assertNotRegex(text, r"for n in [A-Z_]*(DB_URL|DB_PASSWORD|SUPABASE_SECRET_KEY)")

    def test_the_check_requires_every_one_of_them(self):
        for key in SERVICE_KEYS:
            with self.subTest(bundle="service", key=key):
                self.both(service=bundle_text(drop=(key,)))
                p = self.run_helper("check")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn(key, p.stderr)
        for key in MIGRATE_KEYS:
            with self.subTest(bundle="migrate", key=key):
                self.both(migrate=migrate_text(drop=(key,)))
                p = self.run_helper("check")
                self.assertNotEqual(p.returncode, 0)
                self.assertIn(key, p.stderr)


class JavaFixture(unittest.TestCase):
    """SecretBundleConfigTest reads the two bundles, and they must be what jZen's script writes.

    A hand-written fixture would prove how Quarkus reads the text its author imagined; these are
    `render()`'s own output for the values below, and Java expects exactly these values back.
    """

    RESOURCES = ROOT / "server" / "src" / "test" / "resources"
    SERVICE = {
        "DB_URL": "jdbc:postgresql://pooler:5432/postgres",
        "APP_DB_USERNAME": "zen_runtime.ref",
        "APP_DB_PASSWORD": " runtime$pass",
        "ZEN_JOBS_TRIGGER_TOKEN": "tok+en/==",
        "SMTP_USERNAME": "smtp-user",
        "SMTP_PASSWORD": "smtp-pass",
        "SUPABASE_SECRET_KEY": "sb_secret_abc",
    }
    MIGRATE = {
        "DB_URL": "jdbc:postgresql://pooler:5432/postgres",
        "DB_USERNAME": "postgres.ref",
        "DB_PASSWORD": "ddl\\pass=word # not a comment",
    }

    @classmethod
    def setUpClass(cls):
        import importlib.util
        script = (ROOT.parent / "jZen" / "scripts" / "zen-secrets.py").resolve()
        spec = importlib.util.spec_from_file_location("zen_secrets_under_test", script)
        cls.zen = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.zen)

    def fixtures(self):
        return ((self.RESOURCES / "secret-bundle.properties", self.SERVICE),
                (self.RESOURCES / "secret-bundle-migrate.properties", self.MIGRATE))

    def test_the_fixtures_are_exactly_what_the_script_renders(self):
        for path, values in self.fixtures():
            with self.subTest(path=path.name):
                self.assertEqual(path.read_text(encoding="utf-8"), self.zen.render(values))

    def test_the_fixtures_read_back_as_the_values_java_expects(self):
        for path, values in self.fixtures():
            with self.subTest(path=path.name):
                self.assertEqual(self.zen.parse(path.read_text(encoding="utf-8")), values)

    def test_they_hold_the_keys_of_their_bundles(self):
        self.assertEqual(sorted(self.SERVICE), sorted(SERVICE_KEYS))
        self.assertEqual(sorted(self.MIGRATE), sorted(MIGRATE_KEYS))


class Get(Base):
    def test_it_prints_the_value_and_nothing_else_with_no_newline(self):
        self.both(service=bundle_text(values={"DB_URL": "jdbc:postgresql://h:5432/postgres"}))
        p = self.run_helper("get", "service", "DB_URL")
        self.assertEqual((p.returncode, p.stdout), (0, "jdbc:postgresql://h:5432/postgres"), p.stderr)

    def test_each_bundle_answers_with_its_own_value(self):
        self.both(service=bundle_text(values={"DB_URL": "jdbc:postgresql://svc:5432/postgres"}),
                  migrate=migrate_text(values={"DB_URL": "jdbc:postgresql://job:5432/postgres"}))
        self.assertEqual(self.run_helper("get", "service", "DB_URL").stdout, "jdbc:postgresql://svc:5432/postgres")
        self.assertEqual(self.run_helper("get", "migrate", "DB_URL").stdout, "jdbc:postgresql://job:5432/postgres")

    def test_a_backslash_comes_back_as_it_went_in(self):
        # The bundle writes `\` as `\\`, which is what Quarkus reads too.
        self.both(migrate=migrate_text(values={"DB_PASSWORD": "a\\\\b=c"}))
        p = self.run_helper("get", "migrate", "DB_PASSWORD")
        self.assertEqual(p.stdout, "a\\b=c", p.stderr)

    def test_a_missing_key_fails_names_it_and_prints_no_value(self):
        self.both(service=bundle_text(drop=("ZEN_JOBS_TRIGGER_TOKEN",)))
        p = self.run_helper("get", "service", "ZEN_JOBS_TRIGGER_TOKEN")
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(p.stdout, "")
        self.assertIn("ZEN_JOBS_TRIGGER_TOKEN", p.stderr)

    def test_the_service_has_no_ddl_value_to_give(self):
        # What the runtime login must therefore read from the job's bundle.
        self.both()
        for key in DDL_KEYS:
            with self.subTest(key=key):
                p = self.run_helper("get", "service", key)
                self.assertNotEqual(p.returncode, 0)
                self.assertEqual(p.stdout, "")
                self.assertEqual(self.run_helper("get", "migrate", key).stdout, MARK + key)

    def test_it_needs_a_bundle_and_a_key(self):
        self.both()
        self.assertNotEqual(self.run_helper("get").returncode, 0)
        self.assertNotEqual(self.run_helper("get", "service").returncode, 0)
        self.assertNotEqual(self.run_helper("get", "DB_URL").returncode, 0)


class SetAndBundle(Base):
    """`set` and `bundle` write the bundle each is told to, which jZen's include cannot do for the job's."""

    def run_with_stdin(self, stdin, *args):
        return subprocess.run(["sh", str(HELPER), *args], cwd=ROOT, env=self.env(GCP_PROJECT="proj"),
                              input=stdin, capture_output=True, text=True, timeout=60)

    def test_set_writes_the_named_bundle_and_not_the_other(self):
        for which, name in (("service", "PRUDENT_SECRETS"), ("migrate", "PRUDENT_SECRETS_MIGRATE")):
            with self.subTest(which=which):
                p = self.run_with_stdin("jdbc:postgresql://h:5432/postgres", "set", which, "DB_URL")
                self.assertEqual(p.returncode, 0, p.stderr)
                self.assertTrue(Path(str(self.log) + ".created." + name).is_file(), self.calls())
                created = [c for c in self.calls() if c.startswith("gcloud secrets create ")]
                self.assertIn("gcloud secrets create %s --project=proj --data-file=-" % name, created)
                self.log.write_text("")

    def test_set_keeps_the_value_off_the_command_line(self):
        self.run_with_stdin("VALUE-OF-DB_PASSWORD", "set", "migrate", "DB_PASSWORD")
        self.assertNotIn(MARK, "\n".join(self.calls()))

    def test_set_refuses_a_value_with_a_dollar_brace_by_key_name(self):
        p = self.run_with_stdin("a${b}c", "set", "migrate", "DB_PASSWORD")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("DB_PASSWORD", p.stderr)

    def test_set_and_bundle_need_a_bundle_and_set_a_key(self):
        for args in (("set",), ("set", "service"), ("set", "both", "DB_URL"), ("bundle",), ("bundle", "both")):
            with self.subTest(args=args):
                self.assertNotEqual(self.run_with_stdin("x", *args).returncode, 0)

    def test_bundle_builds_each_from_per_key_secrets_named_like_its_keys_and_deletes_nothing(self):
        for which, name, keys in (("service", "PRUDENT_SECRETS", SERVICE_KEYS),
                                  ("migrate", "PRUDENT_SECRETS_MIGRATE", MIGRATE_KEYS)):
            with self.subTest(which=which):
                self.log.write_text("")
                p = subprocess.run(["sh", str(HELPER), "bundle", which], cwd=ROOT,
                                   env=self.env(GCP_PROJECT="proj", STUB_PERKEY="1"),
                                   capture_output=True, text=True, timeout=60)
                self.assertEqual(p.returncode, 0, p.stderr)
                calls = "\n".join(self.calls())
                self.assertNotIn("delete", calls)
                self.assertIn("gcloud secrets create %s --project=proj --data-file=-" % name, calls)
                for key in keys:
                    self.assertIn("--secret=%s " % key, calls + " ")
                written = Path(str(self.log) + ".created." + name).read_text()
                self.assertEqual(sorted(line.split("=", 1)[0] for line in written.splitlines()), sorted(keys))
                for other in set(KEYS) - set(keys):
                    self.assertNotIn("--secret=%s " % other, calls + " ")


class DeployPreflight(Base):
    """`task deploy:cloudrun` reads the bundles first and stops, naming the key.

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
        # build, next to a jZen repository holding what its includes and the preflight use (`../jZen`),
        # committed and pinned: the deploy refuses a jZen off the pin before it reads a bundle
        # (ADR-175). The real checkouts are usually dirty or off the pin while this runs.
        real = (ROOT.parent / "jZen").resolve()
        self.assertTrue((real / "Taskfile.app.yml").is_file(), "no jZen checkout at %s" % real)
        self.project = self.tmp / "work" / "prudent"
        self.project.mkdir(parents=True)
        jzen = self.tmp / "work" / "jZen"
        shutil.copytree(real / "scripts", jzen / "scripts", ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copy(real / "Taskfile.app.yml", jzen / "Taskfile.app.yml")
        pin = self.commit_all(jzen)
        shutil.copy(ROOT / "Taskfile.yml", self.project / "Taskfile.yml")
        for name in ("scripts", "deploy"):
            shutil.copytree(ROOT / name, self.project / name, ignore=shutil.ignore_patterns("__pycache__"))
        workflow = self.project / ".github" / "workflows" / "ci.yml"
        workflow.parent.mkdir(parents=True)
        workflow.write_text("env:\n  JZEN_REF: %s\n" % pin)
        self.commit_all(self.project)

    def commit_all(self, repo):
        env = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull}
        for args in (["init", "-q"], ["add", "-A"],
                     ["-c", "user.name=t", "-c", "user.email=t@example.org", "commit", "-q", "-m", "fixture"],
                     ["rev-parse", "HEAD"]):
            head = subprocess.run(["git", *args], cwd=repo, check=True, capture_output=True, text=True,
                                  env=env).stdout.strip()
        return head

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

    def test_complete_bundles_get_past_the_preflight_and_start(self):
        # The control that keeps the other tests honest: with the same configuration and bundles
        # that are whole, the deploy DOES reach the build. It then stops at the first call this stub
        # does not know, which is not what is being tested.
        self.both()
        rc, out = self.run_deploy()
        self.assertIn("has every required key", out)
        self.assertIn(self.STARTED, out)

    def test_a_key_removed_from_either_bundle_fails_before_anything_runs_and_names_it(self):
        cases = [("service", key) for key in SERVICE_KEYS] + [("migrate", key) for key in MIGRATE_KEYS]
        for which, key in cases:
            with self.subTest(bundle=which, key=key):
                self.log.write_text("")
                if which == "service":
                    self.both(service=bundle_text(drop=(key,)))
                else:
                    self.both(migrate=migrate_text(drop=(key,)))
                rc, out = self.run_deploy()
                self.assertNotEqual(rc, 0, out)
                self.assertIn(key, out)
                self.assertNotIn(MARK, out)
                # Stopped by the check itself: had it been swallowed, the deploy would have gone on
                # to print this, because nothing else in this configuration can stop it.
                self.assertNotIn(self.STARTED, out)
                self.assertNothingRan()

    def test_a_ddl_key_in_the_service_bundle_fails_before_anything_runs(self):
        # The acceptance criterion of #156 as a refusal: the deploy will not mount a service file that
        # carries the DDL role.
        for key in DDL_KEYS:
            with self.subTest(key=key):
                self.log.write_text("")
                self.both(service=bundle_text(add=(key,)))
                rc, out = self.run_deploy()
                self.assertNotEqual(rc, 0, out)
                self.assertIn("PRUDENT_SECRETS must not hold", out)
                self.assertIn(key, out)
                self.assertNotIn(self.STARTED, out)
                self.assertNothingRan()

    def test_a_service_key_in_the_job_bundle_fails_before_anything_runs(self):
        self.both(migrate=migrate_text(add=("APP_DB_USERNAME",)))
        rc, out = self.run_deploy()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("PRUDENT_SECRETS_MIGRATE must not hold", out)
        self.assertNotIn(self.STARTED, out)
        self.assertNothingRan()

    def test_a_db_url_that_differs_fails_before_anything_runs(self):
        self.both(service=bundle_text(values={"DB_URL": "x"}), migrate=migrate_text(values={"DB_URL": "y"}))
        rc, out = self.run_deploy()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("DB_URL", out)
        self.assertNotIn(self.STARTED, out)
        self.assertNothingRan()

    def test_a_bundle_that_does_not_exist_fails_before_anything_runs(self):
        rc, out = self.run_deploy()
        self.assertNotEqual(rc, 0, out)
        self.assertIn("PRUDENT_SECRETS", out)
        self.assertNotIn(self.STARTED, out)
        self.assertNothingRan()

    def test_the_bundles_are_checked_before_the_public_configuration(self):
        # With both wrong the bundle is what is named first: it is read before anything else.
        self.both(service=bundle_text(drop=("SUPABASE_SECRET_KEY",)))
        rc, out = self.run_deploy(SUPABASE_URL=None)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("SUPABASE_SECRET_KEY", out)
        self.assertNotIn("MISSING: SUPABASE_URL", out)
        self.assertNothingRan()


if __name__ == "__main__":
    unittest.main()
