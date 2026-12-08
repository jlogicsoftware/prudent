#!/usr/bin/env python3
"""Proof that the public configuration of the Cloud Run deploy is checked, derived and wired as
plain values (jlogicsoftware/prudent#166).

Two halves, because the risk is in two places:

  * scripts/public_config.sh, sourced the way the Taskfile sources it: what it accepts, what it
    refuses by name, and that the three derived values cannot disagree with WEB_API_URL.
  * the Taskfile text of `deploy:cloudrun`, which cannot be run here (it builds a native image and
    calls a cloud). What it can be held to is the shape the acceptance criteria name: the secrets
    are mounted files and no environment variable (ADR-154), the migration job's file alone holding
    the DDL pair and the service's file none of it (ADR-172), and the migration job AND the
    service both receive all five public values as literals. A value slipping back into
    --set-secrets, or onto only one of the two, deploys green and is found by a configuration
    check or not at all.

Run by `task test:public-config`, which CI runs. Written to Python 3.9 like the other scripts.
"""

from __future__ import annotations

import re
import subprocess
import unittest
from pathlib import Path
from typing import Dict, Optional, Tuple

ROOT = Path(__file__).resolve().parent.parent
PUBLIC = ("SUPABASE_URL", "SUPABASE_KEY", "SITE_URL", "CORS_ORIGINS", "AUTH_REDIRECT_URI", "AUTH_REDIRECT_URIS")
MAIL = ("SMTP_HOST", "SMTP_PORT", "SMTP_FROM")
# The nine secrets: keys of the TWO files the job and the service mount (ADR-154, ADR-172), never a binding.
SECRETS = ("DB_URL", "DB_USERNAME", "DB_PASSWORD", "ZEN_JOBS_TRIGGER_TOKEN", "SMTP_USERNAME",
           "SMTP_PASSWORD", "APP_DB_USERNAME", "APP_DB_PASSWORD", "SUPABASE_SECRET_KEY")
SERVICE_MOUNT = "/work/config/application.properties=PRUDENT_SECRETS:latest"
JOB_MOUNT = "/work/config/application.properties=PRUDENT_SECRETS_MIGRATE:latest"
DDL = ("DB_USERNAME", "DB_PASSWORD")

GOOD = {
    "WEB_API_URL": "https://svc-123.europe-west1.run.app",
    "SUPABASE_URL": "https://ref.supabase.co",
    "SUPABASE_KEY": "sb_publishable_testkey123_-abc",
    "AUTH_REDIRECT_URIS": "prudent://auth-callback",
    "SMTP_HOST": "smtp.example.org",
    "SMTP_FROM": "noreply@prudent.example.org",
}


def source(env_overrides: Optional[Dict[str, Optional[str]]] = None) -> Tuple[int, str, str]:
    """Source the script in a clean shell and print the three derived values, one per line."""
    env = {"PATH": "/usr/bin:/bin"}
    env.update(GOOD)
    for k, v in (env_overrides or {}).items():
        if v is None:
            env.pop(k, None)
        else:
            env[k] = v
    p = subprocess.run(
        ["sh", "-c", '. scripts/public_config.sh; printf "%s\\n%s\\n%s\\n%s\\n" '
                     '"$SITE_URL" "$CORS_ORIGINS" "$AUTH_REDIRECT_URI" "$SMTP_PORT"'],
        cwd=ROOT, env=env, capture_output=True, text=True, timeout=30)
    return p.returncode, p.stdout, p.stderr


