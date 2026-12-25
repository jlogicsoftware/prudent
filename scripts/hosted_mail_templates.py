#!/usr/bin/env python3
"""Compare, or bring, the hosted Supabase project's sign-up and recovery mail to the repository's.
Run by `task verify:mail-templates:hosted` (check) and `task deploy:mail-templates` (apply).

A hosted project does not read `supabase/config.toml`, so the templates in `supabase/templates/`
reach it only when somebody sends them, and nothing else notices when the two differ (the sibling
product `bugeater-quarkus` records exactly that: "nothing checks it"). The Management API's
`config/auth` endpoint carries the subject and body of each mail, so this reads them back.

  check   GET the project's auth config and fail, naming each field, when a subject or a body is not
          the repository's, when its Site URL is not a bare https origin or its Redirect URLs lack
          `prudent://auth-callback`, when the origin does not serve `/auth/confirm`, or when the project
          is not sending through the one relay (below). Changes nothing.
  apply   everything `check` asks EXCEPT the subjects and bodies FIRST, on what the project holds now (Site
          URL, Redirect URLs, the route, the sender and its relay), and no PATCH unless all pass; then
          PATCH the repository's subjects and bodies, GET again and run the comparison. A PATCH the API
          accepted but did not keep is a failure, not a success.

THE ORDER (ADR-170, jlogicsoftware/prudent#188). The templates link to `{{ .SiteURL }}/auth/confirm`.
The project's Site URL is what that placeholder renders, so the origin to ask is the one the project
holds: `apply` reads it, probes `/auth/confirm` there (`scripts/check_auth_confirm.py`) and refuses
to write a template while the route is a 404, or the web shell, or refuses the native return address,
or refuses a confirmation posted from that origin (ADR-188).
This cannot prove the route is deployed for good (a later rollback undoes it), and it cannot prove the
Site URL is the origin you meant: set `WEB_API_URL` to the service origin and a different Site URL is a
failure too. It proves only what the probe shows at the moment of the write, which is the moment a dead link
would otherwise be created.

THE SENDER (ADR-181, jlogicsoftware/prudent#186). Supabase's built-in sender delivers only to members of the
organisation and, since 3 June 2026, does not let a Free project change its templates, so a project with no custom
SMTP is a project whose mail is not Prudent's. The check fails when `smtp_host`, `smtp_user` or `smtp_admin_email`
is empty, or the sender name is not `Prudent`, or the project's host, port or address is not `SMTP_HOST`, `SMTP_PORT`
or `SMTP_FROM` (the values the service itself is deployed with, deploy/persistent.env): the dormancy warning and the
sign-in mail are then one relay to verify, not two. The three are required in both modes (ADR-182): without them the
question has no answer, and "ok" would claim one. It reads the login's NAME only to see that one is set, never the
password. It cannot prove the relay accepts the login or delivers: only a message does.

WHAT THE OUTPUT SHOWS. The sender's messages name a field and a variable, never the relay's host, port, address or
login. The other messages are not so careful: a Site URL problem prints the Site URL and `WEB_API_URL`, and an API
failure prints the project's reference. The token is never printed. Read the output before pasting it into an issue.

The same files the offline gate checks (`scripts/verify_mail_templates.py`) are the source: the
subject and `content_path` of every `[auth.email.template.*]` in `supabase/config.toml`. Only
`confirmation` and `recovery` are sent; adding another type means adding it to `FIELDS` here and
reading the API reference first.

Needs, from the environment (never written into the repository, ADR-021):
  SUPABASE_ACCESS_TOKEN   a personal access token, minted for the session and revoked afterwards
  SUPABASE_PROJECT_REF    the hosted project's reference
  SMTP_HOST, SMTP_PORT, SMTP_FROM   the relay the service is deployed with
Any of them missing or blank is exit 2 with the name of the variable, before any request: not a skipped check. For the
persistent environment `sh scripts/with_env_file.sh deploy/persistent.env task verify:mail-templates:hosted` supplies
the three and `WEB_API_URL`. `SUPABASE_API_URL` overrides the public API host (the tests point it at a local stub).
Optional: `WEB_API_URL`, the service origin the web bundle was compiled for; `ALLOW_INSECURE_SITE_URL=1` lets the
tests' stub serve over http and nothing else.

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


PRINTABLE = re.compile(r"^[!-~]+\Z")
# The API failures print the reference, so a token pasted here (`sbp_…`) must not get that far.
REFERENCE = re.compile(r"^[a-z0-9]+\Z")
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


SENDER_NAME = "Prudent"
# Management API field -> the variable that holds what the service is deployed with.
RELAY = {"smtp_host": "SMTP_HOST", "smtp_port": "SMTP_PORT", "smtp_admin_email": "SMTP_FROM"}


def sender_problems(have: dict) -> list:
    """What is wrong with the project's mail sender: built-in, unnamed, or not the relay the service uses.

    These messages name fields and environment variables, never a value: the host and the address are
    environment facts (ADR-021). `main` has already refused to run without every variable of `RELAY`.
    """
    out = []
    for field in ("smtp_host", "smtp_user", "smtp_admin_email"):
        if not (have.get(field) or "").strip():
            out.append(f"{field}: the project has none, so it still sends through Supabase's built-in sender "
                       "(members of the organisation only, and no template changes on the Free plan)")
    if (have.get("smtp_sender_name") or "").strip() != SENDER_NAME:
        out.append(f"smtp_sender_name: the project's sender name is not `{SENDER_NAME}`")
    for field, variable in RELAY.items():
        wanted_value = os.environ[variable].strip().lower()
        have_value = str(have.get(field) or "").strip().lower()
        # An empty host or address is already named above; an empty port is not, so it counts here.
        if field != "smtp_port" and not have_value:
            continue
        if have_value != wanted_value:
            out.append(f"{field}: the project's value is not {variable}, the relay the service sends the dormancy "
                       "warning through; the two mails would need two relays verified")
    return out


def route_problems(have: dict, problems: list) -> list:
    """The route probe, on the origin the links will name. Skipped (and said) when the origin is unusable."""
    site = (have.get("site_url") or "").strip()
    if problems and any(line.startswith("site_url") for line in problems):
        return ["/auth/confirm: not probed, the Site URL above is not usable as an origin"]
    ok, reason = serves(site, int(os.environ.get("ORIGIN_ATTEMPTS", "3")),
                        float(os.environ.get("ORIGIN_RETRY_SECONDS", "5")))
    return [] if ok else [f"at the Site URL: {reason}"]


def main() -> int:
    if len(sys.argv) < 2 or sys.argv[1] not in ("check", "apply"):
        print("Usage: hosted_mail_templates.py check|apply [REPO_ROOT]")
        return 2
    mode = sys.argv[1]
    root = Path(sys.argv[2]) if len(sys.argv) > 2 else Path(__file__).resolve().parent.parent
    missing = [name for name in ("SUPABASE_ACCESS_TOKEN", "SUPABASE_PROJECT_REF", *RELAY.values())
               if not os.environ.get(name, "").strip()]
    for name in missing:
        print(f"FAIL  {name} is not set; the hosted project cannot be compared without it")
    if missing:
        print("      Nothing was read or written. The SMTP_* values are the ones the service is deployed with; "
              "see docs/persistent-environment.md section 3.")
        return 2
    token, ref = os.environ["SUPABASE_ACCESS_TOKEN"].strip(), os.environ["SUPABASE_PROJECT_REF"].strip()
    for name, value, shape in (("SUPABASE_ACCESS_TOKEN", token, PRINTABLE), ("SUPABASE_PROJECT_REF", ref, REFERENCE)):
        # urllib refuses a line break itself, in a traceback that quotes the value: the token would be printed.
        if not shape.match(value):
            print(f"FAIL  {name} holds a character it cannot have (a space, a line break, or the other variable's "
                  "value); copy it again")
            return 2
    url = f"{os.environ.get('SUPABASE_API_URL', DEFAULT_API).rstrip('/')}/v1/projects/{ref}/config/auth"

    want = wanted(root)
    # Read before writing, in both modes: what the links will name, and whether it serves them.
    have = call("GET", url, token)
    unsafe = project_problems(have)
    unsafe += route_problems(have, unsafe)
    unsafe += sender_problems(have)
    if mode == "apply":
        if unsafe:
            for line in unsafe:
                print(f"FAIL  {line}")
            print("      Nothing was written: a template that links to a route that does not serve is a dead link in "
                  "every mail, and a project on Supabase's built-in sender cannot keep one.\n      Deploy the service "
                  "and set the project's custom SMTP first, see docs/persistent-environment.md section 3.")
            return 1
        call("PATCH", url, token, want)
        have = call("GET", url, token)
    drift = differences(want, have)
    for line in unsafe + drift:
        print(f"FAIL  {line}")
    if drift or unsafe:
        print("      Apply the templates with `task deploy:mail-templates` once the service serves /auth/confirm; "
              "the sender is set in the Supabase dashboard; see docs/persistent-environment.md section 3.")
        return 1
    print(f"ok    {len(FIELDS)} templates and subjects on the hosted project match supabase/templates/"
          + (" (written, then read back)" if mode == "apply" else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
