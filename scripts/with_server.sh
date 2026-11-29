#!/usr/bin/env bash
# Start a server, wait until it is healthy, run a command against it, and stop that server.
#
#   bash scripts/with_server.sh PORT HEALTH_URL SERVER_COMMAND... -- COMMAND...
#
# SERVER_COMMAND must be the listening process itself (`java -jar ...`), not a wrapper that starts
# it as a child: the PID this script starts is the only thing it ever signals, and that PID has to
# be the one listening on PORT.
#
# WHY A SCRIPT AND NOT TASKFILE LINES. go-task runs its commands in its own shell, which has no
# `kill` ("unsupported builtin") and whose `$!` is not a process id. A server started there cannot
# be stopped by the task that started it.
#
# WHY THE PID AND NOTHING ELSE. Another checkout or worktree runs a server with the same command
# line, possibly on the same port. Matching by name, or signalling whatever holds the port, stops
# somebody else's server. So a port that is already taken is refused before anything starts.
#
# Exit status: COMMAND's. When COMMAND succeeded but the server had already died, could not be
# stopped, or the port stayed taken, the status is 1.
#
#   WITH_SERVER_READY_SECONDS  how long to wait for HEALTH_URL (default 60; the last probe may
#                              overrun it by its own 5s limit)
#   WITH_SERVER_STOP_SECONDS   how long SIGTERM gets before SIGKILL (default 15)

set -euo pipefail

say() { echo "with_server: $*" >&2; }
usage() { say "usage: with_server.sh PORT HEALTH_URL SERVER_COMMAND... -- COMMAND..."; exit 64; }

[ "$#" -ge 2 ] || usage
port=$1
health=$2
shift 2
server=()
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do server+=("$1"); shift; done
{ [ "${#server[@]}" -gt 0 ] && [ "$#" -ge 2 ]; } || usage
shift

ready_seconds=${WITH_SERVER_READY_SECONDS:-60}
stop_seconds=${WITH_SERVER_STOP_SECONDS:-15}

for tool in lsof curl; do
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
# True when the server this script started is one of them.
ours_is_listening() { lsof -w -nP -a -p "$pid" -iTCP:"$port" -sTCP:LISTEN -t >/dev/null; }
# True while the server runs. Asked of bash's own job table (the server is the only job) and not of
# the PID: once a dead server has been reaped its PID is free for any other process, which
# `kill -0` would then report as the server, and the next signal would hit it.
alive() { [ -n "$(jobs -pr)" ]; }

# True once the server has exited, false if it is still running after $1 seconds.
gone_within() {
  local left=$1
  while alive; do
    [ "$left" -gt 0 ] || return 1
    sleep 1
    left=$((left - 1))
  done
}

pid=

stop_server() {
  [ -n "$pid" ] || return 0
  local status=0 holders
  if ! alive; then
    wait "$pid" || status=$?
    say "the server (pid $pid) had already exited on its own, status $status"
    return 1
  fi
  # A failed signal is only a failure if the process is still there afterwards.
  kill "$pid" || say "could not send SIGTERM to the server (pid $pid)"
  if ! gone_within "$stop_seconds"; then
    say "the server (pid $pid) ignored SIGTERM for ${stop_seconds}s; sending SIGKILL"
    kill -9 "$pid" || say "could not send SIGKILL to the server (pid $pid)"
    if ! gone_within 5; then
      say "COULD NOT STOP the server: pid $pid is still running. Stop it by hand."
      return 1
    fi
  fi
  # Reaps it. The status is that of a process we signalled, so it says nothing.
  wait "$pid" || true
  if ! holders=$(listeners); then
    say "stopped the server (pid $pid), but could not check that port $port is free"
    return 1
  fi
  if [ -n "$holders" ]; then
    say "stopped the server (pid $pid), but port $port is still held by pid(s) $(echo $holders), which this run did not start and has not touched"
    return 1
  fi
  say "stopped the server (pid $pid); port $port is free"
}

on_exit() {
  local status=$?
  trap - EXIT
  # A second interrupt must not abandon the server half-stopped, and neither must a message written
  # to a pipe whose reader has gone (`| head`, an interrupted `tee`).
  trap '' INT TERM HUP PIPE
  if ! stop_server && [ "$status" -eq 0 ]; then status=1; fi
  exit "$status"
}

if ! holders=$(listeners); then
  say "cannot tell whether port $port is free. Nothing was started or stopped."
  exit 1
fi
if [ -n "$holders" ]; then
  say "port $port is already in use by pid(s) $(echo $holders). Nothing was started or stopped."
  say "Stop that process yourself, or choose another port (task test:e2e reads ZEN_APP_PORT)."
  exit 1
fi

trap on_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

"${server[@]}" &
pid=$!

# Healthy means: OUR process is the listener, and the URL answers. The URL alone would also be
# satisfied by another run's server that took the port after the check above.
# A probe has its own limit: a server that accepts and never answers would otherwise hold the first
# one for ever. The deadline is by the clock, since probes take different times.
deadline=$((SECONDS + ready_seconds))
until alive && ours_is_listening && curl -sf --max-time 5 -o /dev/null "$health"; do
  if ! alive; then say "the server exited before it became healthy on $health"; exit 1; fi
  if [ "$SECONDS" -ge "$deadline" ]; then say "the server did not become healthy on $health within ${ready_seconds}s"; exit 1; fi
  sleep 1
done

"$@"
