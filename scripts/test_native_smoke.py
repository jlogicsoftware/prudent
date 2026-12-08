#!/usr/bin/env python3
"""Proof that scripts/native_smoke.sh, which owns the Docker resources and the host port of one
`task test:native` run, gives every run names of its own, removes exactly what it created, refuses a
port that is held, and says (and fails) when a removal does not work.

`docker` is a stand-in that records every call and can be told to refuse a removal; no container and
no native build is involved. The task cases run `task test:native` and `task test:native:smoke`
from a throwaway copy of the Taskfile. Run by `task test:native-smoke`, which CI runs. Needs bash,
lsof and go-task, and a jZen checkout (JZEN_DIR, else ../jZen of the main checkout). Written to
Python 3.9 like the other scripts.
"""

from __future__ import annotations

import os
import re
import shutil
import signal
import socket
import subprocess
import tempfile
import textwrap
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "native_smoke.sh"

# Behaviour is chosen by environment variables, so one stand-in serves every case:
#   DOCKER_REFUSE   removals whose argument contains this are refused ("is already in progress")
#   DOCKER_SAY      what a refused removal says instead of "is already in progress"
#   DOCKER_HANG     removals whose argument contains this never answer
#   DOCKER_ABSENT   removals whose argument contains this answer as an old Docker does for a name
#                   that is not there: a non-zero status and "No such ..."
#   DOCKER_PS       what `docker ps --format '{{.Names}}<TAB>{{.Ports}}'` prints
#   DOCKER_PS_FAIL  `docker ps` fails
DOCKER = r"""#!/bin/sh
echo "$*" >> "$DOCKER_LOG"
if [ "$1" = ps ]; then
  [ -z "${DOCKER_PS_FAIL:-}" ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
  [ -z "${DOCKER_PS:-}" ] || printf '%s\n' "$DOCKER_PS"
  exit 0
fi
case "$*" in
  *rm*|*rmi*)
    if [ -n "${DOCKER_HANG:-}" ] && printf '%s' "$*" | grep -q -- "$DOCKER_HANG"; then
      exec sleep 30
    fi
    if [ -n "${DOCKER_REFUSE:-}" ] && printf '%s' "$*" | grep -q -- "$DOCKER_REFUSE"; then
      echo "${DOCKER_SAY:-Error response from daemon: removal of $* is already in progress}" >&2
      exit 1
    fi
    if [ -n "${DOCKER_ABSENT:-}" ] && printf '%s' "$*" | grep -q -- "$DOCKER_ABSENT"; then
      echo "Error: No such object: $*" >&2
      exit 1
    fi ;;
esac
exit "${DOCKER_STATUS:-0}"
"""


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def executable(path: Path, text: str):
    path.write_text(text)
    path.chmod(0o755)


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


class Case(unittest.TestCase):
    def setUp(self):
        for tool in ("lsof", "bash"):
            self.assertIsNotNone(shutil.which(tool), f"'{tool}' is required to run these tests")
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.dir = Path(self._tmp.name)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        executable(self.bin / "docker", DOCKER)
        self.log = self.dir / "docker-calls"
        self.log.write_text("")
        self.seen = self.dir / "env-seen"
        self.holders = []

    def tearDown(self):
        for holder in self.holders:
            holder.close()

    def environment(self, **env):
        return {**os.environ, "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
                "DOCKER_LOG": str(self.log), **env}

    def hold(self):
        """A listener on a free port, standing for somebody else's server."""
        holder = socket.socket()
        holder.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        holder.bind(("127.0.0.1", 0))
        holder.listen(1)
        self.holders.append(holder)
        return holder.getsockname()[1]

    def run_script(self, *args, env=None, timeout=60):
        done = subprocess.run(["bash", str(SCRIPT), *args], capture_output=True, text=True,
                              env=env or self.environment(), timeout=timeout)
        return done.returncode, done.stdout + done.stderr

    def dump_env(self):
        """A COMMAND that writes the names it was given, one per line."""
        return ["sh", "-c",
                'for v in SMOKE_RUN SMOKE_PORT SMOKE_NET SMOKE_DB SMOKE_MIGRATE SMOKE_APP SMOKE_IMG; do '
                f'eval "echo \\$v=\\${{$v}}"; done >> {self.seen}']

    def names(self):
        pairs = [line.split("=", 1) for line in self.seen.read_text().splitlines()]
        runs, current = [], {}
        for key, value in pairs:
            if key == "SMOKE_RUN" and current:
                runs.append(current)
                current = {}
            current[key] = value
        return runs + [current]

    def calls(self):
        """Every docker call that changes something; the port check's `docker ps` only reads."""
        return [c for c in self.log.read_text().splitlines() if not c.startswith("ps ")]


