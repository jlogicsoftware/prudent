#!/usr/bin/env python3
"""Proof that the Taskfile's origin checks can fail, run through `task` itself.

scripts/test_check_origin_serves.py proves the probe script. This proves the glue around it, which
is where a later edit can quietly turn a failing check into a passing one while the probe's own
tests stay green: a discarded exit code, a dropped `fail=1`, a reordered URL resolution.

Every case runs the real task (`task verify:deploy`, `task deploy:accept-origin`,
`task deploy:check-origin-config`) against throwaway servers on 127.0.0.1 playing a Prudent, and a
stub `gcloud` that answers from environment variables, so nothing here touches a cloud. The failing
cases must fail. go-task wraps a failing script's exit code, so they assert "non-zero", not a number.

Run by `task test:deploy-origin`, which CI runs. Written to Python 3.9 like the other scripts.
"""

from __future__ import annotations

import os
import shutil
import socket
import stat
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LANDING = (b'<!doctype html><html><body><main><h1>Continue</h1>'
           b'<a class="continue" href="prudent://auth-callback?token_hash=probe&amp;type=signup">Continue</a>'
           b'</main></body></html>')
HEALTH = b'{"status":"ok","service":"prudent-server","timestampMs":"1"}'

_HELPER = str(Path(__file__).resolve().parent / "secret_bundle.sh")
# The value the migration job is given for the mail login, from the one place that owns it.
PLACEHOLDER = subprocess.run(["sh", _HELPER, "placeholder"], check=True, capture_output=True,
                             text=True).stdout.strip()

# What `gcloud` is made to say. Each is read from the environment of the task under test. The ORIGIN
# checks read no secret (#166), so a `secrets` call from them reaches nothing they should have made;
# the one `secrets` case below serves the two bundles to `verify:deploy`'s content check (ADR-172),
# which needs a project and a service name, and which `STUB_SERVICE_BUNDLE` and `STUB_MIGRATE_BUNDLE`
# override (set but empty is a bundle with nothing in it). Unset means the one right bundle.
GCLOUD_STUB = """#!/bin/sh
case "$1 $2" in
  "auth print-access-token") echo token ;;
  "secrets list")
    echo '[{"name":"projects/1/secrets/PRUDENT_SECRETS"},{"name":"projects/1/secrets/PRUDENT_SECRETS_MIGRATE"}]' ;;
  "secrets versions")
    case "$*" in
      *--secret=PRUDENT_SECRETS_MIGRATE*)
        if [ "${STUB_MIGRATE_BUNDLE+set}" = set ]; then printf '%s\n' "${STUB_MIGRATE_BUNDLE}"
        else printf 'DB_PASSWORD=ddl-password\nDB_URL=jdbc:postgresql://h:5432/postgres\nDB_USERNAME=ddl-user\n'; fi ;;
      *--secret=PRUDENT_SECRETS*)
        if [ "${STUB_SERVICE_BUNDLE+set}" = set ]; then printf '%s\n' "${STUB_SERVICE_BUNDLE}"
        else printf 'APP_DB_PASSWORD=rt-password\nAPP_DB_USERNAME=rt-user\nDB_URL=jdbc:postgresql://h:5432/postgres\nSMTP_PASSWORD=p\nSMTP_USERNAME=u\nSUPABASE_SECRET_KEY=sb_secret_x\nZEN_JOBS_TRIGGER_TOKEN=t\n'; fi ;;
      *) echo "stub gcloud: unexpected secret: $*" >&2; exit 99 ;;
    esac ;;
  "projects describe")
    [ -z "${STUB_FAIL_DESCRIBE:-}" ] || { echo "stub: describe failed" >&2; exit 1; }
    echo "${STUB_PROJECT_NUMBER:-}" ;;
  "scheduler jobs")
    [ -z "${STUB_NO_SCHEDULER:-}" ] || exit 1 ;;
  "run services")
    [ -z "${STUB_FAIL_RUN:-}" ] || { echo "stub: run describe failed" >&2; exit 1; }
    case "$*" in
      # The names of the secrets the service MOUNTS, one per line. Unset means the one right
      # answer, so only the cases about the mount have to say anything; set but empty means none.
      # The file name each volume's secret is given, and the directory the container mounts it in.
      *secret.items*) printf '%s\n' "${STUB_SERVICE_VOLPATH-application.properties}" ;;
      *volumeMounts*) printf '%s\n' "${STUB_SERVICE_MOUNT-/work/config}" ;;
      *--flatten=spec.template.spec.volumes*) printf '%s\n' "${STUB_SERVICE_VOLUMES-PRUDENT_SECRETS}" ;;
      *--flatten*) printf '%s\n' "${STUB_SERVICE_ENV:-}" ;;  # the NAME,VALUE lines of the env
      *) echo "${STUB_STATUS_URL:-}" ;;
    esac ;;
  "run jobs")
    # The migration job (ADR-154, ADR-172), the same four reads one level deeper. Unset means the one
    # right answer: ITS file (PRUDENT_SECRETS_MIGRATE) mounted where Quarkus reads it, and the mail
    # login given as the placeholder.
    [ -z "${STUB_FAIL_JOB:-}" ] || { echo "stub: job describe failed" >&2; exit 1; }
    case "$*" in
      *secret.items*) printf '%s\n' "${STUB_JOB_VOLPATH-application.properties}" ;;
      *volumeMounts*) printf '%s\n' "${STUB_JOB_MOUNT-/work/config}" ;;
      *--flatten=spec.template.spec.template.spec.volumes*) printf '%s\n' "${STUB_JOB_VOLUMES-PRUDENT_SECRETS_MIGRATE}" ;;
      *--flatten*)
        if [ "${STUB_JOB_ENV+set}" = set ]; then printf '%s\n' "${STUB_JOB_ENV}"
        else printf '%s\n' 'SMTP_USERNAME,@PLACEHOLDER@,' 'SMTP_PASSWORD,@PLACEHOLDER@,'; fi ;;
      *) echo "stub gcloud: unexpected jobs call: $*" >&2; exit 99 ;;
    esac ;;
  *) echo "stub gcloud: unexpected call: $*" >&2; exit 99 ;;
esac
""".replace("@PLACEHOLDER@", PLACEHOLDER)


