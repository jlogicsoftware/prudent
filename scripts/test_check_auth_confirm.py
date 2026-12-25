#!/usr/bin/env python3
"""Proves scripts/check_auth_confirm.py can fail. Run by `task verify:mail-templates`.

Each test points the probe at a local server that answers in one way a service can: with the route,
without it, with a web shell that says 200 to everything, with the route but without the native
return address, and so on. A probe that passed them all would be decoration.
"""
import os
import socket
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from landing_stub import (Landing, NoReferrerPolicy, NoRoute, RefusesBrowser, RefusesNativeReturn,  # noqa: E402
                          Redirects, Server, Shell)

SCRIPT = Path(__file__).resolve().parent / "check_auth_confirm.py"


def run(origin):
    env = {"PATH": os.environ["PATH"], "ORIGIN_ATTEMPTS": "1", "ORIGIN_RETRY_SECONDS": "0"}
    return subprocess.run([sys.executable, "-I", str(SCRIPT), origin], capture_output=True, text=True, env=env)


class Probe(unittest.TestCase):
    def fails_with(self, handler, text):
        with Server(handler) as s:
            r = run(s.origin)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("FAIL", r.stdout)
        self.assertIn(text, r.stdout)

    def test_a_service_with_the_route_passes_and_the_probe_spends_nothing_it_names(self):
        Landing.hits = []
        try:
            with Server(Landing) as s:
                r = run(s.origin)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertEqual(len(Landing.hits), 1)
            # A made-up hash, never a real one, and the native return address the mail will carry.
            self.assertIn("token_hash=probe", Landing.hits[0])
            self.assertIn("next=prudent%3A%2F%2Fauth-callback", Landing.hits[0])
        finally:
            Landing.hits = None

    def test_the_confirmation_is_posted_as_a_browser_on_that_origin_would(self):
        Landing.posts = []
        try:
            with Server(Landing) as s:
                r = run(s.origin)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            (path, origin, body), = Landing.posts
            self.assertEqual((path, origin), ("/api/v1/auth/confirm", s.origin))
            self.assertIn('"tokenHash": "probe"', body)
        finally:
            Landing.posts = None

    def test_a_page_that_opens_while_its_button_is_refused_fails(self):
        self.fails_with(RefusesBrowser, "/api/v1/auth/confirm refused a confirmation from its own origin with 403")

    def test_a_confirmation_that_answers_anything_but_bad_link_fails(self):
        class IdentityDown(Landing):
            confirm_status, confirm_body = 503, '{"code":"service_unavailable"}'
        self.fails_with(IdentityDown, "answered 503, not 401")

    def test_a_missing_route_is_a_dead_link_and_says_so(self):
        self.fails_with(NoRoute, "answered 404")

    def test_a_web_shell_that_says_200_to_everything_is_not_the_route(self):
        self.fails_with(Shell, "without `Referrer-Policy: no-referrer`")

    def test_a_200_without_the_continue_link_is_not_the_route(self):
        class WrongBody(NoReferrerPolicy):
            reply_headers = {"Referrer-Policy": "no-referrer"}
            body = "<html><h1>Continue</h1></html>"
        self.fails_with(WrongBody, "not with jZen's landing page")

    def test_a_200_without_the_referrer_policy_is_not_the_route(self):
        self.fails_with(NoReferrerPolicy, "Referrer-Policy")

    def test_a_service_that_refuses_the_native_return_address_fails_by_name(self):
        self.fails_with(RefusesNativeReturn, "AUTH_REDIRECT_URIS")

    def test_a_redirect_is_not_followed_and_is_not_a_pass(self):
        self.fails_with(Redirects, "answered 302")

    def test_a_host_that_does_not_answer_fails(self):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        r = run(f"http://127.0.0.1:{port}")
        self.assertEqual(r.returncode, 1)
        self.assertIn("did not answer", r.stdout)

    def test_an_origin_without_a_scheme_is_refused(self):
        r = run("example.org")
        self.assertEqual(r.returncode, 1)
        self.assertIn("usage", r.stderr)


if __name__ == "__main__":
    unittest.main()
