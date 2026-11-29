#!/usr/bin/env python3
"""Proof that scripts/with_server.sh, which owns the server's life in `task test:e2e`, stops the
server it started and no other, and that a server it cannot account for is reported; and that the
task built on it fails when either of its suites does.

The server is a small stand-in written below, listening on a free local port; no Java and no
container. The task cases run `task test:e2e` from a throwaway copy of the Taskfile, with stand-ins
for Supabase, Maven, Java and Dart. Run by `task test:with-server`, which CI runs. Needs go-task
and a jZen checkout (JZEN_DIR, else ../jZen of the main checkout). Written to Python 3.9 like the
other scripts.
"""

from __future__ import annotations

import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "with_server.sh"

# argv: port mode. Modes: ok, stubborn (ignores SIGTERM), exits (dies at once), silent (listens on
# nothing), mute (accepts and never answers), unhealthy (answers 503), usurped (a CHILD listens, so
# the URL answers but the started process is not the listener). Every instance records its PID, so a
# test can remove what a broken script left behind.
SERVER = r"""
import http.server, os, signal, socket, subprocess, sys, time
port, mode = int(sys.argv[1]), sys.argv[2]
with open(__file__ + ".pids", "a") as pids:
    print(os.getpid(), file=pids)
if mode == "exits":
    sys.exit(3)
if mode == "silent":
    time.sleep(60)
    sys.exit(0)
if mode == "mute":
    listener = socket.socket()
    listener.bind(("127.0.0.1", port))
    listener.listen(16)  # the kernel completes the connection; nothing ever reads it
    time.sleep(60)
    sys.exit(0)
if mode == "usurped":
    child = subprocess.Popen([sys.executable, __file__, str(port), "ok"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    open(__file__ + ".child", "w").write(str(child.pid))
    time.sleep(60)
    sys.exit(0)
if mode == "stubborn":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(503 if mode == "unhealthy" else 200)
        self.end_headers()
    def log_message(self, *args):
        pass
class Server(http.server.HTTPServer):
    def server_bind(self):  # HTTPServer's own resolves the host name, which can take seconds
        # As Java does, so that a port just freed can be bound again.
        self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.socket.bind(self.server_address)
Server(("127.0.0.1", port), Handler).serve_forever()
"""


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def listening(port):
    with socket.socket() as s:
        s.settimeout(0.5)
        return s.connect_ex(("127.0.0.1", port)) == 0