class Accepts(unittest.TestCase):
    def test_derives_the_three_values_from_the_web_api_url(self):
        rc, out, err = source()
        self.assertEqual(rc, 0, err)
        self.assertEqual(out.split("\n")[:3], [
            GOOD["WEB_API_URL"], GOOD["WEB_API_URL"], GOOD["WEB_API_URL"] + "/auth/callback"])

    def test_a_trailing_slash_is_not_carried_into_the_origin(self):
        rc, out, err = source({"WEB_API_URL": GOOD["WEB_API_URL"] + "/"})
        self.assertEqual(rc, 0, err)
        self.assertEqual(out.split("\n")[0], GOOD["WEB_API_URL"])

    def test_several_redirect_uris_are_accepted(self):
        rc, _, err = source({"AUTH_REDIRECT_URIS": "prudent://auth-callback,https://x.example/cb"})
        self.assertEqual(rc, 0, err)

    def test_the_mail_port_defaults_to_the_submission_port_and_can_be_set(self):
        rc, out, err = source()
        self.assertEqual((rc, out.split("\n")[3]), (0, "587"), err)
        rc, out, err = source({"SMTP_PORT": "2525"})
        self.assertEqual((rc, out.split("\n")[3]), (0, "2525"), err)

    def test_a_plus_tag_or_a_subdomain_in_the_sender_is_accepted(self):
        for ok in ("no+reply@mail.prudent.example.org", "a.b@x.example.org"):
            with self.subTest(value=ok):
                rc, _, err = source({"SMTP_FROM": ok})
                self.assertEqual(rc, 0, err)

    def test_a_derived_value_exported_as_the_same_thing_is_accepted(self):
        rc, _, err = source({"SITE_URL": GOOD["WEB_API_URL"]})
        self.assertEqual(rc, 0, err)


class Refuses(unittest.TestCase):
    def refused(self, overrides, *fragments):
        rc, out, err = source(overrides)
        self.assertNotEqual(rc, 0, "it accepted: %r" % (overrides,))
        self.assertEqual(out, "", "it printed values although it refused")
        for f in fragments:
            self.assertIn(f, err)

    def test_each_missing_input_is_named(self):
        for name in ("WEB_API_URL", "SUPABASE_URL", "SUPABASE_KEY", "AUTH_REDIRECT_URIS", "SMTP_HOST", "SMTP_FROM"):
            with self.subTest(name=name):
                self.refused({name: None}, "MISSING: " + name)

    def test_a_blank_input_is_missing_not_empty(self):
        self.refused({"AUTH_REDIRECT_URIS": ""}, "MISSING: AUTH_REDIRECT_URIS")

    def test_every_missing_input_is_named_at_once(self):
        self.refused({"SUPABASE_URL": None, "AUTH_REDIRECT_URIS": None},
                     "MISSING: SUPABASE_URL", "MISSING: AUTH_REDIRECT_URIS")

    def test_a_mail_host_is_a_bare_host_name(self):
        for bad in ("smtp://smtp.example.org", "smtp.example.org:587", "smtp.example.org/x",
                    "smtp example.org", ".smtp.example.org", "smtp.example.org."):
            with self.subTest(value=bad):
                self.refused({"SMTP_HOST": bad}, "SMTP_HOST must be a bare host name")

    def test_a_sender_is_one_plain_address(self):
        for bad in ("noreply", "noreply@host", "a b@x.org", "Name <a@x.org>", "a@x.org,b@x.org",
                    "@x.org", "a@", "a@@x.org", "a@x.org@y.org", '"a"@x.org'):
            with self.subTest(value=bad):
                self.refused({"SMTP_FROM": bad}, "SMTP_FROM must be one plain address")

    def test_a_mail_port_is_a_port_number(self):
        for bad in ("abc", "0587", "65536", "-1", "58 7", "587.0"):
            with self.subTest(value=bad):
                self.refused({"SMTP_PORT": bad}, "SMTP_PORT must be a port number")

    def test_the_supabase_key_must_be_the_publishable_kind(self):
        for bad in ("sb_secret_abc", "eyJhbGciOiJIUzI1NiJ9.e30.sig", "sb_publishable_", "publishable_abc"):
            with self.subTest(value=bad):
                self.refused({"SUPABASE_KEY": bad}, "SUPABASE_KEY must be the publishable key")

    def test_the_supabase_key_cannot_carry_a_delimiter(self):
        for bad in ("sb_publishable_a,b", "sb_publishable_a b", "sb_publishable_a@b"):
            with self.subTest(value=bad):
                self.refused({"SUPABASE_KEY": bad}, "SUPABASE_KEY must contain only")

    def test_supabase_url_must_be_https(self):
        self.refused({"SUPABASE_URL": "http://ref.supabase.co"}, "SUPABASE_URL must be an https:// URL")
        self.refused({"SUPABASE_URL": "ref.supabase.co"}, "SUPABASE_URL must be an https:// URL")

    def test_a_comma_in_a_single_valued_url_would_split_it_in_two(self):
        self.refused({"SUPABASE_URL": "https://a.example,https://b.example"}, "plain URL")
        self.refused({"WEB_API_URL": "https://a.example,x"}, "plain URL")

    def test_whitespace_is_never_part_of_a_url(self):
        self.refused({"SUPABASE_URL": "https://a.example "}, "plain URL")

    def test_an_at_sign_would_break_the_list_delimiter(self):
        self.refused({"AUTH_REDIRECT_URIS": "prudent://a@b"}, "must not contain @")

    def test_a_redirect_entry_needs_a_scheme_and_a_target(self):
        for bad in ("callback", "prudent://", "://x", "prudent://ok,callback"):
            with self.subTest(value=bad):
                self.refused({"AUTH_REDIRECT_URIS": bad}, "AUTH_REDIRECT_URIS")

    def test_an_empty_list_entry_is_refused(self):
        for bad in ("prudent://a,", ",prudent://a", "prudent://a,,prudent://b"):
            with self.subTest(value=bad):
                self.refused({"AUTH_REDIRECT_URIS": bad}, "AUTH_REDIRECT_URIS")

    def test_a_derived_value_exported_as_something_else_is_refused_not_ignored(self):
        for name in ("SITE_URL", "CORS_ORIGINS", "AUTH_REDIRECT_URI"):
            with self.subTest(name=name):
                self.refused({name: "https://elsewhere.example.org"},
                             name + " is set to https://elsewhere.example.org", "derived from WEB_API_URL")


