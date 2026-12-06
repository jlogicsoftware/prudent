#!/usr/bin/env python3
"""Prove that an origin serves the page the sign-up and recovery mail links to, or fail loudly.

    python3 scripts/check_auth_confirm.py ORIGIN        e.g. https://HOST (no path)

WHY THIS EXISTS (ADR-170, jlogicsoftware/prudent#188). The mail's link is
`{{ .SiteURL }}/auth/confirm?token_hash=…&type=…&next=…`. Until the application at that origin has
the route, `GET /auth/confirm` is a 404, and every mail sent with the template is a dead link — the
sibling product `bugeater-quarkus` met exactly that (its #496). Nothing else notices: the route has
no client of its own in Prudent, health answers 200, and the template check is offline. So the step
that makes the mail point at the route (`task deploy:mail-templates`) and the post-deploy check
(`task verify:deploy`) both run this first.

WHAT COUNTS AS "SERVES". A GET that carries a made-up hash and Prudent's own native return address
(`prudent://auth-callback`) answers:

  * 200, with `Referrer-Policy: no-referrer`, and
  * a body that is jZen's landing page (`<h1>Continue</h1>`) whose Continue link is exactly
    `prudent://auth-callback?token_hash=probe&type=signup`.

The probe spends nothing: jZen's landing GET does not send the hash to GoTrue (an email scanner may
fetch it), and nothing is mailed. A 200 alone is not enough, because the web shell answers 200 for
paths it does not know; the Continue link also proves the service's `AUTH_REDIRECT_URIS` holds the
native return address (an absent one is a 400 "This return address is not available", and a link that
reaches a return address the server refuses opens nothing).

Optional environment:
  ORIGIN_ATTEMPTS        tries before giving up (default 3). A service scaled to zero needs a cold start.
  ORIGIN_RETRY_SECONDS   pause between tries (default 5)

Exit 0 when it serves; exit 1 otherwise, with the reason on stdout. Redirects are not followed: a
redirect to another host is itself the answer to "does THIS origin serve". Stdlib only, 3.9 floor.
"""
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

NATIVE_RETURN = "prudent://auth-callback"
PROBE_HASH = "probe"
EXPECTED_CONTINUE = f'href="{NATIVE_RETURN}?token_hash={PROBE_HASH}&amp;type=signup"'


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def probe_url(origin: str) -> str:
    query = urllib.parse.urlencode({"token_hash": PROBE_HASH, "type": "signup", "next": NATIVE_RETURN})
    return f"{origin.rstrip('/')}/auth/confirm?{query}"


def fetch(origin: str, timeout: int = 20):
    """`(status, headers, body)`; a network failure is raised as `OSError` with its reason."""
    opener = urllib.request.build_opener(_NoRedirect)
    request = urllib.request.Request(probe_url(origin), headers={"Accept": "text/html"})
    try:
        with opener.open(request, timeout=timeout) as response:
            return response.status, response.headers, response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.headers, e.read().decode("utf-8", "replace")
    except urllib.error.URLError as e:
        raise OSError(str(e.reason)) from e


def verdict(status: int, headers, body: str):
    """`None` when the answer is jZen's landing for a hand-off to the app, else the reason it is not."""
    if status == 404:
        return ("answered 404: the application at this origin has no /auth/confirm, so a mail linking to it "
                "is a dead link. Deploy a build that holds it (jZenDev/jZen#154) before applying the templates")
    if status == 400 and "return address is not available" in body:
        return (f"answered 400, 'return address is not available': the service's AUTH_REDIRECT_URIS does not "
                f"hold `{NATIVE_RETURN}`, so the Continue link would open nothing")
    if status != 200:
        return f"answered {status}, not 200"
    if headers.get("Referrer-Policy") != "no-referrer":
        return "answered 200 without `Referrer-Policy: no-referrer`: this is not jZen's landing page"
    if "<h1>Continue</h1>" not in body or EXPECTED_CONTINUE not in body:
        return (f"answered 200 but not with jZen's landing page for `{NATIVE_RETURN}` (the web shell answers 200 "
                "for paths it does not know)")
    return None


def serves(origin: str, attempts: int, pause: float):
    """`(True, "")` or `(False, reason)` after up to `attempts` tries."""
    reason = ""
    for i in range(1, attempts + 1):
        try:
            reason = verdict(*fetch(origin))
        except OSError as e:
            reason = f"did not answer: {e}"
        if reason is None:
            return True, ""
        if i < attempts:
            time.sleep(pause)
    return False, reason


def main() -> int:
    origin = sys.argv[1] if len(sys.argv) > 1 else ""
    if not origin.startswith(("http://", "https://")):
        print("usage: check_auth_confirm.py ORIGIN   (starting with http:// or https://)", file=sys.stderr)
        return 1
    attempts = int(os.environ.get("ORIGIN_ATTEMPTS", "3"))
    pause = float(os.environ.get("ORIGIN_RETRY_SECONDS", "5"))
    ok, reason = serves(origin, attempts, pause)
    if ok:
        print(f"  ok    {origin.rstrip('/')}/auth/confirm serves the mail's landing page")
        return 0
    print(f"  FAIL  {origin.rstrip('/')}/auth/confirm {reason}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
