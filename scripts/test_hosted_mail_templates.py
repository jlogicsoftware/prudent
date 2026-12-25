#!/usr/bin/env python3
"""Proves scripts/hosted_mail_templates.py can fail. Run by `task verify:mail-templates`, in CI.

Against a stub of the Management API's `config/auth` endpoint on a local port, never the real one:
the stub keeps whatever it is PATCHed (or, in one test, quietly does not), so each verdict the
script gives is checked against a project that is in sync, one that differs, one that lost the
write, and one that refuses the token. The origin a project's Site URL names is a second local
server (scripts/landing_stub.py), so the order rule of ADR-170 is proven too: no template is written
while that origin does not serve `/auth/confirm`.
"""
import json
import os
import socket
import subprocess
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "hosted_mail_templates.py"
sys.path.insert(0, str(REPO / "scripts"))
from hosted_mail_templates import wanted  # noqa: E402
from landing_stub import Landing, NoRoute, RefusesNativeReturn, Server, Shell  # noqa: E402

REF = "testprojectref"


class Project:
    """A stub hosted project: `state` is its auth config; `keeps` says whether a PATCH sticks."""

    def __init__(self, state, keeps=True, status=200):
        self.state, self.keeps, self.status, self.requests = dict(state), keeps, status, []
        project = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def reply(self, payload):
                body = json.dumps(payload).encode()
                self.send_response(project.status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                project.requests.append(("GET", self.path, self.headers.get("Authorization")))
                self.reply(project.state)

            def do_PATCH(self):
                project.requests.append(("PATCH", self.path, self.headers.get("Authorization")))
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if project.keeps:
                    project.state.update(body)
                self.reply(project.state)

        self.server = HTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"

    def __enter__(self):
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        return self

    def __exit__(self, *exc):
        self.server.shutdown()
        self.server.server_close()


def run(mode, project=None, env=None, **extra):
    environment = {"PATH": os.environ["PATH"], "ALLOW_INSECURE_SITE_URL": "1",
                   "ORIGIN_ATTEMPTS": "1", "ORIGIN_RETRY_SECONDS": "0", **SERVICE}
    if project:
        environment["SUPABASE_API_URL"] = project.url
    environment.update(env if env is not None else {"SUPABASE_ACCESS_TOKEN": "tok", "SUPABASE_PROJECT_REF": REF})
    environment.update(extra)
    environment = {k: v for k, v in environment.items() if v is not None}  # None unsets a variable
    return subprocess.run([sys.executable, "-I", str(SCRIPT), mode], capture_output=True, text=True, env=environment)


# A project on a custom relay, as the dashboard's SMTP settings leave it. `.invalid` and `.test` are the
# reserved names of ADR-021; nothing here is an environment fact. No smtp_pass: the check never reads it.
RELAY = {"smtp_host": "smtp.relay.invalid", "smtp_port": "587", "smtp_user": "relay-login",
         "smtp_admin_email": "noreply@mail.prudent.test", "smtp_sender_name": "Prudent"}
# The same relay as the service is deployed with it. Every run gets it unless the test says otherwise.
SERVICE = {"SMTP_HOST": "smtp.relay.invalid", "SMTP_PORT": "587", "SMTP_FROM": "noreply@mail.prudent.test"}


def hosted_project(want, origin, **overrides):
    """The state of a project whose Site URL is `origin`, whose Redirect URLs hold the native return and which sends through a relay."""
    state = dict(want, site_url=origin, uri_allow_list=f"{origin}/auth/callback,prudent://auth-callback", **RELAY)
    state.update(overrides)
    return state


class Hosted(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.site = Server(Landing)
        cls.site.__enter__()

    @classmethod
    def tearDownClass(cls):
        cls.site.__exit__()

    def setUp(self):
        self.want = wanted(REPO)

    def state(self, **overrides):
        return hosted_project(self.want, self.site.origin, **overrides)

    def test_in_sync_passes_and_changes_nothing(self):
        with Project(self.state()) as p:
            r = run("check", p)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertEqual([m for m, *_ in p.requests], ["GET"])
            self.assertEqual(p.requests[0][1], f"/v1/projects/{REF}/config/auth")
            self.assertEqual(p.requests[0][2], "Bearer tok")

    def test_a_different_body_fails_and_names_the_field(self):
        state = self.state(mailer_templates_recovery_content="<p>Supabase default</p>")
        with Project(state) as p:
            r = run("check", p)
            self.assertEqual(r.returncode, 1, r.stdout)
            self.assertIn("mailer_templates_recovery_content", r.stdout)
            self.assertNotIn("mailer_templates_confirmation_content", r.stdout)
            self.assertEqual([m for m, *_ in p.requests], ["GET"], "check must not write")

    def test_a_different_subject_fails(self):
        with Project(self.state(mailer_subjects_confirmation="Confirm Your Signup")) as p:
            r = run("check", p)
            self.assertEqual(r.returncode, 1)
            self.assertIn("mailer_subjects_confirmation", r.stdout)

    def test_a_field_the_api_did_not_return_fails(self):
        state = {k: v for k, v in self.state().items() if k != "mailer_subjects_recovery"}
        with Project(state) as p:
            r = run("check", p)
            self.assertEqual(r.returncode, 1)
            self.assertIn("mailer_subjects_recovery", r.stdout)

    def test_a_trailing_newline_is_not_a_difference(self):
        state = {k: v + "\n" for k, v in self.state().items()}
        with Project(state) as p:
            self.assertEqual(run("check", p).returncode, 0)

    def test_apply_writes_then_reads_back(self):
        with Project(self.state(mailer_templates_recovery_content="old")) as p:
            r = run("apply", p)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            # Read first (the order rule needs the Site URL), then write, then read back.
            self.assertEqual([m for m, *_ in p.requests], ["GET", "PATCH", "GET"])
            self.assertEqual(p.state["mailer_subjects_confirmation"], self.want["mailer_subjects_confirmation"])

    def test_apply_that_the_api_did_not_keep_fails(self):
        with Project(self.state(mailer_templates_confirmation_content="old"), keeps=False) as p:
            r = run("apply", p)
            self.assertEqual(r.returncode, 1, r.stdout)
            self.assertIn("mailer_templates_confirmation_content", r.stdout)

    # --- ADR-170: the route is deployed BEFORE the templates that point at it are applied -------------

    def refused(self, state, handler=None, **extra):
        """`apply` against `state`: it must fail, name the problem, and send no PATCH."""
        with Project(state) as p:
            r = run("apply", p, **extra)
            self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
            self.assertEqual([m for m, *_ in p.requests], ["GET"], "a refused apply must not write")
            self.assertIn("Nothing was written", r.stdout)
            return r.stdout

    def test_apply_refuses_while_the_site_url_has_no_route(self):
        with Server(NoRoute) as dead:
            out = self.refused(hosted_project(self.want, dead.origin))
        self.assertIn("answered 404", out)
        self.assertIn("dead link", out)

    def test_apply_refuses_while_the_site_url_serves_only_a_web_shell(self):
        with Server(Shell) as shell:
            out = self.refused(hosted_project(self.want, shell.origin))
        self.assertIn("at the Site URL: /auth/confirm ", out)

    def test_apply_refuses_while_the_service_lacks_the_native_return_address(self):
        with Server(RefusesNativeReturn) as s:
            out = self.refused(hosted_project(self.want, s.origin))
        self.assertIn("AUTH_REDIRECT_URIS", out)

    def test_apply_refuses_when_nothing_answers_at_the_site_url(self):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        out = self.refused(hosted_project(self.want, f"http://127.0.0.1:{port}"))
        self.assertIn("did not answer", out)

    def test_the_probe_reads_the_origin_the_project_holds_not_one_the_caller_names(self):
        Landing.hits = []
        try:
            with Server(NoRoute) as dead, Project(hosted_project(self.want, dead.origin)) as p:
                r = run("apply", p, WEB_API_URL=self.site.origin)
            self.assertEqual(r.returncode, 1, r.stdout)
            self.assertEqual(Landing.hits, [], "the good origin was probed in place of the project's Site URL")
        finally:
            Landing.hits = None

    def test_a_site_url_with_a_path_or_a_slash_is_refused(self):
        for site in (self.site.origin + "/", self.site.origin + "/app"):
            out = self.refused(self.state(site_url=site))
            self.assertIn("not a bare https origin", out)
            self.assertIn("not probed", out)

    def test_an_http_site_url_is_refused_without_the_test_switch(self):
        with Project(self.state()) as p:
            r = run("apply", p, ALLOW_INSECURE_SITE_URL="0")
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("not a bare https origin", r.stdout)

    def test_a_missing_site_url_is_refused(self):
        out = self.refused({k: v for k, v in self.state().items() if k != "site_url"})
        self.assertIn("site_url: the project has none", out)

    def test_the_supabase_host_is_never_the_site_url(self):
        out = self.refused(self.state(site_url="https://abcdefgh.supabase.co"))
        self.assertIn("the Supabase project's own host", out)

    def test_a_site_url_other_than_the_service_origin_is_refused(self):
        out = self.refused(self.state(), WEB_API_URL="https://prudent.example.org")
        self.assertIn("is not the service origin `https://prudent.example.org`", out)

    def test_a_project_without_the_native_return_address_is_refused(self):
        out = self.refused(self.state(uri_allow_list=f"{self.site.origin}/auth/callback"))
        self.assertIn("prudent://auth-callback", out)

    # --- ADR-181 (#186): the project sends through the relay the service is deployed with --------------------

    def test_a_project_on_the_built_in_sender_is_refused_by_both_modes(self):
        built_in = {k: None for k in RELAY}
        with Project(self.state(**built_in)) as p:
            r = run("check", p)
            self.assertEqual(r.returncode, 1, r.stdout)
            for field in ("smtp_host", "smtp_user", "smtp_admin_email", "smtp_sender_name"):
                self.assertIn(field, r.stdout)
            self.assertIn("built-in sender", r.stdout)
            self.assertEqual([m for m, *_ in p.requests], ["GET"])
        out = self.refused(self.state(**built_in))
        self.assertIn("custom SMTP", out)

    def test_a_missing_login_name_is_refused(self):
        out = self.refused(self.state(smtp_user=""))
        self.assertIn("smtp_user: the project has none", out)

    def test_another_sender_name_is_refused(self):
        out = self.refused(self.state(smtp_sender_name="Supabase Auth"))
        self.assertIn("smtp_sender_name", out)

    def test_the_relay_the_service_uses_passes_and_another_one_fails(self):
        same = {"SMTP_HOST": "SMTP.relay.invalid", "SMTP_PORT": "587", "SMTP_FROM": "NoReply@mail.prudent.test"}
        with Project(self.state()) as p:
            r = run("check", p, **same)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        for variable, other in (("SMTP_HOST", "smtp.other.invalid"), ("SMTP_PORT", "465"),
                                ("SMTP_FROM", "noreply@other.test")):
            with self.subTest(variable=variable), Project(self.state()) as p:
                r = run("check", p, **dict(same, **{variable: other}))
                self.assertEqual(r.returncode, 1, r.stdout)
                self.assertIn(variable, r.stdout)
                self.assertIn("two relays", r.stdout)

    def test_an_empty_port_is_a_mismatch_when_the_service_has_one(self):
        # The project's port was skipped silently when empty, so a project with no port passed beside a service that has one.
        with Project(self.state(smtp_port="")) as p:
            r = run("check", p, SMTP_PORT="587")
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("smtp_port", r.stdout)
        self.assertIn("SMTP_PORT", r.stdout)
        self.assertNotIn("587", r.stdout)

    # --- ADR-182: no value to compare with is a failure, not a skipped comparison ---------------------------

    def test_a_missing_or_blank_relay_variable_fails_both_modes_and_sends_nothing(self):
        for mode in ("check", "apply"):
            for variable in SERVICE:
                for how, value in (("missing", None), ("empty", ""), ("blank", "  ")):
                    with self.subTest(mode=mode, variable=variable, how=how), Project(self.state()) as p:
                        present = {k: v for k, v in SERVICE.items() if k != variable}
                        env = {"SUPABASE_ACCESS_TOKEN": "tok", "SUPABASE_PROJECT_REF": REF, variable: value}
                        r = run(mode, p, env=env)
                        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
                        self.assertIn(f"{variable} is not set", r.stdout)
                        for other, held in present.items():
                            self.assertNotIn(f"{other} is not set", r.stdout)
                            self.assertNotIn(held, r.stdout + r.stderr)
                        self.assertNotIn("ok ", r.stdout)
                        self.assertEqual(p.requests, [])

    def test_every_missing_variable_is_named_in_one_run(self):
        r = run("check", env=dict.fromkeys(SERVICE))
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        for variable in ("SUPABASE_ACCESS_TOKEN", "SUPABASE_PROJECT_REF", *SERVICE):
            self.assertIn(f"{variable} is not set", r.stdout)

    def test_the_committed_environment_file_supplies_the_relay(self):
        # The runbook's command: the loader must hand over all three, or it would send the owner to a failure.
        r = subprocess.run(["sh", str(REPO / "scripts" / "with_env_file.sh"), str(REPO / "deploy" / "persistent.env"),
                            sys.executable, "-I", str(SCRIPT), "check"],
                           capture_output=True, text=True, env={"PATH": os.environ["PATH"]})
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("SUPABASE_ACCESS_TOKEN is not set", r.stdout)
        self.assertNotIn("SMTP_HOST is not set", r.stdout)
        self.assertNotIn("SMTP_PORT is not set", r.stdout)
        self.assertNotIn("SMTP_FROM is not set", r.stdout)

    def test_the_output_names_no_host_address_or_login(self):
        with Project(self.state(smtp_host="smtp.relay.invalid", smtp_user="relay-login")) as p:
            r = run("check", p, SMTP_HOST="smtp.other.invalid", SMTP_FROM="noreply@other.test")
        self.assertEqual(r.returncode, 1, r.stdout)
        for value in ("smtp.relay.invalid", "smtp.other.invalid", "relay-login", "mail.prudent.test", "other.test"):
            self.assertNotIn(value, r.stdout + r.stderr)

    def test_check_fails_on_the_same_problems_and_still_writes_nothing(self):
        with Server(NoRoute) as dead, Project(hosted_project(self.want, dead.origin)) as p:
            r = run("check", p)
            self.assertEqual(r.returncode, 1, r.stdout)
            self.assertIn("answered 404", r.stdout)
            self.assertEqual([m for m, *_ in p.requests], ["GET"])

    def test_a_refused_token_fails_without_echoing_the_response(self):
        with Project({"secret": "do-not-print"}, status=401) as p:
            r = run("check", p)
            self.assertEqual(r.returncode, 1)
            self.assertIn("401", r.stdout + r.stderr)
            self.assertNotIn("do-not-print", r.stdout + r.stderr)

    def test_a_token_with_a_stray_line_ending_works_and_is_never_printed(self):
        with Project(self.state()) as p:
            r = run("check", p, SUPABASE_ACCESS_TOKEN="tok\r\n", SUPABASE_PROJECT_REF=REF + "\r")
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertEqual(p.requests[0][1:], (f"/v1/projects/{REF}/config/auth", "Bearer tok"))

    def test_a_malformed_token_or_reference_is_refused_without_being_printed(self):
        for variable in ("SUPABASE_ACCESS_TOKEN", "SUPABASE_PROJECT_REF"):
            for bad in ("FAKE1\nFAKE2", "FAKE1\rFAKE2", "FAKE1 FAKE2", "FAKE1\u2014FAKE2"):
                with self.subTest(variable=variable, bad=bad), Project(self.state()) as p:
                    r = run("check", p, **{variable: bad})
                    self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
                    self.assertIn(variable, r.stdout)
                    self.assertNotIn("FAKE", r.stdout + r.stderr)
                    self.assertEqual(p.requests, [])

    def test_a_token_put_in_the_reference_is_refused_without_being_printed(self):
        with Project(self.state(), status=401) as p:
            r = run("check", p, SUPABASE_ACCESS_TOKEN=REF, SUPABASE_PROJECT_REF="sbp_fake1")
            self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
            self.assertIn("SUPABASE_PROJECT_REF", r.stdout)
            self.assertNotIn("sbp_fake1", r.stdout + r.stderr)
            self.assertEqual(p.requests, [])

    def test_missing_token_is_not_a_skip(self):
        r = run("check", env={"SUPABASE_PROJECT_REF": REF})
        self.assertEqual(r.returncode, 2)
        self.assertIn("SUPABASE_ACCESS_TOKEN", r.stdout)

    def test_missing_reference_is_not_a_skip(self):
        r = run("check", env={"SUPABASE_ACCESS_TOKEN": "tok"})
        self.assertEqual(r.returncode, 2)
        self.assertIn("SUPABASE_PROJECT_REF", r.stdout)

    def test_unknown_mode_fails(self):
        self.assertEqual(run("delete").returncode, 2)


if __name__ == "__main__":
    unittest.main()
