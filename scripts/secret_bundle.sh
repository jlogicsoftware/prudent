#!/bin/sh
# Prudent's TWO Secret Manager secrets, read through jZen's `scripts/zen-secrets.py` (ADR-154, ADR-172).
#
#   secret_bundle.sh check                 both bundles: every required key present, no forbidden key
#                                          present, DB_URL the same in both; fail naming keys, never values
#   secret_bundle.sh check service|migrate  the same for one bundle (the DB_URL comparison needs both)
#   secret_bundle.sh get service|migrate KEY  print one value, no trailing newline, and nothing else
#   secret_bundle.sh set service|migrate KEY  read one value from STDIN, add it to that bundle and destroy
#                                          the older versions (creates the bundle on the first call)
#   secret_bundle.sh bundle service|migrate  build that bundle once from per-key secrets named like its
#                                          keys (the move from one secret per key); deletes nothing
#   secret_bundle.sh keys service|migrate  print that bundle's required key names, one per line
#   secret_bundle.sh forbidden service|migrate  print the key names that bundle must NOT hold
#   secret_bundle.sh name service|migrate  print that bundle's secret name
#   secret_bundle.sh placeholder           print the value the migration job is given for the mail login
#
# `keys`, `forbidden`, `name` and `placeholder` need no project and no jZen. The others need GCP_PROJECT.
# JZEN_DIR names the jZen checkout (default: the sibling ../jZen, the one the Taskfile's includes resolve).
#
# WHY TWO. The DDL role (DB_USERNAME, DB_PASSWORD) bypasses row-level security, and the running service
# has no use for it: the service connects as the least-privilege role (APP_DB_*), and only the migration
# job connects as the DDL role. One shared file handed the service the DDL pair as well, which undid the
# reason that role exists (jlogicsoftware/prudent#156). So the keys are split by who reads them:
#
#   service  PRUDENT_SECRETS          mounted on the service: no DDL key
#   migrate  PRUDENT_SECRETS_MIGRATE  mounted on the migration job: the DDL pair and the database address,
#                                     and NOTHING of the service's (above all not APP_DB_*: with them in its
#                                     file the job's datasource would open as the role that cannot do DDL)
#
# DB_URL is in both because both connect to the one database; `check` fails if the two disagree, since
# the runtime login (run as the DDL role against the migration bundle's address) and the service (the
# service bundle's address) would then be about two databases.
#
# WHY A WRAPPER AT ALL. jZen's `zen:secrets:check` holds the list of keys an application needs, and
# its list is not Prudent's: it requires SUPABASE_KEY, which Prudent passes as a plain variable
# (ADR-085), and does not require SUPABASE_SECRET_KEY, which Prudent cannot serve without (ADR-075).
# jZen's own summary says an application with different needs calls the script with `--require`
# and `--together`, and this is that call, written once so the deploy, the runtime login and the
# scheduler setup cannot name different lists. The parsing, the escaping and the refusals are all
# jZen's; nothing of the properties format is reimplemented here.
#
# REQUIRED INCLUDES THE APP_DB_* PAIR. They are optional in jZen's own default, because jZen's privilege
# split is optional. Prudent's is not: the runtime login sets APP_DB_PASSWORD on the zen_runtime role on
# every deploy, and a service bundle without the pair would not start (the datasource has no role).
#
# Nothing here prints a value except `get`, and `get` is only for a script that must hand a secret
# to something else (the runtime login, the scheduler header). Do not run it where output is logged.
set -eu

# THE LISTS. `keys` and `forbidden` print them and `verify:deploy` reads them from there, so no task
# spells them out again; test_secret_bundle.py compares the tests' own copies, the runbook's
# `bundle FROM=` lines and its delete loop against them, and fails when one differs.
#
# The names. The Taskfile passes the service one to jZen's `zen:secrets:*` (the include's
# ZEN_SECRETS_NAME) and mounts both, and test_secret_bundle.py fails if they disagree.
SERVICE_NAME=PRUDENT_SECRETS
MIGRATE_NAME=PRUDENT_SECRETS_MIGRATE
SERVICE_REQUIRED=DB_URL,APP_DB_USERNAME,APP_DB_PASSWORD,ZEN_JOBS_TRIGGER_TOKEN,SMTP_USERNAME,SMTP_PASSWORD,SUPABASE_SECRET_KEY
MIGRATE_REQUIRED=DB_URL,DB_USERNAME,DB_PASSWORD
# What a bundle must not hold. The service's file must not carry the DDL pair, and the job's file must
# carry none of the service's (DB_URL is shared and so is in neither list).
SERVICE_FORBIDDEN=DB_USERNAME,DB_PASSWORD
MIGRATE_FORBIDDEN=APP_DB_USERNAME,APP_DB_PASSWORD,ZEN_JOBS_TRIGGER_TOKEN,SMTP_USERNAME,SMTP_PASSWORD,SUPABASE_SECRET_KEY
# The mail login is a required secret of the SERVICE, and the packaged image fails configuration
# validation without a value for it on the job too (ADR-073). The job never sends mail, so it is given
# this, a value that is no credential, as a plain variable, instead of the real relay login.
JOB_PLACEHOLDER=unused-by-the-migration-job

