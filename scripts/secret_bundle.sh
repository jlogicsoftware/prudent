#!/bin/sh
# Prudent's one Secret Manager secret, read through jZen's `scripts/zen-secrets.py` (ADR-154).
#
#   secret_bundle.sh check       fail, naming every key the bundle lacks, never a value
#   secret_bundle.sh get KEY     print one value, no trailing newline, and nothing else
#   secret_bundle.sh keys        print the nine key names, one per line; needs no project and no jZen
#   secret_bundle.sh name        print the one secret's name; needs no project and no jZen
#
# Needs GCP_PROJECT. JZEN_DIR names the jZen checkout (default: the sibling ../jZen, the one the
# Taskfile's includes resolve).
#
# WHY A WRAPPER AT ALL. jZen's `zen:secrets:check` holds the list of keys an application needs, and
# its list is not Prudent's: it requires SUPABASE_KEY, which Prudent passes as a plain variable
# (ADR-085), and does not require SUPABASE_SECRET_KEY, which Prudent cannot serve without (ADR-075).
# jZen's own summary says an application with different needs calls the script with `--require`
# and `--together`, and this is that call, written once so the deploy, the runtime login and the
# scheduler setup cannot name different lists. The parsing, the escaping and the refusals are all
# jZen's; nothing of the properties format is reimplemented here.
#
# REQUIRED IS ALL NINE. The two APP_DB_* keys are optional in jZen's own default, because jZen's
# privilege split is optional. Prudent's is not: the runtime login sets APP_DB_PASSWORD on the
# zen_runtime role on every deploy, and a bundle without the pair would serve as the DDL role.
#
# Nothing here prints a value except `get`, and `get` is only for a script that must hand a secret
# to something else (the runtime login, the scheduler header). Do not run it where output is logged.
set -eu

# THE ONE LIST of the nine keys. `keys` prints it, and `verify:deploy` reads it from there, so no
# task spells it out again; test_secret_bundle.py compares the tests' own copies, the runbook's
# `bundle FROM=` and its delete loop against it, and fails when one differs.
#
# The one name. The Taskfile passes the same one to jZen's `zen:secrets:*` (the include's
# ZEN_SECRETS_NAME) and mounts it, and test_secret_bundle.py fails if the three disagree.
BUNDLE_NAME=PRUDENT_SECRETS
REQUIRED=DB_URL,DB_USERNAME,DB_PASSWORD,APP_DB_USERNAME,APP_DB_PASSWORD,ZEN_JOBS_TRIGGER_TOKEN,SMTP_USERNAME,SMTP_PASSWORD,SUPABASE_SECRET_KEY

if [ "${1:-}" = keys ]; then
  # Before the project and jZen checks below: the list is a fact about Prudent, not about a bundle.
  echo "$REQUIRED" | tr ',' '\n'
  exit 0
fi
if [ "${1:-}" = name ]; then
  # `verify:secrets` asks for the name here, so the audit and the mount cannot name different ones.
  echo "$BUNDLE_NAME"
  exit 0
fi

root=$(cd "$(dirname "$0")/.." && pwd)
jzen="${JZEN_DIR:-$root/../jZen}"
script="$jzen/scripts/zen-secrets.py"

if [ -z "${GCP_PROJECT:-}" ]; then
  echo "GCP_PROJECT is not set; secret_bundle.sh will not guess which project to read." >&2
  exit 1
fi
case "$GCP_PROJECT" in
  CHANGEME*)
    echo "GCP_PROJECT is the placeholder '$GCP_PROJECT'; set it to the real project id." >&2
    exit 1 ;;
esac
if [ ! -f "$script" ]; then
  echo "$script not found. The jZen checkout is older than f1ecc9a (jZen #318, the shared" >&2
  echo "zen:secrets:* tasks) or JZEN_DIR points elsewhere: run 'task zen:info'." >&2
  exit 1
fi

case "${1:-}" in
  check)
    exec python3 "$script" check --project="$GCP_PROJECT" --secret="$BUNDLE_NAME" \
      --require="$REQUIRED" --together=
    ;;
  get)
    if [ -z "${2:-}" ]; then
      echo "usage: secret_bundle.sh get KEY" >&2
      exit 1
    fi
    exec python3 "$script" get "$2" --project="$GCP_PROJECT" --secret="$BUNDLE_NAME"
    ;;
  *)
    echo "usage: secret_bundle.sh check | get KEY | keys | name" >&2
    exit 1 ;;
esac
