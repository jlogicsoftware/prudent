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
#
#   SMOKE_CLEANUP_SECONDS  how long each removal gets before it is killed and reported (default 60)
#   SMOKE_STOP_SECONDS     how long COMMAND gets to stop on SIGINT, SIGTERM or SIGHUP before it is
#                          killed, after which the cleanup runs (default 15)
#
# WHO HOLDS THE PORT is asked three ways, because each misses something: lsof (the pids), docker
# (containers that publish it) and a connection to it (anything else that answers).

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

cleanup_seconds=${SMOKE_CLEANUP_SECONDS:-60}
case "$cleanup_seconds" in '' | *[!0-9]*) say "SMOKE_CLEANUP_SECONDS must be a number, got '$cleanup_seconds'"; exit 64 ;; esac
stop_seconds=${SMOKE_STOP_SECONDS:-15}
case "$stop_seconds" in '' | *[!0-9]*) say "SMOKE_STOP_SECONDS must be a number, got '$stop_seconds'"; exit 64 ;; esac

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

# Names of the containers that publish the port on the host, one per line, empty when there are
# none; fails when docker did. lsof alone cannot be trusted with this: on Linux a user cannot see the
# sockets of a root-owned docker-proxy, and a container's port may be published with no listener
# process at all. Another run of this task that is still serving is exactly such a container.
publishers() {
  local out
  out=$(docker ps --format '{{.Names}}	{{.Ports}}' 2>&1) || {
    say "docker ps failed: $out"
    return 1
  }
  printf '%s\n' "$out" | awk -F '\t' -v needle=":$port->" 'index($2, needle) { print $1 }'
}

# True when something accepts a connection on the port, whoever it is. The last resort: it names
# nothing, but it sees what neither of the above can.
accepts() { (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; }

require_free_port() {
  local pids containers by=""
  if ! pids=$(listeners) || ! containers=$(publishers); then
    say "cannot tell whether port $port is free. Nothing was started or removed."
    exit 1
  fi
  [ -z "$pids" ] || by="pid(s) $(echo $pids)"
  [ -z "$containers" ] || by="${by:+$by; }container(s) $(echo $containers)"
  if [ -z "$by" ] && accepts; then
    by="a process that neither lsof nor docker can name"
  fi
  if [ -n "$by" ]; then
    say "port $port is already in use by $by. Nothing was started or removed."
    say "Stop it yourself, or choose another port (task test:native reads ZEN_SMOKE_PORT)."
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

# Runs a command, giving it $1 seconds, and writes its output to the file $2. A hung Docker daemon
# would otherwise hold the cleanup for ever, and the cleanup ignores interrupts so that it cannot be
# abandoned half-done. Whether the command still runs is asked of bash's job table and not of the
# PID, which is free for another process once the command has exited. Status 124: it was killed.
run_bounded() {
  local limit=$1 into=$2 deadline status=0
  shift 2
  deadline=$((SECONDS + limit))
  "$@" >"$into" 2>&1 &
  while [ -n "$(jobs -pr)" ]; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      kill -9 "$!" 2>/dev/null || true
      wait "$!" 2>/dev/null || true
      return 124
    fi
    sleep 0.1
  done
  wait "$!" || status=$?
  return "$status"
}

# Removes one thing, $2 being its name. A thing that is already gone is the state cleanup wants, and
# older Docker says so with a non-zero status. That is recognised by Docker's own wording AND this
# run's name in the message: one that merely contains "not found" (`context "x" not found`), or that
# names something else, is a failure.
remove() {
  local what=$1 name=$2 out status=0 into
  shift 2
  into=$(mktemp)
  run_bounded "$cleanup_seconds" "$into" "$@" || status=$?
  out=$(cat "$into")
  rm -f "$into"
  [ "$status" -ne 0 ] || return 0
  if [ "$status" -eq 124 ]; then
    say "could not remove $what: no answer from docker within ${cleanup_seconds}s"
    return 1
  fi
  case "$out" in
    *"$name"*)
      case "$out" in
        *"No such container"* | *"No such network"* | *"No such image"* | *"No such object"* | *"network $name not found"*)
          return 0 ;;
      esac ;;
  esac
  say "could not remove $what (status $status): $out"
  return 1
}

cleanup() {
  local failed=0
  # Containers first: a network or an image in use cannot be removed. Every step is attempted
  # whatever the one before it did, so one stuck container does not leave the rest behind.
  remove "container $SMOKE_APP" "$SMOKE_APP" docker rm -f "$SMOKE_APP" || failed=1
  remove "container $SMOKE_MIGRATE" "$SMOKE_MIGRATE" docker rm -f "$SMOKE_MIGRATE" || failed=1
  remove "container $SMOKE_DB" "$SMOKE_DB" docker rm -f "$SMOKE_DB" || failed=1
  remove "network $SMOKE_NET" "$SMOKE_NET" docker network rm "$SMOKE_NET" || failed=1
  remove "image $SMOKE_IMG" "$SMOKE_IMG" docker rmi "$SMOKE_IMG" || failed=1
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

child=

# Stops COMMAND's whole process group with signal $1, and kills it if it has not gone within
# SMOKE_STOP_SECONDS. Whether it still runs is asked of the job table, as in run_bounded.
stop_command() {
  [ -n "$child" ] && [ -n "$(jobs -pr)" ] || return 0
  local deadline=$((SECONDS + stop_seconds))
  kill "-$1" -- "-$child" 2>/dev/null || kill "-$1" "$child" 2>/dev/null || true
  while [ -n "$(jobs -pr)" ]; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      say "the command ignored $1 for ${stop_seconds}s; sending KILL"
      kill -9 -- "-$child" 2>/dev/null || kill -9 "$child" 2>/dev/null || true
      break
    fi
    sleep 0.1
  done
  wait "$child" 2>/dev/null || true
}

# A signal that reaches this script alone, from a CI timeout or a cancelled task, stops COMMAND and
# then runs the cleanup. COMMAND runs as a background job and the script waits for it: bash does not
# run a trap while it waits for a foreground command, so the signal would otherwise be held until
# the command had finished by itself, minutes later, and the cleanup would run only then.
on_signal() {
  trap '' INT TERM HUP
  say "$1 received; stopping the command"
  stop_command "$1"
  exit "$2"
}

trap on_exit EXIT
trap 'on_signal HUP 129' HUP
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM

say "run $SMOKE_RUN on port $port"
# Job control gives COMMAND a process group of its own, so that one signal reaches everything it
# started; a terminal's Ctrl-C reaches this script, which passes it on.
set -m
"$@" &
child=$!
status=0
wait "$child" || status=$?
exit "$status"
