#!/usr/bin/env bash
# Own the Docker resources and the host port of one `task test:native` run.
#
#   bash scripts/native_smoke.sh check PORT
#   bash scripts/native_smoke.sh run PORT -- COMMAND...
#
# `check` fails when PORT is held, naming the holder, and changes nothing; the task runs it before
# the native build, which takes minutes, so a taken port is found at once.
#
# `run` checks the port again, picks names for this run alone, exports them to COMMAND and runs it.
# When COMMAND ends, however it ends, it removes exactly what those names stand for: the three
# containers, the network and the image.
#
#   SMOKE_RUN SMOKE_PORT SMOKE_NET SMOKE_DB SMOKE_MIGRATE SMOKE_APP SMOKE_IMG
#
# WHY NAMES THAT BELONG TO ONE RUN. The names used to be fixed, so two runs from two checkouts or
# worktrees shared them, and the second one's first cleanup removed the first one's containers.
# Each name now carries this run's id, so a run can only ever touch what it created, and `docker
# run --name` / `docker network create` refuse a name that is somehow taken instead of sharing it.
# The port cannot be made unique without breaking the web bundle, which has it baked in at build
# time, so a taken port is refused (task test:native reads ZEN_SMOKE_PORT to choose another).
#
# WHY NOT `|| true`. A cleanup that fails leaves a container, a network or an image behind. That is
# said, and the task fails. "There was nothing to remove" is the one answer that is not a failure.
#
# Exit status: COMMAND's. When COMMAND succeeded and the cleanup did not, the status is 1.

set -euo pipefail

say() { echo "native_smoke: $*" >&2; }
usage() {
  say "usage: native_smoke.sh check PORT"
  say "       native_smoke.sh run PORT -- COMMAND..."
  exit 64
}

[ "$#" -ge 2 ] || usage
mode=$1
port=$2
shift 2
case "$port" in '' | *[!0-9]*) say "PORT must be a number, got '$port'"; exit 64 ;; esac

for tool in lsof docker; do
  command -v "$tool" >/dev/null || { say "'$tool' is required and not on PATH"; exit 1; }
done

# PIDs listening on the port, empty when there are none; fails when lsof itself did. lsof exits 1
# both for "nothing found" and for an error, and only an error says something. -w drops warnings
# (about file systems it cannot read), which would otherwise look like one.
listeners() {
  local out status=0
  out=$(lsof -w -nP -iTCP:"$port" -sTCP:LISTEN -t 2>&1) || status=$?
  if [ "$status" -eq 0 ]; then
    echo "$out"
  elif [ "$status" -ne 1 ] || [ -n "$out" ]; then
    say "lsof failed (status $status): $out"
    return 1
  fi
}

require_free_port() {
  local holders
  if ! holders=$(listeners); then
    say "cannot tell whether port $port is free. Nothing was started or removed."
    exit 1
  fi
  if [ -n "$holders" ]; then
    say "port $port is already in use by pid(s) $(echo $holders). Nothing was started or removed."
    say "Stop that process yourself, or choose another port (task test:native reads ZEN_SMOKE_PORT)."
    exit 1
  fi
}

if [ "$mode" = check ]; then
  [ "$#" -eq 0 ] || usage
  require_free_port
  exit 0
fi
[ "$mode" = run ] && [ "$#" -ge 2 ] && [ "$1" = "--" ] || usage
shift

# Removes one thing. A name that is already gone is the state cleanup wants, and older Docker says
# so with a non-zero status; any other refusal is a failure.
remove() {
  local what=$1 out status=0
  shift
  out=$("$@" 2>&1) || status=$?
  [ "$status" -ne 0 ] || return 0
  case "$out" in
    *"No such "* | *"not found"*) return 0 ;;
  esac
  say "could not remove $what (status $status): $out"
  return 1
}

cleanup() {
  local failed=0
  # Containers first: a network or an image in use cannot be removed. Every step is attempted
  # whatever the one before it did, so one stuck container does not leave the rest behind.
  remove "container $SMOKE_APP" docker rm -f "$SMOKE_APP" || failed=1
  remove "container $SMOKE_MIGRATE" docker rm -f "$SMOKE_MIGRATE" || failed=1
  remove "container $SMOKE_DB" docker rm -f "$SMOKE_DB" || failed=1
  remove "network $SMOKE_NET" docker network rm "$SMOKE_NET" || failed=1
  remove "image $SMOKE_IMG" docker rmi "$SMOKE_IMG" || failed=1
  [ "$failed" -eq 0 ] || say "CLEANUP INCOMPLETE: remove what is named above by hand (all carry the run id $SMOKE_RUN)."
  return "$failed"
}

on_exit() {
  local status=$?
  trap - EXIT
  # A second interrupt must not abandon the cleanup half-done, and neither must a message written
  # to a pipe whose reader has gone.
  trap '' INT TERM HUP PIPE
  if ! cleanup && [ "$status" -eq 0 ]; then status=1; fi
  exit "$status"
}

require_free_port

SMOKE_RUN="$(date +%s)-$$"
export SMOKE_RUN
export SMOKE_PORT="$port"
export SMOKE_NET="prudent-smoke-$SMOKE_RUN-net"
export SMOKE_DB="prudent-smoke-$SMOKE_RUN-db"
export SMOKE_MIGRATE="prudent-smoke-$SMOKE_RUN-migrate"
export SMOKE_APP="prudent-smoke-$SMOKE_RUN-app"
export SMOKE_IMG="prudent-native-smoke:$SMOKE_RUN"

trap on_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

say "run $SMOKE_RUN on port $port"
"$@"