class Isolation(Case):
    def test_each_run_has_names_of_its_own(self):
        port = free_port()
        for _ in range(2):
            rc, out = self.run_script("run", str(port), "--", *self.dump_env())
            self.assertEqual(rc, 0, out)  # the run id carries the process id, which differs
        first, second = self.names()
        for key in ("SMOKE_RUN", "SMOKE_NET", "SMOKE_DB", "SMOKE_MIGRATE", "SMOKE_APP", "SMOKE_IMG"):
            self.assertNotEqual(first[key], second[key], key)
        self.assertEqual({first["SMOKE_PORT"], second["SMOKE_PORT"]}, {str(port)})

    def test_names_of_one_run_are_distinct_and_carry_its_id(self):
        rc, out = self.run_script("run", str(free_port()), "--", *self.dump_env())
        self.assertEqual(rc, 0, out)
        (names,) = self.names()
        resources = [names[k] for k in ("SMOKE_NET", "SMOKE_DB", "SMOKE_MIGRATE", "SMOKE_APP", "SMOKE_IMG")]
        self.assertEqual(len(set(resources)), 5)
        for resource in resources:
            self.assertIn(names["SMOKE_RUN"], resource)

    def test_cleanup_removes_what_the_run_names_and_nothing_else(self):
        rc, out = self.run_script("run", str(free_port()), "--", *self.dump_env())
        self.assertEqual(rc, 0, out)
        (names,) = self.names()
        self.assertEqual(sorted(self.calls()), sorted([
            f"rm -f {names['SMOKE_APP']}", f"rm -f {names['SMOKE_MIGRATE']}", f"rm -f {names['SMOKE_DB']}",
            f"network rm {names['SMOKE_NET']}", f"rmi {names['SMOKE_IMG']}",
        ]))

    def test_the_cleanup_never_names_a_fixed_resource(self):
        rc, out = self.run_script("run", str(free_port()), "--", *self.dump_env())
        self.assertEqual(rc, 0, out)
        for call in self.calls():
            self.assertNotRegex(call, r"prudent-smoke-(db|app|migrate|net)\b|native-smoke:local")