PUBLIC = ("SUPABASE_URL", "SUPABASE_KEY", "SITE_URL", "CORS_ORIGINS", "AUTH_REDIRECT_URI", "AUTH_REDIRECT_URIS",
          "SMTP_HOST", "SMTP_PORT", "SMTP_FROM")
# The nine secrets, which live in the TWO mounted files and so must be NO variable of the service at all
# (ADR-154, ADR-172): not a reference to a Secret Manager secret, and not a literal. DB_USERNAME and
# DB_PASSWORD, the DDL pair, are the job's file alone.
# The lists are scripts/secret_bundle.sh's, the one owner; test_secret_bundle.py pins their contents.
SERVICE_BUNDLE_KEYS = tuple(subprocess.run(["sh", _HELPER, "keys", "service"], check=True,
                                           capture_output=True, text=True).stdout.split())
MIGRATE_BUNDLE_KEYS = tuple(subprocess.run(["sh", _HELPER, "keys", "migrate"], check=True,
                                           capture_output=True, text=True).stdout.split())
SECRET_KEYS = tuple(sorted(set(SERVICE_BUNDLE_KEYS) | set(MIGRATE_BUNDLE_KEYS)))
DDL_KEYS = ("DB_USERNAME", "DB_PASSWORD")


def service_env(site_url, secret=(), absent=(), plain=(), bound=()):
    """What `gcloud run services describe --flatten=...env[] --format=csv` prints for the service.

    One `NAME,VALUE,SECRET` line each. A variable that is a Secret Manager reference has no value
    of its own and names its secret in the third field (`NAME,,SECRET`); a plain one has a value and
    an empty third field. One in `absent` is not there at all; one in `secret` is a PUBLIC value
    bound as a reference (the wrong way round). One in `bound` is a SECRET key still bound as an
    environment variable, as an older deploy left it, and one in `plain` is a secret key held as a
    literal. A right service has neither: its secrets are the file it mounts."""
    values = {
        "SUPABASE_URL": "https://ref.supabase.co",
        "SUPABASE_KEY": "sb_publishable_testkey123",
        "SITE_URL": site_url,
        "CORS_ORIGINS": site_url,
        "AUTH_REDIRECT_URI": site_url + "/auth/callback",
        "AUTH_REDIRECT_URIS": '"prudent://auth-callback,other://x"',  # csv quotes a comma
        "SMTP_HOST": "smtp.example.org",
        "SMTP_PORT": "587",
        "SMTP_FROM": "noreply@prudent.example.org",
    }
    lines = ["ZEN_I18N_SUPPORTED," + '"en,uk,pl",']
    for name in PUBLIC:
        if name in absent:
            continue
        lines.append(name + (",," + name if name in secret else "," + values[name] + ","))
    for name in SECRET_KEYS:
        if name in bound:
            lines.append(name + ",," + name)
        elif name in plain:
            lines.append(name + ",literal-value,")
    return "\n".join(lines)