class TaskfileShape(unittest.TestCase):
    """What `deploy:cloudrun` hands gcloud, read from its text."""

    @classmethod
    def setUpClass(cls):
        text = (ROOT / "Taskfile.yml").read_text()
        start = text.index("\n  deploy:cloudrun:")
        end = text.index("\n  deploy:check-origin-config:")
        body = text[start:end]
        cls.body = body[body.index("    cmds:"):]  # the commands, not the prose of the summary

    def gcloud_call(self, subcommand):
        m = re.search(r"gcloud run %s .*?--quiet" % re.escape(subcommand), self.body, re.S)
        self.assertIsNotNone(m, "no `gcloud run %s` call" % subcommand)
        return m.group(0)

    def test_the_secrets_are_one_mounted_file_and_not_one_binding_each(self):
        # 88% of the billing account was Secret Manager, billed per version: nine bindings were nine
        # versions. A binding by name, or a read of one secret, returning is the regression.
        for forbidden in ("secretKeyRef", "gcloud secrets", "APP_DB=", "ADMIN_KEY",
                          "--update-secrets", "--remove-secrets", "--clear-secrets"):
            self.assertNotIn(forbidden, self.body)
        self.assertNotRegex(self.body, r"(?m)^\s*SECRETS=")
        self.assertIn('SERVICE_SECRETS_MOUNT="%s"' % SERVICE_MOUNT, self.body)
        self.assertIn('JOB_SECRETS_MOUNT="%s"' % JOB_MOUNT, self.body)

    def test_the_switch_is_one_set_secrets_call_on_each_of_the_job_and_the_service(self):
        # --set-secrets replaces the whole list, so one call drops the bindings an older deploy made
        # and adds the file together. Remove-then-add leaves a revision with no credentials.
        for where, call, mount in (("migration job", self.gcloud_call("jobs deploy"), "JOB_SECRETS_MOUNT"),
                                   ("service", self.gcloud_call("deploy"), "SERVICE_SECRETS_MOUNT")):
            with self.subTest(where=where):
                self.assertEqual(call.count("--set-secrets"), 1)
                self.assertIn('--set-secrets="${%s}"' % mount, call)
        self.assertEqual(len(re.findall(r"(?m)^\s*--set-secrets=", self.body)), 2)

    def test_a_redeploy_keeps_one_volume_because_each_call_clears_the_old_mounts(self):
        # Without it gcloud mounts a new volume and keeps the previous one in the template, so the
        # first deploy is right and every one after it holds two (ADR-179). In the same call: a
        # revision whose mounts were cleared on their own has no credentials.
        for where, call in (("migration job", self.gcloud_call("jobs deploy")),
                            ("service", self.gcloud_call("deploy"))):
            with self.subTest(where=where):
                self.assertEqual(len(re.findall(r"(?m)^\s*--clear-volume-mounts \\$", call)), 1)

    def test_each_resource_mounts_its_own_file_and_never_the_others(self):
        # The service must not be given the file that holds the DDL pair (#156), and the job must not be
        # given the one that holds APP_DB_*, which would put its datasource on the role that cannot do DDL.
        job, service = self.gcloud_call("jobs deploy"), self.gcloud_call("deploy")
        self.assertNotIn("JOB_SECRETS_MOUNT", service)
        self.assertNotIn("SERVICE_SECRETS_MOUNT", job)
        self.assertEqual(self.body.count("PRUDENT_SECRETS_MIGRATE:latest"), 1)
        self.assertEqual(self.body.count("PRUDENT_SECRETS:latest"), 1)

    def test_the_service_is_given_no_ddl_credential_anywhere_in_its_call(self):
        service = self.gcloud_call("deploy")
        for name in DDL:
            self.assertNotIn(name, service)
        self.assertNotIn("MIGRATE", service)

    def test_the_mount_is_where_quarkus_reads_it_from(self):
        # Quarkus loads $PWD/config/application.properties, and the native image's WORKDIR is /work/.
        dockerfile = (ROOT / "server/src/main/docker/Dockerfile.native-micro").read_text()
        self.assertRegex(dockerfile, r"(?m)^WORKDIR /work/?\s*$")
        for mount in (SERVICE_MOUNT, JOB_MOUNT):
            self.assertTrue(mount.startswith("/work/config/application.properties="))

    def test_the_one_name_is_the_same_everywhere_it_is_written(self):
        text = (ROOT / "Taskfile.yml").read_text()
        helper = (ROOT / "scripts/secret_bundle.sh").read_text()
        self.assertRegex(text, r"(?m)^      ZEN_SECRETS_NAME: PRUDENT_SECRETS$")
        self.assertRegex(helper, r"(?m)^SERVICE_NAME=PRUDENT_SECRETS$")
        self.assertRegex(helper, r"(?m)^MIGRATE_NAME=PRUDENT_SECRETS_MIGRATE$")
        self.assertIn("=PRUDENT_SECRETS:latest", self.body)
        self.assertIn("=PRUDENT_SECRETS_MIGRATE:latest", self.body)

    def test_the_bundle_is_read_before_anything_is_built_pushed_or_migrated(self):
        # Without this a key missing from the file boots with its value empty where there is a
        # default: no failure anywhere, and every admin call or jobs tick quietly refused.
        self.assertRegex(self.body, r"(?m)^        sh scripts/secret_bundle\.sh check$")  # bare: a failure stops
        check = self.body.index("sh scripts/secret_bundle.sh check")
        for later in ("task: deploy:check-origin-config", "task: build:web", "docker build",
                      "docker push", "gcloud run jobs deploy", "gcloud run deploy"):
            with self.subTest(later=later):
                self.assertLess(check, self.body.index(later))

    def test_the_runtime_login_reads_the_ddl_values_from_the_jobs_bundle_and_the_role_from_the_services(self):
        # The login runs as the DDL role, which only the job's bundle holds, and sets the password the
        # service's bundle gives zen_runtime: reading either from the wrong bundle fails the deploy.
        for key in ("DB_URL", "DB_USERNAME", "DB_PASSWORD"):
            self.assertIn("$(sh scripts/secret_bundle.sh get migrate %s)" % key, self.body)
        self.assertIn("$(sh scripts/secret_bundle.sh get service APP_DB_PASSWORD)", self.body)
        self.assertNotRegex(self.body, r"secret_bundle\.sh get (service )?DB_(USERNAME|PASSWORD)")

    def test_the_job_is_given_the_mail_placeholder_and_the_service_is_not(self):
        # The packaged image fails configuration validation without a value for the mail login (ADR-073),
        # and the job never sends mail, so it gets a placeholder and not the relay's real login.
        job, service = self.gcloud_call("jobs deploy"), self.gcloud_call("deploy")
        self.assertIn('--set-env-vars="${JOB_UNUSED_SMTP_USERNAME}"', job)
        self.assertIn('--set-env-vars="${JOB_UNUSED_SMTP_PASSWORD}"', job)
        self.assertIn('JOB_UNUSED_SMTP_USERNAME="SMTP_USERNAME=$(sh scripts/secret_bundle.sh placeholder)"', self.body)
        self.assertIn('JOB_UNUSED_SMTP_PASSWORD="SMTP_PASSWORD=$(sh scripts/secret_bundle.sh placeholder)"', self.body)
        self.assertNotIn("JOB_UNUSED", service)

    def test_the_job_is_no_longer_pointed_back_at_db_because_its_file_has_no_app_db(self):
        # ADR-154 gave the job APP_DB_USERNAME=${DB_USERNAME} and APP_DB_PASSWORD=${DB_PASSWORD}, because
        # the one shared file held the runtime role. Its own file holds none, so the datasource falls
        # back to DB_* by itself (SecretBundleConfigTest); the references would be dead weight and
        # a way to put the runtime role back.
        self.assertNotIn("JOB_DDL_ROLE", self.body)
        self.assertNotRegex(self.body, r'--set-env-vars="[^"]*APP_DB_')
        # (The runtime login's own `APP_DB_PASSWORD="${app_pass}"` is a shell assignment for one script.)

    def test_no_secret_is_named_on_either_command_line(self):
        for call in (self.gcloud_call("jobs deploy"), self.gcloud_call("deploy")):
            for name in SECRETS:
                self.assertNotIn("%s=" % name, call)

    def test_the_job_and_the_service_both_get_all_the_public_values_as_literals(self):
        # The five of #166 and the three mail values of ADR-073: the packaged image fails config
        # validation without any of them, on the job as on the service.
        for where, call in (("migration job", self.gcloud_call("jobs deploy")), ("service", self.gcloud_call("deploy"))):
            for name in PUBLIC + MAIL:
                with self.subTest(where=where, name=name):
                    self.assertRegex(call, r'--set-env-vars="(\^@\^)?%s=\$\{%s\}"' % (name, name))

    def test_the_comma_list_has_its_own_delimiter_and_no_other_value_does(self):
        for call in (self.gcloud_call("jobs deploy"), self.gcloud_call("deploy")):
            self.assertIn('--set-env-vars="^@^AUTH_REDIRECT_URIS=${AUTH_REDIRECT_URIS}"', call)
            for name in PUBLIC[:-1]:
                self.assertNotIn("^@^%s=" % name, call)

    def test_the_public_values_come_from_the_checked_script_before_the_build(self):
        # Once in the preflight (before ten minutes of build) and once where the values are used.
        self.assertGreaterEqual(self.body.count(". scripts/public_config.sh"), 2)
        self.assertLess(self.body.index(". scripts/public_config.sh"), self.body.index("task: build:web"))


if __name__ == "__main__":
    unittest.main()