def wait_until(condition, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        if condition():
            return True
        time.sleep(0.05)
    return False


def running(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def executable(path, body):
    path.write_text(body)
    path.chmod(0o755)


class ServerCase(unittest.TestCase):
    def setUp(self):
        # A missing tool must FAIL, not skip: a gate that skips itself is decoration.
        for tool in ("bash", "curl", "lsof"):
            self.assertIsNotNone(shutil.which(tool), f"'{tool}' is required to run these tests")
        self.dir = Path(tempfile.mkdtemp(prefix="with-server-"))
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.server = self.dir / "server.py"
        self.server.write_text(textwrap.dedent(SERVER))
        self.marker = self.dir / "command-ran"
        self.output = self.dir / "output"
        self.addCleanup(self.kill_leftovers)  # runs before the directory is removed

    def kill_leftovers(self):
        pids = Path(str(self.server) + ".pids")
        for pid in (int(line) for line in pids.read_text().split()) if pids.exists() else ():
            command = subprocess.run(["ps", "-p", str(pid), "-o", "command="],
                                     capture_output=True, text=True).stdout
            if str(self.server) in command:  # still our stand-in, not a later owner of the PID
                os.kill(pid, signal.SIGKILL)

    def run_to_end(self, argv, env):
        # Into a file, not a pipe: a server a broken script leaves running would hold a pipe open.
        with self.output.open("w") as out:
            rc = subprocess.run(argv, stdout=out, stderr=subprocess.STDOUT, env=env,
                                timeout=60).returncode
        return rc, self.output.read_text()

    def interrupt(self, argv, sig, env):
        """Run argv until the marker appears, then signal its process group."""
        with self.output.open("w") as out:
            # Its own process group, signalled as a whole: what Ctrl-C and a cancelled CI job do.
            p = subprocess.Popen(argv, start_new_session=True, stdout=out,
                                 stderr=subprocess.STDOUT, env=env)
            try:
                self.assertTrue(wait_until(self.marker.exists, 30),
                                "the command never started: " + self.output.read_text())
                os.killpg(p.pid, sig)
                p.wait(timeout=30)
            finally:
                if p.poll() is None:
                    os.killpg(p.pid, signal.SIGKILL)
                    p.wait()
        return p.returncode, self.output.read_text()

    def other_server(self, port):
        """The same command line a run would start, as another checkout's server."""
        p = subprocess.Popen([sys.executable, str(self.server), str(port), "ok"])
        self.addCleanup(lambda: (p.kill(), p.wait()))
        self.assertTrue(wait_until(lambda: listening(port)), "the other server never listened")
        return p

    def started_pid(self, output):
        found = re.search(r"\(pid (\d+)\)", output)
        self.assertIsNotNone(found, output)
        return int(found.group(1))


class WithServer(ServerCase):
    def argv(self, port, mode="ok", command="exit 0"):
        return ["bash", str(SCRIPT), str(port), f"http://127.0.0.1:{port}/health",
                sys.executable, str(self.server), str(port), mode,
                "--", "sh", "-c", f"touch '{self.marker}'; {command}"]

    def environment(self, **env):
        return {**os.environ, "WITH_SERVER_READY_SECONDS": "10", "WITH_SERVER_STOP_SECONDS": "3",
                **env}

    def run_script(self, port, mode="ok", command="exit 0", **env):
        return self.run_to_end(self.argv(port, mode, command), self.environment(**env))

    def test_the_started_server_is_stopped_and_the_port_is_free(self):
        port = free_port()
        rc, out = self.run_script(port, command=f"curl -sf http://127.0.0.1:{port}/health")
        self.assertEqual(rc, 0, out)
        self.assertIn(f"port {port} is free", out)
        self.assertFalse(listening(port), out)
        self.assertFalse(running(self.started_pid(out)), out)
        self.assertNotIn("SIGKILL", out)

    def test_the_commands_exit_status_is_propagated_and_the_server_still_stopped(self):
        port = free_port()
        rc, out = self.run_script(port, command="exit 7")
        self.assertEqual(rc, 7, out)
        self.assertFalse(listening(port), out)

    def test_an_identical_server_on_another_port_survives(self):
        theirs, ours = free_port(), free_port()
        other = self.other_server(theirs)
        rc, out = self.run_script(ours)
        self.assertEqual(rc, 0, out)
        self.assertIsNone(other.poll(), "another run's server was stopped\n" + out)
        self.assertTrue(listening(theirs), out)

    def test_a_taken_port_is_refused_and_its_holder_left_running(self):
        port = free_port()
        holder = self.other_server(port)
        rc, out = self.run_script(port)
        self.assertEqual(rc, 1, out)
        self.assertIn(f"port {port} is already in use by pid(s) {holder.pid}", out)
        self.assertFalse(self.marker.exists(), "the command ran against somebody else's server")
        self.assertIsNone(holder.poll(), out)
        self.assertTrue(listening(port), out)

    def test_a_url_answered_by_another_process_is_not_ready(self):
        port = free_port()
        rc, out = self.run_script(port, mode="usurped", WITH_SERVER_READY_SECONDS="3")
        self.assertEqual(rc, 1, out)
        self.assertIn("did not become healthy", out)
        self.assertIn("which this run did not start and has not touched", out)
        self.assertFalse(self.marker.exists(), out)
        child = int(Path(str(self.server) + ".child").read_text())
        self.assertTrue(running(child), out)

    def test_a_server_that_exits_before_it_is_healthy_fails(self):
        rc, out = self.run_script(free_port(), mode="exits")
        self.assertEqual(rc, 1, out)
        self.assertIn("exited before it became healthy", out)
        self.assertIn("status 3", out)
        self.assertFalse(self.marker.exists(), out)

    def test_a_server_that_never_listens_is_stopped_and_fails(self):
        rc, out = self.run_script(free_port(), mode="silent", WITH_SERVER_READY_SECONDS="2")
        self.assertEqual(rc, 1, out)
        self.assertIn("did not become healthy", out)
        self.assertFalse(running(self.started_pid(out)), out)

    def test_a_server_that_never_answers_does_not_outlast_the_ready_limit(self):
        port = free_port()
        began = time.time()
        rc, out = self.run_script(port, mode="mute", WITH_SERVER_READY_SECONDS="3")
        self.assertEqual(rc, 1, out)
        self.assertIn("did not become healthy", out)
        self.assertLess(time.time() - began, 20, out)
        self.assertFalse(self.marker.exists(), out)
        self.assertFalse(listening(port), out)

    def test_a_server_that_answers_unhealthy_is_not_ready(self):
        port = free_port()
        rc, out = self.run_script(port, mode="unhealthy", WITH_SERVER_READY_SECONDS="2")
        self.assertEqual(rc, 1, out)
        self.assertIn("did not become healthy", out)
        self.assertFalse(self.marker.exists(), out)
        self.assertFalse(listening(port), out)

    def test_a_server_ignoring_sigterm_is_killed_and_it_is_said(self):
        port = free_port()
        rc, out = self.run_script(port, mode="stubborn", WITH_SERVER_STOP_SECONDS="1")
        self.assertEqual(rc, 0, out)
        self.assertIn("ignored SIGTERM for 1s; sending SIGKILL", out)
        self.assertFalse(listening(port), out)

    def test_a_closed_error_pipe_does_not_leave_a_stubborn_server_running(self):
        port = free_port()
        p = subprocess.Popen(self.argv(port, mode="stubborn"), stdout=subprocess.DEVNULL,
                             stderr=subprocess.PIPE,
                             env=self.environment(WITH_SERVER_STOP_SECONDS="1"))
        p.stderr.close()  # nobody reads: every message the script writes now meets a broken pipe
        p.wait(timeout=60)
        self.assertTrue(self.marker.exists())
        self.assertTrue(wait_until(lambda: not listening(port)))

    def test_a_server_that_died_during_the_run_fails_it(self):
        port = free_port()
        rc, out = self.run_script(port, command=f"kill -9 $(lsof -nP -iTCP:{port} -sTCP:LISTEN -t); sleep 1")
        self.assertEqual(rc, 1, out)
        self.assertIn("had already exited on its own", out)

    def broken_lsof(self, condition):
        """A PATH on which lsof fails whenever the shell condition holds."""
        bin_dir = self.dir / "bin"
        bin_dir.mkdir()
        executable(bin_dir / "lsof",
                   "#!/bin/sh\n"
                   f"if {condition}; then echo 'lsof: stand-in failure' >&2; exit 1; fi\n"
                   f"exec '{shutil.which('lsof')}' \"$@\"\n")
        return f"{bin_dir}{os.pathsep}{os.environ['PATH']}"

    def test_a_failing_lsof_is_not_read_as_a_free_port(self):
        rc, out = self.run_script(free_port(), PATH=self.broken_lsof("true"))
        self.assertEqual(rc, 1, out)
        self.assertIn("lsof: stand-in failure", out)
        self.assertIn("cannot tell whether port", out)
        self.assertFalse(self.marker.exists(), out)

    def test_a_port_that_cannot_be_checked_after_the_stop_fails_the_run(self):
        port = free_port()
        rc, out = self.run_script(port, PATH=self.broken_lsof(f"[ -e '{self.marker}' ]"))
        self.assertEqual(rc, 1, out)
        self.assertIn("could not check that port", out)
        self.assertNotIn(f"; port {port} is free", out)  # the message of a checked, freed port
        self.assertFalse(listening(port), out)

    def test_an_interrupted_run_stops_its_server(self):
        for sig, status in ((signal.SIGINT, 130), (signal.SIGTERM, 143)):
            with self.subTest(signal=sig.name):
                port = free_port()
                if self.marker.exists():
                    self.marker.unlink()
                rc, out = self.interrupt(self.argv(port, command="sleep 30"), sig,
                                         self.environment())
                self.assertEqual(rc, status, out)
                self.assertTrue(wait_until(lambda: not listening(port)), out)


def jzen_dir():
    if os.environ.get("JZEN_DIR"):
        return Path(os.environ["JZEN_DIR"])
    sibling = ROOT.parent / "jZen"
    if not (sibling / "Taskfile.app.yml").is_file():  # a git worktree: beside the main checkout
        common = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()
        sibling = Path(common).parent.parent / "jZen"
    if not (sibling / "Taskfile.app.yml").is_file():
        raise AssertionError("no jZen checkout found; set JZEN_DIR")
    return sibling


class ReleaseGateTask(ServerCase):
    """`task test:e2e` itself, in a throwaway tree where every tool it calls is a stand-in."""

    def setUp(self):
        super().setUp()
        self.assertIsNotNone(shutil.which("task"), "go-task ('task') is required to run these tests")
        self.tree = self.dir / "tree"
        for made in ("scripts", "server", "client", "tools/prudent_parity_server", "bin"):
            (self.tree / made).mkdir(parents=True)
        taskfile = (ROOT / "Taskfile.yml").read_text().replace("../jZen/", f"{jzen_dir()}/")
        (self.tree / "Taskfile.yml").write_text(taskfile)
        shutil.copy(SCRIPT, self.tree / "scripts")
        self.calls = self.dir / "dart-calls"
        self.calls.write_text("")
        executable(self.tree / "server" / "mvnw", "#!/bin/sh\nexit 0\n")
        executable(self.tree / "bin" / "supabase", textwrap.dedent("""\
            #!/bin/sh
            if [ "$*" = "status -o env" ]; then
              printf 'API_URL="http://127.0.0.1:1"\\nPUBLISHABLE_KEY="p"\\nSECRET_KEY="s"\\n'
            fi
            """))
        executable(self.tree / "bin" / "java", textwrap.dedent(f"""\
            #!/bin/sh
            for arg in "$@"; do
              case "$arg" in -Dquarkus.http.port=*) port=${{arg#*=}} ;; esac
            done
            exec '{sys.executable}' '{self.server}' "$port" ok
            """))
        # Like `dart test`, the slow one handles Ctrl-C and exits by itself.
        executable(self.tree / "bin" / "dart", textwrap.dedent(f"""\
            #!/bin/sh
            case "$PWD" in */prudent_parity_server) suite=parity ;; *) suite=e2e ;; esac
            [ "$1" = pub ] && exit 0
            echo "$suite $ZEN_API_URL" >> '{self.calls}'
            if [ "${{SLOW_SUITE:-}}" = "$suite" ]; then
              trap 'exit 1' INT
              touch '{self.marker}'
              sleep 30
            fi
            [ "${{FAILING_SUITE:-}}" = "$suite" ] && exit 7
            exit 0
            """))
        self.port = free_port()

    def argv(self):
        return ["task", "-t", str(self.tree / "Taskfile.yml"), "-d", str(self.tree), "test:e2e"]

    def environment(self, **env):
        return {**os.environ, "PATH": f"{self.tree / 'bin'}{os.pathsep}{os.environ['PATH']}",
                "ZEN_APP_PORT": str(self.port), **env}

    def suites_run(self):
        return self.calls.read_text().splitlines()

    def both_suites(self):
        url = f"http://localhost:{self.port}"
        return [f"e2e {url}", f"parity {url}"]

    def test_two_passing_suites_pass_the_gate(self):
        rc, out = self.run_to_end(self.argv(), self.environment())
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.suites_run(), self.both_suites(), out)
        self.assertIn(f"port {self.port} is free", out)
        self.assertFalse(listening(self.port), out)

    def test_either_suite_failing_fails_the_gate(self):
        for suite in ("e2e", "parity"):
            with self.subTest(failing=suite):
                self.calls.write_text("")
                rc, out = self.run_to_end(self.argv(), self.environment(FAILING_SUITE=suite))
                self.assertNotEqual(rc, 0, out)
                self.assertIn("exit status 7", out)
                self.assertEqual(self.suites_run(), self.both_suites(), out)
                self.assertFalse(listening(self.port), out)

    def test_ctrl_c_ends_the_run_without_starting_the_next_suite(self):
        rc, out = self.interrupt(self.argv(), signal.SIGINT, self.environment(SLOW_SUITE="e2e"))
        self.assertNotEqual(rc, 0, out)
        self.assertTrue(wait_until(lambda: not listening(self.port)), out)
        self.assertEqual(self.suites_run(), self.both_suites()[:1], out)


class Taskfile(unittest.TestCase):
    def test_no_task_signals_a_process_itself(self):
        # go-task's shell has no `kill` and no real `$!`; `pkill` matches other checkouts' servers.
        # Comment lines may say so, and `trap ... INT` signals nothing.
        offending = [
            f"{number}: {line.strip()}"
            for number, line in enumerate((ROOT / "Taskfile.yml").read_text().splitlines(), 1)
            if not line.lstrip().startswith("#") and re.search(r"\b(kill|pkill|killall)\b", line)
        ]
        self.assertEqual(offending, [])


if __name__ == "__main__":
    unittest.main()