class Prudent(BaseHTTPRequestHandler):
    """The endpoints verify:deploy asserts, answering as a healthy Prudent."""

    def _answer(self, status, body=b"", headers=None):
        self.send_response(status)
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802 - http.server's naming
        routes = {
            "/api/v1/health": (200, HEALTH),
            "/api/v1/health/ready": (200, HEALTH),
            "/api/v1/records": (401, b""),
            "/": (200, b"<html></html>"),
            "/main.dart.wasm": (200, b"\0asm"),
            "/admin/": (200, b"<html></html>"),
        }
        if self.path.startswith("/auth/confirm"):
            # jZen's landing page for the probe of scripts/check_auth_confirm.py (ADR-170).
            self._answer(200, LANDING, {"Referrer-Policy": "no-referrer"})
            return
        status, body = routes.get(self.path, (404, b""))
        self._answer(status, body)

    def do_POST(self):  # noqa: N802
        length = int(self.headers.get("Content-Length") or 0)
        self.rfile.read(length)
        if self.path == "/api/v1/auth/confirm":
            self._answer(401, b'{"code":"invalid_or_expired"}')
            return
        self._answer(204 if self.path == "/api/v1/auth/restore-password" else 404)

    def log_message(self, *args):
        pass


class NoConfirmRoute(Prudent):
    """A Prudent whose build lacks /auth/confirm: the mail's link would be a 404."""

    def do_GET(self):  # noqa: N802
        if self.path.startswith("/auth/confirm"):
            self._answer(404)
        else:
            super().do_GET()


class NotReady(Prudent):
    """A Prudent that is up but cannot reach its database."""

    def do_GET(self):  # noqa: N802
        if self.path == "/api/v1/health/ready":
            self._answer(503, b"")
        else:
            super().do_GET()


class Elsewhere(Prudent):
    """A host that answers 200 as something that is not Prudent."""

    def do_GET(self):  # noqa: N802
        self._answer(200, b"hi")


class Server:
    def __init__(self, handler):
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.origin = f"http://127.0.0.1:{self.httpd.server_address[1]}"

    def __enter__(self):
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        return self

    def __exit__(self, *exc):
        self.httpd.shutdown()
        self.httpd.server_close()


def dead_origin():
    """An origin with nothing listening on it."""
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return f"http://127.0.0.1:{port}"


class TaskCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.task = shutil.which("task")
        cls.stubs = tempfile.mkdtemp(prefix="stub-gcloud-")
        stub = Path(cls.stubs) / "gcloud"
        stub.write_text(GCLOUD_STUB)
        stub.chmod(stub.stat().st_mode | stat.S_IXUSR)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.stubs, ignore_errors=True)

    def setUp(self):
        # Missing go-task must FAIL, not skip: a gate that skips itself is decoration.
        self.assertIsNotNone(self.task, "go-task ('task') is required to run these tests")

    def run_task(self, name, **env):
        base = {
            "PATH": self.stubs + os.pathsep + os.environ.get("PATH", ""),
            "HOME": os.environ.get("HOME", ""),
            # Failing probes must not wait out the retry schedule.
            "ORIGIN_ATTEMPTS": "1",
            "ORIGIN_RETRY_SECONDS": "0",
        }
        base.update({k: v for k, v in env.items() if v is not None})
        p = subprocess.run([self.task, name], cwd=ROOT, env=base, capture_output=True, text=True,
                           timeout=180)
        return p.returncode, p.stdout + p.stderr