class Port(Case):
    def test_a_held_port_is_refused_and_nothing_runs_or_is_removed(self):
        port = self.hold()
        marker = self.dir / "ran"
        for argv in (["check", str(port)], ["run", str(port), "--", "touch", str(marker)]):
            rc, out = self.run_script(*argv)
            self.assertEqual(rc, 1, out)
            self.assertIn(f"port {port} is already in use by pid", out)
            self.assertIn(str(os.getpid()), out)  # names the holder: this process holds the listener
            self.assertIn("ZEN_SMOKE_PORT", out)
        self.assertFalse(marker.exists())
        self.assertEqual(self.calls(), [])
        # The holder was not touched.
        with socket.create_connection(("127.0.0.1", port), timeout=5):
            pass

    def test_a_container_publishing_the_port_is_refused_by_name_when_nothing_listens(self):
        # Another run still serving, as lsof sees it from an account that cannot read docker-proxy's
        # sockets: no listener it can show, but docker knows the container.
        port = free_port()
        ps = f"prudent-smoke-1-2-app\t0.0.0.0:{port}->8085/tcp, [::]:{port}->8085/tcp"
        other = f"bystander\t0.0.0.0:{port + 1}->80/tcp"
        for argv in (["check", str(port)], ["run", str(port), "--", "true"]):
            rc, out = self.run_script(*argv, env=self.environment(DOCKER_PS=f"{other}\n{ps}"))
            self.assertEqual(rc, 1, out)
            self.assertIn(f"port {port} is already in use by container(s) prudent-smoke-1-2-app", out)
            self.assertNotIn("bystander", out)
        self.assertEqual(self.calls(), [])

    def test_a_container_publishing_a_longer_port_is_not_taken_for_it(self):
        port = free_port()
        ps = f"x\t0.0.0.0:{port}0->80/tcp"
        rc, out = self.run_script("check", str(port), env=self.environment(DOCKER_PS=ps))
        self.assertEqual(rc, 0, out)

    def test_a_holder_lsof_cannot_see_is_still_refused(self):
        port = self.hold()
        executable(self.bin / "lsof", "#!/bin/sh\nexit 1\n")  # a user who cannot read the socket
        rc, out = self.run_script("check", str(port))
        self.assertEqual(rc, 1, out)
        self.assertIn(f"port {port} is already in use by a process that neither lsof nor docker can name", out)

    def test_a_port_that_docker_cannot_be_asked_about_is_not_called_free(self):
        rc, out = self.run_script("check", str(free_port()), env=self.environment(DOCKER_PS_FAIL="1"))
        self.assertEqual(rc, 1, out)
        self.assertIn("cannot tell whether port", out)

    def test_a_free_port_passes_the_check(self):
        rc, out = self.run_script("check", str(free_port()))
        self.assertEqual(rc, 0, out)
        self.assertEqual(self.calls(), [])

    def test_a_port_that_is_not_a_number_is_refused(self):
        rc, out = self.run_script("check", "http")
        self.assertEqual(rc, 64, out)