usage() {
  echo "usage: secret_bundle.sh check [service|migrate] | get service|migrate KEY | set service|migrate KEY |" >&2
  echo "       bundle service|migrate | keys service|migrate | forbidden service|migrate |" >&2
  echo "       name service|migrate | placeholder" >&2
  exit 1
}

# Sets BUNDLE, REQUIRED and FORBIDDEN for the named bundle.
select_bundle() {
  case "${1:-}" in
    service) BUNDLE=$SERVICE_NAME; REQUIRED=$SERVICE_REQUIRED; FORBIDDEN=$SERVICE_FORBIDDEN ;;
    migrate) BUNDLE=$MIGRATE_NAME; REQUIRED=$MIGRATE_REQUIRED; FORBIDDEN=$MIGRATE_FORBIDDEN ;;
    *) echo "secret_bundle.sh: name the bundle, service or migrate." >&2; usage ;;
  esac
}

case "${1:-}" in
  # Before the project and jZen checks below: the lists are facts about Prudent, not about a bundle.
  keys) select_bundle "${2:-}"; echo "$REQUIRED" | tr ',' '\n'; exit 0 ;;
  forbidden) select_bundle "${2:-}"; echo "$FORBIDDEN" | tr ',' '\n'; exit 0 ;;
  # `verify:secrets` and the mounts ask for the names here, so the audit and the mount cannot name different ones.
  name) select_bundle "${2:-}"; echo "$BUNDLE"; exit 0 ;;
  placeholder) echo "$JOB_PLACEHOLDER"; exit 0 ;;
esac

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

# One bundle: required keys present (jZen's own check), then each forbidden key absent. `has` answers by
# its exit status alone and prints no value: 0 every key present, 1 one absent, 2 a read that failed.
check_one() { # service|migrate
  select_bundle "$1"
  python3 "$script" check --project="$GCP_PROJECT" --secret="$BUNDLE" --require="$REQUIRED" --together= || return 1
  found=
  for k in $(echo "$FORBIDDEN" | tr ',' ' '); do
    has_rc=0
    python3 "$script" has "$k" --project="$GCP_PROJECT" --secret="$BUNDLE" >/dev/null 2>&1 || has_rc=$?
    case "$has_rc" in
      0) found="$found $k" ;;
      1) ;;
      *) echo "secret_bundle.sh: could not read $BUNDLE to check that it lacks $k." >&2; return 1 ;;
    esac
  done
  if [ -n "$found" ]; then
    echo "secret_bundle.sh: $BUNDLE must not hold:$found (it belongs to the other bundle, see docs/persistent-environment.md)." >&2
    return 1
  fi
  echo "$BUNDLE holds none of the keys that belong to the other bundle"
}

case "${1:-}" in
  check)
    case "${2:-both}" in
      service|migrate) check_one "$2" ;;
      both)
        # Both are always checked, so one run names everything that is wrong.
        failed=0
        check_one service || failed=1
        check_one migrate || failed=1
        [ "$failed" -eq 0 ] || exit 1
        # Plain assignments, not `$(…)` inside a test: under `set -e` only a standalone assignment
        # stops the script when the read fails. Values are compared and never printed.
        a=$(python3 "$script" get DB_URL --project="$GCP_PROJECT" --secret="$SERVICE_NAME")
        b=$(python3 "$script" get DB_URL --project="$GCP_PROJECT" --secret="$MIGRATE_NAME")
        if [ "$a" != "$b" ]; then
          echo "secret_bundle.sh: DB_URL in $SERVICE_NAME is not the DB_URL in $MIGRATE_NAME; set the same value in both." >&2
          exit 1
        fi
        echo "DB_URL is the same in both bundles"
        ;;
      *) usage ;;
    esac
    ;;
  get)
    select_bundle "${2:-}"
    if [ -z "${3:-}" ]; then
      echo "usage: secret_bundle.sh get service|migrate KEY" >&2
      exit 1
    fi
    exec python3 "$script" get "$3" --project="$GCP_PROJECT" --secret="$BUNDLE"
    ;;
  set)
    # Not jZen's `task zen:secrets:set`: the include fixes ZEN_SECRETS_NAME to the service's secret and
    # nothing on the command line beats it, so the migration job's secret could not be written through it.
    # The value stays on stdin and goes straight to jZen's script, which refuses a newline or a `${`.
    select_bundle "${2:-}"
    if [ -z "${3:-}" ]; then
      echo "usage: secret_bundle.sh set service|migrate KEY   (the value is read from stdin)" >&2
      exit 1
    fi
    exec python3 "$script" set "$3" --project="$GCP_PROJECT" --secret="$BUNDLE"
    ;;
  bundle)
    # The keys come from this script's own list, so the move cannot name different ones. jZen's script
    # refuses to overwrite a bundle that exists and reads (never deletes) the per-key secrets.
    select_bundle "${2:-}"
    exec python3 "$script" bundle $(echo "$REQUIRED" | tr ',' ' ') --project="$GCP_PROJECT" --secret="$BUNDLE"
    ;;
  *) usage ;;
esac