class VerifyDeployOrigin(TaskCase):
    def test_web_api_url_alone_is_verified(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", WEB_API_URL=s.origin)
        self.assertEqual(rc, 0, out)
        self.assertIn("health names prudent-server", out)

    def test_a_service_that_is_up_but_cannot_reach_its_database_fails(self):
        with Server(NotReady) as s:
            rc, out = self.run_task("verify:deploy", WEB_API_URL=s.origin)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  ready (database) (expected 200, got 503)", out)

    def test_a_service_without_the_confirm_route_fails_by_name(self):
        with Server(NoConfirmRoute) as s:
            rc, out = self.run_task("verify:deploy", WEB_API_URL=s.origin)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("/auth/confirm answered 404", out)

    def test_a_service_with_the_confirm_route_says_so(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", WEB_API_URL=s.origin)
        self.assertEqual(rc, 0, out)
        self.assertIn("/auth/confirm serves the mail's landing page", out)

    def test_with_nothing_to_go_on_it_stops(self):
        rc, out = self.run_task("verify:deploy")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("Set SERVICE_URL, or WEB_API_URL", out)

    def test_service_url_alone_says_the_bundle_origin_is_unchecked(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", SERVICE_URL=s.origin)
        self.assertEqual(rc, 0, out)
        self.assertIn("SKIP  bundle origin", out)

    def test_a_good_alias_cannot_hide_a_bundle_origin_that_never_serves(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", SERVICE_URL=s.origin, WEB_API_URL=dead_origin())
        self.assertNotEqual(rc, 0, out)
        self.assertIn("does not answer as Prudent", out)

    def test_a_good_alias_cannot_hide_a_bundle_origin_that_is_something_else(self):
        with Server(Prudent) as s, Server(Elsewhere) as other:
            rc, out = self.run_task("verify:deploy", SERVICE_URL=s.origin, WEB_API_URL=other.origin)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("something else answers there", out)

    def test_the_same_origin_is_checked_once_not_probed_twice(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", SERVICE_URL=s.origin + "/", WEB_API_URL=s.origin)
        self.assertEqual(rc, 0, out)
        self.assertNotIn("answers as prudent-server", out)  # the separate probe's line
        self.assertIn("health names prudent-server", out)

    def test_a_host_that_is_not_prudent_fails_the_health_body_check(self):
        with Server(Elsewhere) as s:
            rc, out = self.run_task("verify:deploy", SERVICE_URL=s.origin, WEB_API_URL=s.origin)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  health names prudent-server", out)

    SERVICE = dict(GCP_PROJECT="p", GCP_REGION="r", SERVICE_NAME="svc")

    def test_the_bundle_origin_is_read_from_the_running_service_when_it_is_named(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", STUB_SERVICE_ENV=service_env(s.origin), **self.SERVICE)
        self.assertEqual(rc, 0, out)
        self.assertIn("taken from the running service's SITE_URL", out)
        self.assertIn("ok    SITE_URL of the running service is the bundle origin", out)

    def test_only_a_project_cannot_say_which_service_to_read(self):
        rc, out = self.run_task("verify:deploy", GCP_PROJECT="p")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("GCP_REGION and SERVICE_NAME are needed", out)

    def test_an_unreadable_service_stops_rather_than_guessing_the_origin(self):
        rc, out = self.run_task("verify:deploy", STUB_FAIL_RUN="1", **self.SERVICE)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("Could not read the configuration of svc", out)

    def test_a_site_url_that_is_still_a_secret_reference_stops_and_names_the_rebind(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", STUB_SERVICE_ENV=service_env(s.origin, secret=("SITE_URL",)),
                                    **self.SERVICE)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("no plain value", out)
        self.assertIn("persistent-environment.md", out)

    def test_a_service_without_a_site_url_stops(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", STUB_SERVICE_ENV=service_env(s.origin, absent=("SITE_URL",)),
                                    **self.SERVICE)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("no plain value", out)


class PublicConfigOnTheService(TaskCase):
    """verify:deploy asserts the public values of the RUNNING service are plain values and that its
    secrets are one mounted file and no variable (ADR-154), and that the service holds no DDL
    credential, as a variable or in the file it mounts (ADR-172, #156)."""

    SERVICE = dict(GCP_PROJECT="p", GCP_REGION="r", SERVICE_NAME="svc")

    def run_verify(self, origin, **kw):
        return self.run_task("verify:deploy", WEB_API_URL=origin, SERVICE_URL=origin, **self.SERVICE, **kw)

    def test_the_plain_values_pass(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin))
        self.assertEqual(rc, 0, out)
        for name in PUBLIC:
            self.assertIn(f"ok    {name} is a plain value", out)

    def test_each_value_that_is_still_a_secret_reference_fails_by_name(self):
        for name in PUBLIC:
            with self.subTest(name=name), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin, secret=(name,)))
                self.assertNotEqual(rc, 0, out)
                self.assertIn(f"FAIL  {name} is absent or still a Secret Manager reference", out)

    def test_a_service_holding_a_non_publishable_key_fails(self):
        for bad in ("eyJhbGciOiJIUzI1NiJ9.e30.sig", "sb_secret_abc"):
            with self.subTest(value=bad), Server(Prudent) as s:
                env = service_env(s.origin).replace("sb_publishable_testkey123", bad)
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=env)
                self.assertNotEqual(rc, 0, out)
                self.assertIn("FAIL  SUPABASE_KEY is not a publishable key", out)

    def test_a_service_whose_secrets_are_the_mounted_file_alone_passes(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin))
        self.assertEqual(rc, 0, out)
        self.assertIn("ok    no environment variable of the service is a Secret Manager reference", out)
        self.assertIn("ok    the service mounts PRUDENT_SECRETS, and only that", out)

    def test_a_secret_still_bound_as_an_environment_variable_fails_by_name(self):
        # What an older deploy left, or a hand edit: it keeps billing a version, and an environment
        # variable beats the file, so it also decides the value the service runs on.
        for name in SECRET_KEYS:
            with self.subTest(name=name), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin, bound=(name,)))
                self.assertNotEqual(rc, 0, out)
                self.assertRegex(out, rf"FAIL  still bound as Secret Manager environment variables on the service: .*\b{name}\b")

    def test_several_bound_secrets_are_all_named(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(
                s.origin, STUB_SERVICE_ENV=service_env(s.origin, bound=("DB_PASSWORD", "SMTP_PASSWORD")))
        self.assertNotEqual(rc, 0, out)
        self.assertRegex(out, r"FAIL  still bound .*on the service: .*DB_PASSWORD .*SMTP_PASSWORD")

    def test_a_secret_held_as_a_plain_variable_fails_by_name(self):
        # Readable by anyone who can describe the service, and it overrides the file.
        for name in SECRET_KEYS:
            with self.subTest(name=name), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin, plain=(name,)))
                self.assertNotEqual(rc, 0, out)
                self.assertRegex(out, rf"FAIL  {name}(, a DDL credential,)? is a plain environment variable of the service")

    def test_a_ddl_credential_on_the_service_is_called_one(self):
        # The point of #156: it is what a compromised service could use to bypass row-level security.
        for name in DDL_KEYS:
            with self.subTest(name=name), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin, plain=(name,)))
                self.assertNotEqual(rc, 0, out)
                self.assertIn(f"FAIL  {name}, a DDL credential, is a plain environment variable of the service", out)

    def test_a_ddl_credential_bound_as_a_secret_variable_of_the_service_fails_by_name(self):
        for name in DDL_KEYS:
            with self.subTest(name=name), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin, bound=(name,)))
                self.assertNotEqual(rc, 0, out)
                self.assertRegex(out, rf"FAIL  still bound as Secret Manager environment variables on the service: .*\b{name}\b")

    # ---- what the two mounted files hold, which no name can show (ADR-172)

    def test_right_bundles_are_reported_as_such(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin))
        self.assertEqual(rc, 0, out)
        self.assertIn("ok    the bundles hold the keys they should and none that belong to the other", out)

    def test_a_service_bundle_holding_the_ddl_pair_fails_by_name_even_when_no_variable_does(self):
        # The mounted FILE is where the DDL pair would hide: no variable of the service names it, and
        # every status check passes. Both keys are named, and no value is printed.
        bundle = "APP_DB_PASSWORD=rt-secret\nAPP_DB_USERNAME=rt-user\nDB_PASSWORD=ddl-secret\nDB_URL=jdbc:postgresql://h:5432/postgres\nDB_USERNAME=ddl-user\nSMTP_PASSWORD=p\nSMTP_USERNAME=u\nSUPABASE_SECRET_KEY=sb_secret_x\nZEN_JOBS_TRIGGER_TOKEN=t"
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_SERVICE_BUNDLE=bundle)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("PRUDENT_SECRETS must not hold: DB_USERNAME DB_PASSWORD", out)
        self.assertIn("FAIL  the bundles are not what the deploy requires", out)
        self.assertNotIn("ddl-secret", out)
        self.assertNotIn("ddl-user", out)

    def test_a_job_bundle_holding_a_service_key_fails_by_name(self):
        bundle = "APP_DB_USERNAME=rt-user\nDB_PASSWORD=ddl-secret\nDB_URL=jdbc:postgresql://h:5432/postgres\nDB_USERNAME=ddl-user"
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_MIGRATE_BUNDLE=bundle)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("PRUDENT_SECRETS_MIGRATE must not hold: APP_DB_USERNAME", out)

    def test_a_bundle_missing_a_key_fails_by_name(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin),
                                      STUB_MIGRATE_BUNDLE="DB_URL=jdbc:postgresql://h:5432/postgres\nDB_USERNAME=u")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("DB_PASSWORD", out)

    def test_a_db_url_that_differs_between_the_bundles_fails(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin),
                                      STUB_MIGRATE_BUNDLE="DB_PASSWORD=p\nDB_URL=jdbc:postgresql://other:5432/postgres\nDB_USERNAME=u")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("DB_URL in PRUDENT_SECRETS is not the DB_URL in PRUDENT_SECRETS_MIGRATE", out)
        self.assertNotIn("other:5432", out)

    def test_a_service_that_mounts_no_secret_fails(self):
        # No credentials, so it cannot start; the last good revision keeps serving, which is why a
        # deploy that did this would otherwise look fine.
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_SERVICE_VOLUMES="")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  the service mounts no secret", out)

    def test_a_service_that_mounts_another_secret_or_more_than_one_fails(self):
        for volumes in ("ZEN_SECRETS", "PRUDENT_SECRETS\nZEN_SECRETS", "PRUDENT_SECRETS_MIGRATE"):
            with self.subTest(volumes=volumes), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin),
                                          STUB_SERVICE_VOLUMES=volumes)
                self.assertNotEqual(rc, 0, out)
                self.assertIn("not exactly PRUDENT_SECRETS", out)

    def test_the_secret_file_must_be_where_quarkus_reads_it(self):
        # Mounted under another directory or file name, the application reads no credentials, and
        # the last good revision keeps serving. The name of the secret alone would not show it.
        for kw in (dict(STUB_SERVICE_VOLPATH="secrets.properties"), dict(STUB_SERVICE_MOUNT="/secrets"),
                   dict(STUB_SERVICE_VOLPATH=""), dict(STUB_SERVICE_MOUNT="")):
            with self.subTest(**kw), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), **kw)
                self.assertNotEqual(rc, 0, out)
                self.assertIn("FAIL  the service mounts it as file", out)
                self.assertIn("not application.properties in /work/config", out)

    def test_a_right_service_reports_where_it_mounts_the_file(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin))
        self.assertEqual(rc, 0, out)
        self.assertIn("ok    the service mounts it at /work/config/application.properties", out)

    # ---- the migration job holds ITS OWN file, the one with the DDL pair (ADR-172)

    def test_a_right_migration_job_passes(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin))
        self.assertEqual(rc, 0, out)
        for line in ("ok    no environment variable of the migration job is a Secret Manager reference",
                     "ok    the migration job mounts PRUDENT_SECRETS_MIGRATE, and only that",
                     "ok    the migration job mounts it at /work/config/application.properties",
                     "ok    SMTP_USERNAME of the migration job is the placeholder, no credential",
                     "ok    SMTP_PASSWORD of the migration job is the placeholder, no credential"):
            self.assertIn(line, out)

    def test_a_job_with_a_secret_still_bound_as_a_variable_fails_by_name(self):
        env = f"DB_PASSWORD,,DB_PASSWORD\nSMTP_USERNAME,{PLACEHOLDER},\nSMTP_PASSWORD,{PLACEHOLDER},"
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_JOB_ENV=env)
        self.assertNotEqual(rc, 0, out)
        self.assertRegex(out, r"FAIL  still bound .*on the migration job: .*DB_PASSWORD")

    def test_a_job_holding_a_secret_as_a_plain_variable_fails_by_name(self):
        env = f"DB_URL,jdbc:postgresql://h/db,\nSMTP_USERNAME,{PLACEHOLDER},\nSMTP_PASSWORD,{PLACEHOLDER},"
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_JOB_ENV=env)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  DB_URL is a plain environment variable of the migration job", out)

    def test_a_job_given_the_runtime_role_as_variables_fails(self):
        # The trap of #343, from the other side: APP_DB_* on the job would put its datasource on the
        # role that cannot do DDL, and a literal one is a credential in configuration.
        for name in ("APP_DB_USERNAME", "APP_DB_PASSWORD"):
            env = f"{name},zen_runtime.ref,\nSMTP_USERNAME,{PLACEHOLDER},\nSMTP_PASSWORD,{PLACEHOLDER},"
            with self.subTest(name=name), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_JOB_ENV=env)
                self.assertNotEqual(rc, 0, out)
                self.assertIn(f"FAIL  {name} is a plain environment variable of the migration job", out)

    def test_a_job_with_the_real_mail_login_instead_of_the_placeholder_fails(self):
        env = f"SMTP_USERNAME,relay-user,\nSMTP_PASSWORD,{PLACEHOLDER},"
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_JOB_ENV=env)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  SMTP_USERNAME of the migration job is not the placeholder", out)
        self.assertNotIn("relay-user", out)

    def test_a_job_without_the_placeholders_fails_because_the_image_would_not_boot(self):
        for env in ("", f"SMTP_USERNAME,{PLACEHOLDER},"):
            with self.subTest(env=env), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_JOB_ENV=env)
                self.assertNotEqual(rc, 0, out)
                self.assertIn("is absent from the migration job", out)

    def test_a_job_that_mounts_the_services_bundle_fails(self):
        # With APP_DB_* in its file the job would open its datasource as zen_runtime and not migrate.
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_JOB_VOLUMES="PRUDENT_SECRETS")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  the migration job mounts PRUDENT_SECRETS, not exactly PRUDENT_SECRETS_MIGRATE", out)

    def test_a_job_that_mounts_nothing_or_the_file_in_the_wrong_place_fails(self):
        for kw, text in ((dict(STUB_JOB_VOLUMES=""), "FAIL  the migration job mounts no secret"),
                         (dict(STUB_JOB_VOLUMES="ZEN_SECRETS"), "FAIL  the migration job mounts ZEN_SECRETS"),
                         (dict(STUB_JOB_MOUNT="/secrets"), "FAIL  the migration job mounts it as file"),
                         (dict(STUB_JOB_VOLPATH="x.properties"), "FAIL  the migration job mounts it as file")):
            with self.subTest(**kw), Server(Prudent) as s:
                rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), **kw)
                self.assertNotEqual(rc, 0, out)
                self.assertIn(text, out)

    def test_a_job_that_cannot_be_read_fails_and_says_so(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin), STUB_FAIL_JOB="1")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  could not read the migration job svc-migrate", out)

    def test_a_value_that_is_absent_fails(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env(s.origin, absent=("CORS_ORIGINS",)))
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  CORS_ORIGINS is absent", out)

    def test_a_service_built_for_another_origin_fails_even_though_it_answers(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_SERVICE_ENV=service_env("https://elsewhere.example.org"))
        self.assertNotEqual(rc, 0, out)
        self.assertIn("FAIL  SITE_URL of the running service is the bundle origin", out)

    def test_an_unreadable_service_fails_when_the_origin_was_given(self):
        with Server(Prudent) as s:
            rc, out = self.run_verify(s.origin, STUB_FAIL_RUN="1")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("could not read the configuration of svc", out)

    def test_without_a_service_name_it_is_announced_as_skipped_never_silent(self):
        with Server(Prudent) as s:
            rc, out = self.run_task("verify:deploy", WEB_API_URL=s.origin, GCP_PROJECT="p", GCP_REGION="r")
        self.assertEqual(rc, 0, out)
        self.assertIn("SKIP  public configuration", out)


