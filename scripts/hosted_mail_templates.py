#!/usr/bin/env python3
"""Compare, or bring, the hosted Supabase project's sign-up and recovery mail to the repository's.
Run by `task verify:mail-templates:hosted` (check) and `task deploy:mail-templates` (apply).

A hosted project does not read `supabase/config.toml`, so the templates in `supabase/templates/`
reach it only when somebody sends them, and nothing else notices when the two differ (the sibling
product `bugeater-quarkus` records exactly that: "nothing checks it"). The Management API's
`config/auth` endpoint carries the subject and body of each mail, so this reads them back.

  check   GET the project's auth config and fail, naming each field, when a subject or a body is not
          the repository's, when its Site URL is not a bare https origin or its Redirect URLs lack
          `prudent://auth-callback`, or when the origin does not serve `/auth/confirm`. Changes nothing.
  apply   the same three questions FIRST, on what the project holds now, and no PATCH unless all pass;
          then PATCH the repository's subjects and bodies, GET again and run the comparison. A PATCH
          the API accepted but did not keep is a failure, not a success.

THE ORDER (ADR-170, jlogicsoftware/prudent#188). The templates link to `{{ .SiteURL }}/auth/confirm`.
The project's Site URL is what that placeholder renders, so the origin to ask is the one the project
holds: `apply` reads it, probes `GET /auth/confirm` there (`scripts/check_auth_confirm.py`) and refuses
to write a template while the route is a 404, or the web shell, or refuses the native return address.
This cannot prove the route is deployed for good (a later rollback undoes it), and it cannot prove the
Site URL is the origin you meant: set `WEB_API_URL` to the service origin and a different Site URL is a
failure too. It proves only what a GET shows at the moment of the write, which is the moment a dead link
would otherwise be created.

The same files the offline gate checks (`scripts/verify_mail_templates.py`) are the source: the
subject and `content_path` of every `[auth.email.template.*]` in `supabase/config.toml`. Only
`confirmation` and `recovery` are sent; adding another type means adding it to `FIELDS` here and
reading the API reference first.

Needs, from the environment (never written into the repository, ADR-021):
  SUPABASE_ACCESS_TOKEN   a personal access token, minted for the session and revoked afterwards
  SUPABASE_PROJECT_REF    the hosted project's reference
Either missing is exit 2 with the name of the variable, not a skipped check. `SUPABASE_API_URL`
overrides the public API host (the tests point it at a local stub). Optional: `WEB_API_URL`, the
service origin the web bundle was compiled for (deploy/persistent.env holds it); `ALLOW_INSECURE_SITE_URL=1`
lets the tests' stub serve over http and nothing else.

Usage: hosted_mail_templates.py check|apply [REPO_ROOT]
Exit: 0 in sync (and, for apply, written); 1 differs or the API refused; 2 not configured.
Stdlib only, 3.9 floor.
"""
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from check_auth_confirm import NATIVE_RETURN, serves  # noqa: E402  (the one probe of the landing route)
from verify_mail_templates import CONFIG, sections  # noqa: E402  (the one parser of config.toml)

DEFAULT_API = "https://api.supabase.com"
# Mail type -> the two Management API fields that carry it. Names read from the API's published
# OpenAPI document (UpdateAuthConfigBody), 2026-10-30.
FIELDS = {
    "confirmation": ("mailer_subjects_confirmation", "mailer_templates_confirmation_content"),
    "recovery": ("mailer_subjects_recovery", "mailer_templates_recovery_content"),
}


def wanted(root: Path) -> dict:
    """`{api field: value}` the repository says the project should hold."""
    config = sections((root / CONFIG).read_text())
    out = {}
    for name, (subject_field, body_field) in FIELDS.items():
        if name not in config:
            raise SystemExit(f"{CONFIG} wires no [auth.email.template.{name}]")
        keys = config[name]
        out[subject_field] = keys["subject"]
        out[body_field] = (root / keys["content_path"]).read_text()
    return out


def call(method: str, url: str, token: str, body=None) -> dict:
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": f"Bearer {token}", "Content-Type": "application/json", "Accept": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read())
    except urllib.error.HTTPError as e:
        # Never print the response body: it can echo the project's configuration.
        raise SystemExit(f"FAIL  {method} {url.split('/v1/')[-1]} answered {e.code}"
                         + (" — the token is wrong or expired" if e.code in (401, 403) else ""))
    except urllib.error.URLError as e:
        raise SystemExit(f"FAIL  {method} {url} did not answer: {e.reason}")