class Cleanup(Case):
    def run_with(self, command, **env):
        return self.run_script("run", str(free_port()), "--", *command, env=self.environment(**env))

    def test_a_failing_command_keeps_its_status_and_is_still_cleaned_up(self):
        rc, out = self.run_with(["sh", "-c", "exit 7"])
        self.assertEqual(rc, 7, out)
        self.assertEqual(len(self.calls()), 5)

    def test_a_removal_that_fails_is_said_and_fails_the_run(self):
        rc, out = self.run_with(self.dump_env(), DOCKER_REFUSE="rm -f")
        self.assertEqual(rc, 1, out)
        (names,) = self.names()
        self.assertIn(f"could not remove container {names['SMOKE_DB']}", out)
        self.assertIn("is already in progress", out)
        self.assertIn("CLEANUP INCOMPLETE", out)

    def test_every_step_is_tried_after_one_fails(self):
        rc, out = self.run_with(self.dump_env(), DOCKER_REFUSE="rm -f")
        self.assertEqual(rc, 1, out)
        calls = self.calls()
        self.assertEqual(len(calls), 5, calls)
        self.assertTrue(calls[-1].startswith("rmi "), calls)

    def test_a_failing_network_or_image_removal_fails_the_run_too(self):
        for refused in ("network rm", "rmi"):
            with self.subTest(refused=refused):
                self.log.write_text("")
                rc, out = self.run_with(self.dump_env(), DOCKER_REFUSE=refused)
                self.assertEqual(rc, 1, out)
                self.assertIn("could not remove", out)

    def test_a_cleanup_failure_does_not_hide_the_commands_own_failure(self):
        rc, out = self.run_with(["sh", "-c", "exit 7"], DOCKER_REFUSE="rm -f")
        self.assertEqual(rc, 7, out)
        self.assertIn("CLEANUP INCOMPLETE", out)

    def test_nothing_to_remove_is_not_a_failure(self):
        rc, out = self.run_with(self.dump_env(), DOCKER_ABSENT="prudent-smoke-")
        self.assertEqual(rc, 0, out)
        self.assertNotIn("could not remove", out)
        self.assertEqual(len(self.calls()), 5)

    def test_a_removal_is_recognised_as_nothing_to_remove_only_by_dockers_wording_and_the_runs_name(self):
        # `context "x" not found` is a failure that merely contains the words; so is a "No such"
        # about another run's container.
        for said in ('context "default" not found', "Error: No such container: prudent-smoke-other-db"):
            with self.subTest(said=said):
                rc, out = self.run_with(self.dump_env(), DOCKER_REFUSE="rm -f", DOCKER_SAY=said)
                self.assertEqual(rc, 1, out)
                self.assertIn("could not remove container", out)
                self.assertIn(said, out)

    def test_a_removal_docker_never_answers_is_killed_reported_and_fails_the_run(self):
        started = time.time()
        rc, out = self.run_with(self.dump_env(), DOCKER_HANG="rm -f", SMOKE_CLEANUP_SECONDS="1")
        self.assertEqual(rc, 1, out)
        self.assertIn("no answer from docker within 1s", out)
        self.assertIn("CLEANUP INCOMPLETE", out)
        self.assertEqual(len(self.calls()), 5, out)  # the steps after the hung ones were still tried
        self.assertLess(time.time() - started, 25, out)  # three hung removals of 1s, not 3 x 30s

    def test_the_cleanup_limit_must_be_a_number(self):
        rc, out = self.run_with(["true"], SMOKE_CLEANUP_SECONDS="soon")
        self.assertEqual(rc, 64, out)

    def interrupt(self, sig, *, to_group, command, **env):
        """Run `native_smoke.sh run` over COMMAND, signal it once COMMAND has started, and return
        (status, output, seconds from the signal to the exit, pid COMMAND wrote)."""
        self.log.write_text("")
        ready, pidfile = self.dir / "ready", self.dir / "command-pid"
        ready.unlink(missing_ok=True)  # a subTest before this one left them
        pidfile.unlink(missing_ok=True)
        # COMMAND is only started once the script's traps are set, so its marker is the cue.
        proc = subprocess.Popen(
            ["bash", str(SCRIPT), "run", str(free_port()), "--", "sh", "-c",
             f"echo $$ > {pidfile}; touch {ready}; {command}"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
            env=self.environment(**env), start_new_session=True)
        deadline = time.time() + 30
        while not ready.exists() and time.time() < deadline:
            time.sleep(0.05)
        self.assertTrue(ready.exists(), "COMMAND never started")
        sent = time.time()
        # The group is what a terminal's Ctrl-C reaches; the pid alone is what `kill` from a CI
        # timeout or a cancelled task reaches.
        (os.killpg if to_group else os.kill)(proc.pid, sig)
        out, _ = proc.communicate(timeout=60)
        return proc.returncode, out, time.time() - sent, int(pidfile.read_text())

    def assertGone(self, pid, out):
        deadline = time.time() + 5
        while time.time() < deadline:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        self.fail(f"COMMAND (pid {pid}) is still running\n{out}")

    def test_an_interrupted_run_stops_its_command_and_is_cleaned_up(self):
        # Bash runs no trap while it waits for a foreground command, so a signal sent to the script
        # alone used to be held until COMMAND ended by itself; COMMAND is now a job it waits on.
        for to_group in (True, False):
            for sig, status in ((signal.SIGINT, 130), (signal.SIGTERM, 143), (signal.SIGHUP, 129)):
                with self.subTest(signal=sig.name, to_group=to_group):
                    rc, out, took, pid = self.interrupt(sig, to_group=to_group, command="exec sleep 60")
                    self.assertEqual(rc, status, out)
                    self.assertLess(took, 10, out)  # not the 60 s COMMAND would have run
                    self.assertGone(pid, out)
                    self.assertEqual(len(self.calls()), 5, out)

    def test_everything_the_command_started_is_stopped_with_it(self):
        child = self.dir / "grandchild-pid"
        rc, out, took, pid = self.interrupt(
            signal.SIGTERM, to_group=False,
            command=f"sh -c 'echo $$ > {child}; exec sleep 60' & wait")
        self.assertEqual(rc, 143, out)
        self.assertGone(pid, out)
        self.assertGone(int(child.read_text()), out)

    def test_a_command_that_ignores_the_signal_is_killed_after_the_limit_and_cleaned_up(self):
        rc, out, took, pid = self.interrupt(
            signal.SIGTERM, to_group=False,
            command='trap "" INT TERM HUP; while :; do sleep 1; done', SMOKE_STOP_SECONDS="1")
        self.assertEqual(rc, 143, out)
        self.assertIn("ignored TERM for 1s; sending KILL", out)
        self.assertLess(took, 20, out)
        self.assertGone(pid, out)
        self.assertEqual(len(self.calls()), 5, out)

    def test_the_stop_limit_must_be_a_number(self):
        rc, out = self.run_with(["true"], SMOKE_STOP_SECONDS="soon")
        self.assertEqual(rc, 64, out)

    def test_a_command_that_ends_by_itself_keeps_its_status(self):
        rc, out = self.run_with(["sh", "-c", "exit 9"])
        self.assertEqual(rc, 9, out)
        rc, out = self.run_with(["true"])
        self.assertEqual(rc, 0, out)


class Tasks(Case):
    """The Taskfile, in a throwaway tree where `docker` is the stand-in."""

    def setUp(self):
        super().setUp()
        self.assertIsNotNone(shutil.which("task"), "go-task ('task') is required to run these tests")
        self.tree = self.dir / "tree"
        (self.tree / "scripts").mkdir(parents=True)
        taskfile = (ROOT / "Taskfile.yml").read_text().replace("../jZen/", f"{jzen_dir()}/")
        (self.tree / "Taskfile.yml").write_text(taskfile)
        shutil.copy(SCRIPT, self.tree / "scripts")
        shutil.copy(ROOT / "scripts" / "ensure_runtime_login.sh", self.tree / "scripts")  # the body runs it
        shutil.copy(ROOT / "scripts" / "secret_bundle.sh", self.tree / "scripts")  # and asks it for the job's placeholder

    def task(self, name, **env):
        done = subprocess.run(["task", "-t", str(self.tree / "Taskfile.yml"), "-d", str(self.tree), name],
                              capture_output=True, text=True, env=self.environment(**env), timeout=120)
        return done.returncode, done.stdout + done.stderr

    def test_a_held_port_stops_test_native_before_any_build_or_container(self):
        port = self.hold()
        rc, out = self.task("test:native", ZEN_SMOKE_PORT=str(port))
        self.assertNotEqual(rc, 0, out)
        self.assertIn(f"port {port} is already in use", out)
        self.assertNotIn("Building web bundle", out)
        self.assertEqual(self.calls(), [])

    def test_the_smoke_task_refuses_to_run_without_the_names(self):
        rc, out = self.task("test:native:smoke")
        self.assertNotEqual(rc, 0, out)
        self.assertIn("SMOKE_RUN", out)
        self.assertEqual(self.calls(), [])

    def test_the_smoke_task_uses_the_names_it_is_given(self):
        names = {"SMOKE_RUN": "r1", "SMOKE_PORT": "18999", "SMOKE_NET": "net-r1", "SMOKE_DB": "db-r1",
                 "SMOKE_MIGRATE": "migrate-r1", "SMOKE_APP": "app-r1", "SMOKE_IMG": "img:r1"}
        # The first docker call, the build, fails, which ends the task and shows what it was given.
        rc, out = self.task("test:native:smoke", DOCKER_STATUS="9", **names)
        self.assertNotEqual(rc, 0, out)
        self.assertEqual(len(self.calls()), 1, out)
        self.assertRegex(self.calls()[0], r"^build .* -t img:r1 ")


    def test_everything_the_smoke_body_creates_is_removed_by_the_cleanup(self):
        # The whole body runs, through the script, against stand-ins that answer as a healthy run
        # would. What matters is the set of names it created against the set the cleanup removed: a
        # new `docker run --name x`, or a renamed container, that the script does not know of would
        # be left behind by every run.
        state = self.dir / "docker-state"
        state.mkdir()
        executable(self.bin / "docker", textwrap.dedent(f"""\
            #!/bin/sh
            echo "$*" >> "$DOCKER_LOG"
            state='{state}'
            touch "$state/created"
            case "$1" in
              build) ;;
              network) case "$2" in create) echo "$3" >> "$state/created" ;; esac ;;
              rmi) ;;
              rm) grep -vx -- "$3" "$state/created" > "$state/created.new"; mv "$state/created.new" "$state/created" ;;
              container) grep -qx -- "$3" "$state/created" || exit 1 ;;
              logs) case "$2" in *-migrate) echo "Successfully applied 1 migration" ;; esac ;;
              exec) case "$*" in *"select language"*) echo pl ;; esac ;;
              run)
                name=$(printf '%s\\n' "$@" | grep -A1 -x -- --name | tail -1)
                [ -n "$name" ] && echo "$name" >> "$state/created"
                case "$name" in
                  *-migrate)  # exit 0, then 2 (the schema gate refuses), then 0 (the override)
                    n=$(cat "$state/migrations" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$state/migrations"
                    [ "$n" -eq 2 ] && exit 2 ;;
                esac ;;
            esac
            exit 0
            """))
        executable(self.bin / "supabase", textwrap.dedent("""\
            #!/bin/sh
            if [ "$*" = "status -o env" ]; then
              printf 'API_URL="http://127.0.0.1:1"\\nPUBLISHABLE_KEY="p"\\nSECRET_KEY="s"\\n'
            fi
            """))
        executable(self.bin / "curl", textwrap.dedent("""\
            #!/bin/sh
            case "$*" in
              *content_type*) printf image/png ;;
              *-w*) printf 200 ;;
              *auth/confirm*) echo '<html lang="pl"><p class="app">Prudent</p><a href="x">Dalej</a>' ;;
            esac
            exit 0
            """))
        # The endpoint checks need a live server; everything else is the real go-task.
        real_task = shutil.which("task")
        executable(self.bin / "task", textwrap.dedent(f"""\
            #!/bin/sh
            [ "$1" = verify:endpoints ] && exit 0
            exec '{real_task}' "$@"
            """))
        port = free_port()
        rc, out = self.run_script(
            "run", str(port), "--", "task", "-t", str(self.tree / "Taskfile.yml"), "-d", str(self.tree),
            "test:native:smoke", env=self.environment(), timeout=120)
        self.assertEqual(rc, 0, out)
        run = re.search(r"native_smoke: run (\S+) on port", out).group(1)
        calls = self.calls()

        created = set()
        for call in calls:
            for pattern in (r"^run .*?--name (\S+)", r"^network create (\S+)", r"^build .* -t (\S+)"):
                found = re.search(pattern, call)
                if found:
                    created.add(found.group(1))
        removed = set()
        for call in calls:
            found = re.match(r"^(?:rm -f|network rm|rmi) (\S+)$", call)
            if found:
                removed.add(found.group(1))

        self.assertEqual(len(created), 5, f"the body is expected to create 3 containers, a network and an image: {created}")
        for name in created:
            self.assertIn(run, name, "every name the body creates carries this run's id")
        self.assertEqual(created - removed, set(), "created and not removed by the cleanup")
        self.assertEqual(removed - created, set(), "a removal of something this run did not create")
        self.assertTrue(any(re.search(rf"-p {port}:8085\b", c) for c in calls), calls)
        # The cleanup comes last.
        self.assertTrue(all(re.match(r"^(rm -f|network rm|rmi) ", c) for c in calls[-5:]), calls[-5:])


class Taskfile(unittest.TestCase):
    def body(self):
        text = (ROOT / "Taskfile.yml").read_text()
        start = text.index("\n  test:native:\n")
        end = text.index("\n  test:e2e:\n")
        return text[start:end]

    def test_no_fixed_name_or_port_is_left(self):
        # Comment lines may mention what used to be there.
        code = [line for line in self.body().splitlines() if not line.lstrip().startswith("#")]
        offending = [line.strip() for line in code
                     if re.search(r"prudent-smoke-(db|app|migrate|net)\b|native-smoke:local|18085:8085", line)]
        self.assertEqual(offending, [])

    def test_no_docker_removal_hides_its_failure(self):
        offending = [line.strip() for line in self.body().splitlines()
                     if re.search(r"docker (rm|rmi|network rm)\b", line) and "|| true" in line]
        self.assertEqual(offending, [])
        offending = [line.strip() for line in self.body().splitlines()
                     if re.search(r"docker (rm|rmi|network rm)\b", line) and "2>&1" in line]
        self.assertEqual(offending, [])


if __name__ == "__main__":
    unittest.main()