class AcceptOrigin(TaskCase):
    def test_a_serving_origin_is_named_and_the_alias_is_shown_as_one(self):
        with Server(Prudent) as s:
            rc, out = self.run_task(
                "deploy:accept-origin", WEB_API_URL=s.origin, GCP_PROJECT="p", GCP_REGION="r",
                SERVICE_NAME="svc", STUB_STATUS_URL="https://svc-abc-ew.a.run.app")
        self.assertEqual(rc, 0, out)
        self.assertIn("OPEN THAT ONE", out)
        self.assertIn("https://svc-abc-ew.a.run.app", out)
        self.assertIn(f"SERVICE_URL={s.origin} task verify:deploy", out)

    def test_an_unreadable_status_url_is_said_and_does_not_fail_a_deploy_that_passed(self):
        with Server(Prudent) as s:
            rc, out = self.run_task(
                "deploy:accept-origin", WEB_API_URL=s.origin, GCP_PROJECT="p", GCP_REGION="r",
                SERVICE_NAME="svc", STUB_FAIL_RUN="1")
        self.assertEqual(rc, 0, out)
        self.assertIn("status.url could not be read", out)

    def test_an_origin_that_never_serves_fails_the_deploy_and_names_both_ways_forward(self):
        rc, out = self.run_task("deploy:accept-origin", WEB_API_URL=dead_origin())
        self.assertNotEqual(rc, 0, out)
        self.assertIn("DEPLOY NOT ACCEPTED", out)
        self.assertIn("task verify:deploy", out)  # the cheap re-probe, before a rebuild
        self.assertIn("rebuild", out)

    def test_an_origin_that_is_something_else_fails_the_deploy(self):
        with Server(Elsewhere) as s:
            rc, out = self.run_task("deploy:accept-origin", WEB_API_URL=s.origin)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("DEPLOY NOT ACCEPTED", out)

    def test_without_web_api_url_it_refuses_to_pass(self):
        rc, out = self.run_task("deploy:accept-origin")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("WEB_API_URL is required", out)