def differences(want: dict, have: dict) -> list:
    out = []
    for field, value in want.items():
        if field not in have or have[field] is None:
            out.append(f"{field}: the project has no value (the API did not return it)")
        elif have[field].strip() != value.strip():
            out.append(f"{field}: the project's value differs from the repository's")
    return out


BARE_HTTPS_ORIGIN = re.compile(r"^https://[^/?#\s]+$")


def project_problems(have: dict) -> list:
    """What is wrong with the project's Site URL and Redirect URLs, as the templates will meet them."""
    out = []
    site = (have.get("site_url") or "").strip()
    insecure_ok = os.environ.get("ALLOW_INSECURE_SITE_URL") == "1" and site.startswith("http://")
    if not site:
        out.append("site_url: the project has none, so `{{ .SiteURL }}` renders empty and every link is broken")
    elif not (BARE_HTTPS_ORIGIN.match(site) or (insecure_ok and re.match(r"^http://[^/?#\s]+$", site))):
        out.append(f"site_url: `{site}` is not a bare https origin (scheme and host, no path, no trailing "
                   "slash); the templates append `/auth/confirm` to it")
    elif "supabase.co" in site.lower():
        out.append(f"site_url: `{site}` is the Supabase project's own host; it must be the application's origin")
    expected = os.environ.get("WEB_API_URL", "").strip().rstrip("/")
    if expected and site and site != expected:
        out.append(f"site_url: `{site}` is not the service origin `{expected}` (WEB_API_URL); every new link would name it")
    allowed = [u.strip() for u in (have.get("uri_allow_list") or "").split(",")]
    if NATIVE_RETURN not in allowed:
        out.append(f"uri_allow_list: the project's Redirect URLs lack `{NATIVE_RETURN}`; the native hand-off needs it "
                   "(jZen ADR-019) and GoTrue falls back to the Site URL without it")
    return out


def route_problems(have: dict, problems: list) -> list:
    """The route probe, on the origin the links will name. Skipped (and said) when the origin is unusable."""
    site = (have.get("site_url") or "").strip()
    if problems and any(line.startswith("site_url") for line in problems):
        return ["/auth/confirm: not probed, the Site URL above is not usable as an origin"]
    ok, reason = serves(site, int(os.environ.get("ORIGIN_ATTEMPTS", "3")),
                        float(os.environ.get("ORIGIN_RETRY_SECONDS", "5")))
    return [] if ok else [f"/auth/confirm at the Site URL {reason}"]


def main() -> int:
    if len(sys.argv) < 2 or sys.argv[1] not in ("check", "apply"):
        print("Usage: hosted_mail_templates.py check|apply [REPO_ROOT]")
        return 2
    mode = sys.argv[1]
    root = Path(sys.argv[2]) if len(sys.argv) > 2 else Path(__file__).resolve().parent.parent
    token, ref = os.environ.get("SUPABASE_ACCESS_TOKEN"), os.environ.get("SUPABASE_PROJECT_REF")
    for name, value in (("SUPABASE_ACCESS_TOKEN", token), ("SUPABASE_PROJECT_REF", ref)):
        if not value:
            print(f"FAIL  {name} is not set; the hosted project cannot be compared without it")
            return 2
    url = f"{os.environ.get('SUPABASE_API_URL', DEFAULT_API).rstrip('/')}/v1/projects/{ref}/config/auth"

    want = wanted(root)
    # Read before writing, in both modes: what the links will name, and whether it serves them.
    have = call("GET", url, token)
    unsafe = project_problems(have)
    unsafe += route_problems(have, unsafe)
    if mode == "apply":
        if unsafe:
            for line in unsafe:
                print(f"FAIL  {line}")
            print("      Nothing was written: a template that links to a route that does not serve is a dead link in "
                  "every mail.\n      Deploy the service first, see docs/persistent-environment.md section 3.")
            return 1
        call("PATCH", url, token, want)
        have = call("GET", url, token)
    drift = differences(want, have)
    for line in unsafe + drift:
        print(f"FAIL  {line}")
    if drift or unsafe:
        print("      Apply with `task deploy:mail-templates` once the service serves /auth/confirm; "
              "see docs/persistent-environment.md section 3.")
        return 1
    print(f"ok    {len(FIELDS)} templates and subjects on the hosted project match supabase/templates/"
          + (" (written, then read back)" if mode == "apply" else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
