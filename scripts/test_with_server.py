#!/usr/bin/env python3
"""Proof that scripts/with_server.sh, which owns the server's life in `task test:e2e`, stops the
server it started and no other, and that a server it cannot account for is reported.

The server is a small stand-in written below, listening on a free local port; no Java and no
container. Run by `task test:with-server`, which CI runs. Written to Python 3.9 like the other
scripts.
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
# nothing), usurped (a CHILD listens, so the URL answers but the started process is not the listener).
SERVER = r"""
import http.server, os, signal, subprocess, sys, time
port, mode = int(sys.argv[1]), sys.argv[2]
if mode == "exits":
    sys.exit(3)
if mode == "silent":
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
        self.send_response(200)
        self.end_headers()
    def log_message(self, *args):
        pass
class Server(http.server.HTTPServer):
    def server_bind(self):  # HTTPServer's own resolves the host name, which can take seconds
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


class WithServer(unittest.TestCase):
    def setUp(self):
        # A missing tool must FAIL, not skip: a gate that skips itself is decoration.
        for tool in ("bash", "curl", "lsof"):
            self.assertIsNotNone(shutil.which(tool), f"'{tool}' is required to run these tests")
        self.dir = Path(tempfile.mkdtemp(prefix="with-server-"))
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.server = self.dir / "server.py"
        self.server.write_text(textwrap.dedent(SERVER))
        self.marker = self.dir / "command-ran"

    def argv(self, port, mode="ok", command="exit 0"):
        return ["bash", str(SCRIPT), str(port), f"http://127.0.0.1:{port}/health",
                sys.executable, str(self.server), str(port), mode,
                "--", "sh", "-c", f"touch '{self.marker}'; {command}"]

    def run_script(self, port, mode="ok", command="exit 0", **env):
        settings = {"WITH_SERVER_READY_SECONDS": "10", "WITH_SERVER_STOP_SECONDS": "3"}
        settings.update(env)
        p = subprocess.run(self.argv(port, mode, command), capture_output=True, text=True,
                           timeout=60, env={**os.environ, **settings})
        return p.returncode, p.stdout + p.stderr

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
        child_file = Path(str(self.server) + ".child")

        def stop_child():  # the stand-in's child is not the script's to stop
            if child_file.exists() and running(int(child_file.read_text())):
                os.kill(int(child_file.read_text()), signal.SIGKILL)
        self.addCleanup(stop_child)
        rc, out = self.run_script(port, mode="usurped", WITH_SERVER_READY_SECONDS="3")
        self.assertEqual(rc, 1, out)
        self.assertIn("did not become healthy", out)
        self.assertIn("which this run did not start and has not touched", out)
        self.assertFalse(self.marker.exists(), out)
        self.assertTrue(running(int(child_file.read_text())), out)

    def test_a_server_that_exits_before_it_is_healthy_fails(self):
        rc, out = self.run_script(free_port(), mode="exits")
        self.assertEqual(rc, 1, out)
        self.assertIn("exited before it became healthy", out)
        self.assertIn("status 3", out)
        self.assertFalse(self.marker.exists(), out)

    def test_a_server_that_never_answers_is_stopped_and_fails(self):
        rc, out = self.run_script(free_port(), mode="silent", WITH_SERVER_READY_SECONDS="2")
        self.assertEqual(rc, 1, out)
        self.assertIn("did not become healthy", out)
        self.assertFalse(running(self.started_pid(out)), out)

    def test_a_server_ignoring_sigterm_is_killed_and_it_is_said(self):
        port = free_port()
        rc, out = self.run_script(port, mode="stubborn", WITH_SERVER_STOP_SECONDS="1")
        self.assertEqual(rc, 0, out)
        self.assertIn("ignored SIGTERM for 1s; sending SIGKILL", out)
        self.assertFalse(listening(port), out)

    def test_a_server_that_died_during_the_run_fails_it(self):
        port = free_port()
        rc, out = self.run_script(port, command=f"kill -9 $(lsof -nP -iTCP:{port} -sTCP:LISTEN -t); sleep 1")
        self.assertEqual(rc, 1, out)
        self.assertIn("had already exited on its own", out)

    def test_an_interrupted_run_stops_its_server(self):
        for sig, status in ((signal.SIGINT, 130), (signal.SIGTERM, 143)):
            with self.subTest(signal=sig.name):
                port = free_port()
                if self.marker.exists():
                    self.marker.unlink()
                # Its own process group, signalled as a whole: what Ctrl-C and a cancelled CI job do.
                p = subprocess.Popen(self.argv(port, command="sleep 30"), start_new_session=True,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                     env={**os.environ, "WITH_SERVER_STOP_SECONDS": "3"})
                try:
                    self.assertTrue(wait_until(self.marker.exists), "the command never started")
                    os.killpg(p.pid, sig)
                    out = p.communicate(timeout=30)[0]
                finally:
                    if p.poll() is None:
                        os.killpg(p.pid, signal.SIGKILL)
                        p.wait()
                self.assertEqual(p.returncode, status, out)
                self.assertTrue(wait_until(lambda: not listening(port)), out)


class Taskfile(unittest.TestCase):
    def test_no_task_signals_a_process_itself(self):
        # go-task's shell has no `kill` and no real `$!`; `pkill` matches other checkouts' servers.
        # Comment lines may say so.
        offending = [
            f"{number}: {line.strip()}"
            for number, line in enumerate((ROOT / "Taskfile.yml").read_text().splitlines(), 1)
            if not line.lstrip().startswith("#") and re.search(r"\b(kill|pkill|killall)\b", line)
        ]
        self.assertEqual(offending, [])

    def test_the_release_gate_runs_its_server_through_the_script(self):
        text = (ROOT / "Taskfile.yml").read_text()
        task = text[text.index("\n  test:e2e:\n"):text.index("\n  deploy:persistent:\n")]
        self.assertIn("bash scripts/with_server.sh", task)


if __name__ == "__main__":
    unittest.main()