class CheckOriginConfig(TaskCase):
    HOST = "https://svc-123.europe-west1.run.app"
    COMMON = dict(GCP_PROJECT="p", GCP_REGION="europe-west1", SERVICE_NAME="svc",
                  STUB_PROJECT_NUMBER="123")

    def test_the_deterministic_host_passes(self):
        rc, out = self.run_task("deploy:check-origin-config", WEB_API_URL=self.HOST, **self.COMMON)
        self.assertEqual(rc, 0, out)
        self.assertIn("deterministic Cloud Run host", out)

    def test_it_reads_no_secret(self):
        # The stub has no `secrets` case: a call to one exits 99 and fails the task. Passing here is
        # what proves SITE_URL is no longer read from Secret Manager (#166).
        rc, out = self.run_task("deploy:check-origin-config", WEB_API_URL=self.HOST + "/", **self.COMMON)
        self.assertEqual(rc, 0, out)
        self.assertNotIn("unexpected call", out)

    def test_any_other_host_fails_before_the_build_and_says_which_one_is_right(self):
        wrong = "https://svc-999.europe-west1.run.app"
        rc, out = self.run_task("deploy:check-origin-config", WEB_API_URL=wrong, **self.COMMON)
        self.assertNotEqual(rc, 0, out)
        self.assertIn(f"Cloud Run serves this service on {self.HOST}", out)

    def test_another_origin_needs_an_explicit_override(self):
        other = "https://prudent.example.org"
        rc, out = self.run_task("deploy:check-origin-config", WEB_API_URL=other,
                                WEB_API_URL_ALLOW_OTHER="1", **self.COMMON)
        self.assertEqual(rc, 0, out)
        self.assertIn("NOTE  WEB_API_URL is not the deterministic Cloud Run host", out)

    def test_an_unreadable_project_number_fails(self):
        rc, out = self.run_task("deploy:check-origin-config", WEB_API_URL=self.HOST,
                                STUB_FAIL_DESCRIBE="1", **self.COMMON)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("Could not read the project number", out)

    def test_a_missing_variable_is_named(self):
        rc, out = self.run_task("deploy:check-origin-config", WEB_API_URL=self.HOST)
        self.assertNotEqual(rc, 0, out)
        self.assertIn("MISSING: GCP_PROJECT", out)


if __name__ == "__main__":
    unittest.main()
