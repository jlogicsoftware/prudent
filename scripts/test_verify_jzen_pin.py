#!/usr/bin/env python3
"""Proof that a deploy refuses a jZen checkout that is not the pinned one (ADR-175).

Each case builds a throwaway layout, `<tmp>/prudent` beside `<tmp>/jZen`: this repository's
Taskfile.yml and checker, and a jZen that is a real git repository holding only what those need, so
violations can be planted in it. The real ../jZen is only read.

  * the checker alone: a clean checkout at the pin passes; a moved HEAD, a modified, staged or
    untracked file, a change hidden from `git status` (skip flags, local excludes, a replacement
    object), an unreadable pin and a directory that is no checkout fail;
  * `task deploy:cloudrun` stops at it before it reads a secret, builds, pushes or deploys;
  * `task deploy:prepare-jzen` installs from a good checkout and installs nothing from a bad one,
    against a stub `mvnw`;
  * where deploy:cloudrun calls them, read from the Taskfile text (the full task builds a native
    image and cannot run here).

Nothing touches a cloud, Docker or Maven. Run by `task test:deploy-origin`, which CI runs.
Needs git and go-task. Written to Python 3.9 like the other scripts.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# What the throwaway jZen is made of: the include, and the two scripts the deploy's preflight and
# warm-up run out of the framework checkout.
BORROWED = ("Taskfile.app.yml", "scripts/mvnw-warm.sh", "scripts/zen-secrets.py")

# Stands in for jZen's Maven wrapper and for its `generate:l10n`; both only record the call.
STUB_MVNW = '#!/bin/sh\necho "mvnw $*" >> "$STUB_LOG"\n'
STUB_JZEN_TASKFILE = """version: '3'
tasks:
  generate:l10n:
    cmds:
      - echo "jzen generate:l10n" >> "$STUB_LOG"
"""
# Every gcloud, docker, flutter or pnpm call is recorded. gcloud answers just enough for the deploy's
# preflight to pass; the others fail, because no case here may get as far as a build.
STUB_GCLOUD = r"""#!/bin/sh
echo "gcloud $*" >> "$STUB_LOG"
case "$*" in
  "auth print-access-token"*) echo token ;;
  *) echo "stub gcloud: unexpected call: $*" >&2; exit 99 ;;
esac
"""
STUB_REFUSED = '#!/bin/sh\necho "$(basename "$0") $*" >> "$STUB_LOG"\nexit 97\n'
# What the secret check finds is test_secret_bundle.py's business; here only whether it ran.
STUB_BUNDLE_SH = '#!/bin/sh\necho "secret_bundle $*" >> "$STUB_LOG"\n'

GIT_ENV = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull,
           "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.org",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.org"}


def git(repo, *args):
    return subprocess.run(["git", *args], cwd=repo, check=True, capture_output=True, text=True,
                          env={**os.environ, **GIT_ENV}).stdout.strip()


def write(path, text, executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    if executable:
        path.chmod(0o755)


class Layout(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.jzen = self.tmp / "jZen"
        self.project = self.tmp / "prudent"
        self.log = self.tmp / "calls.log"
        self.log.write_text("")

        real = (ROOT.parent / "jZen").resolve()
        for name in BORROWED:
            self.assertTrue((real / name).is_file(), "no jZen checkout with %s at %s" % (name, real))
            write(self.jzen / name, (real / name).read_text())
        write(self.jzen / "Taskfile.yml", STUB_JZEN_TASKFILE)
        write(self.jzen / "server" / "mvnw", STUB_MVNW, executable=True)
        write(self.jzen / "lib.dart", "// pinned\n")
        write(self.jzen / ".gitignore", "ignored/\n")
        git(self.jzen, "init", "-q")
        git(self.jzen, "add", "-A")
        git(self.jzen, "commit", "-q", "-m", "The pinned revision")
        self.pin = git(self.jzen, "rev-parse", "HEAD")

        shutil.copytree(ROOT / "scripts", self.project / "scripts",
                        ignore=shutil.ignore_patterns("__pycache__"))
        write(self.project / "scripts" / "secret_bundle.sh", STUB_BUNDLE_SH)
        shutil.copy(ROOT / "Taskfile.yml", self.project / "Taskfile.yml")
        self.write_pin("  JZEN_REF: %s\n" % self.pin)
        git(self.project, "init", "-q")
        git(self.project, "add", "-A")
        git(self.project, "commit", "-q", "-m", "fixture")

        stubs = self.tmp / "stubs"
        write(stubs / "gcloud", STUB_GCLOUD, executable=True)
        for name in ("docker", "flutter", "pnpm"):
            write(stubs / name, STUB_REFUSED, executable=True)
        self.env = {**os.environ, **GIT_ENV, "STUB_LOG": str(self.log), "ZEN_MVN_RETRY_DELAY": "0",
                    "PATH": str(stubs) + os.pathsep + os.environ.get("PATH", "")}

    def write_pin(self, definition):
        write(self.project / ".github" / "workflows" / "ci.yml",
              "env:\n" + definition + "jobs:\n  x:\n    steps:\n      - ref: ${{ env.JZEN_REF }}\n")

    def move_head(self):
        write(self.jzen / "lib.dart", "// another branch\n")
        git(self.jzen, "commit", "-q", "-a", "-m", "Unmerged work")
        return git(self.jzen, "rev-parse", "HEAD")

    def check(self, **extra):
        p = subprocess.run([sys.executable, str(self.project / "scripts" / "verify_jzen_pin.py")],
                           capture_output=True, text=True, env={**self.env, **extra}, timeout=60)
        return p.returncode, p.stdout + p.stderr

    def run_task(self, name, **extra):
        task = shutil.which("task")
        self.assertIsNotNone(task, "go-task ('task') is required to run these tests")
        p = subprocess.run([task, name], cwd=self.project, capture_output=True, text=True,
                           env={**self.env, **extra}, timeout=180)
        return p.returncode, p.stdout + p.stderr

    def calls(self):
        return self.log.read_text().splitlines()

    def assertRefused(self, result, *needles):
        rc, out = result
        self.assertNotEqual(rc, 0, out)
        for needle in needles:
            self.assertIn(needle, out)


class Checker(Layout):
    def test_a_clean_checkout_at_the_pin_passes(self):
        rc, out = self.check()
        self.assertEqual(rc, 0, out)
        self.assertIn(self.pin[:12], out)

    def test_a_moved_head_fails_and_names_both_revisions_and_the_fix(self):
        head = self.move_head()
        self.assertRefused(self.check(), head, self.pin, "Unmerged work",
                           "git -C ../jZen checkout --detach %s" % self.pin, "set JZEN_REF")

    def test_an_older_head_fails_too(self):
        later = self.move_head()
        git(self.jzen, "checkout", "-q", "--detach", self.pin)
        self.write_pin("  JZEN_REF: %s\n" % later)
        self.assertRefused(self.check(), self.pin, later)

    def test_a_pin_the_checkout_does_not_have_says_to_fetch(self):
        self.write_pin("  JZEN_REF: %s\n" % ("1" * 40))
        self.assertRefused(self.check(), "1" * 40, "git -C ../jZen fetch origin")

    def test_a_modified_file_fails_at_the_right_revision(self):
        write(self.jzen / "lib.dart", "// edited\n")
        self.assertRefused(self.check(), "lib.dart", self.pin, "do not discard")

    def test_a_staged_file_fails(self):
        write(self.jzen / "lib.dart", "// staged\n")
        git(self.jzen, "add", "lib.dart")
        self.assertRefused(self.check(), "lib.dart")

    def test_an_untracked_file_fails_even_when_git_is_told_to_hide_them(self):
        write(self.jzen / "new.dart", "// untracked\n")
        git(self.jzen, "config", "status.showUntrackedFiles", "no")
        self.assertRefused(self.check(), "new.dart")

    def test_a_deleted_file_fails(self):
        (self.jzen / "lib.dart").unlink()
        self.assertRefused(self.check(), "lib.dart")

    def test_a_long_dirty_list_is_cut_and_counted(self):
        for n in range(14):
            write(self.jzen / ("f%02d" % n), "x")
        self.assertRefused(self.check(), "14 uncommitted", "and 4 more")

    def test_an_ignored_file_is_not_seen(self):
        # Stated as a limit in the script and the ADR, and held here so that it stays stated.
        write(self.jzen / "ignored" / "x", "x")
        rc, out = self.check()
        self.assertEqual(rc, 0, out)

    # ── Changes `git status` alone would not report. ──

    def assertStatusSeesNothing(self):
        # The precondition of each case below: without it the test would prove nothing new.
        self.assertEqual(git(self.jzen, "status", "--porcelain"), "")

    def test_an_edit_under_assume_unchanged_fails(self):
        git(self.jzen, "update-index", "--assume-unchanged", "lib.dart")
        write(self.jzen / "lib.dart", "// edited\n")
        self.assertStatusSeesNothing()
        self.assertRefused(self.check(), "assume-unchanged or skip-worktree", "lib.dart",
                           "--no-assume-unchanged")

    def test_an_edit_under_skip_worktree_fails(self):
        git(self.jzen, "update-index", "--skip-worktree", "lib.dart")
        write(self.jzen / "lib.dart", "// edited\n")
        self.assertStatusSeesNothing()
        self.assertRefused(self.check(), "assume-unchanged or skip-worktree", "lib.dart")

    def test_a_file_hidden_by_info_exclude_fails(self):
        write(self.jzen / ".git" / "info" / "exclude", "new.dart\n")
        write(self.jzen / "new.dart", "// untracked\n")
        self.assertStatusSeesNothing()
        self.assertRefused(self.check(), "new.dart")

    def test_a_file_hidden_by_a_global_ignore_file_fails(self):
        write(self.tmp / "global-ignore", "new.dart\n")
        write(self.tmp / "gitconfig", "[core]\n\texcludesFile = %s\n" % (self.tmp / "global-ignore"))
        write(self.jzen / "new.dart", "// untracked\n")
        config = {"GIT_CONFIG_GLOBAL": str(self.tmp / "gitconfig")}
        status = subprocess.run(["git", "status", "--porcelain"], cwd=self.jzen, check=True,
                                capture_output=True, text=True, env={**self.env, **config}).stdout
        self.assertEqual(status, "")
        self.assertRefused(self.check(**config), "new.dart")

    def test_other_content_behind_the_pinned_hash_fails(self):
        other = self.move_head()
        git(self.jzen, "replace", self.pin, other)
        git(self.jzen, "checkout", "-q", "--detach", self.pin)
        self.assertEqual((self.jzen / "lib.dart").read_text(), "// another branch\n")
        self.assertEqual(git(self.jzen, "rev-parse", "HEAD"), self.pin)
        self.assertStatusSeesNothing()
        self.assertRefused(self.check(), "lib.dart", "replacement objects")

    def test_agent_tooling_hidden_by_local_excludes_passes(self):
        # The one exemption: no build step reads .claude/, and real checkouts hold such files.
        write(self.jzen / ".git" / "info" / "exclude", ".claude/\n")
        write(self.jzen / ".claude" / "settings.local.json", "{}\n")
        rc, out = self.check()
        self.assertEqual(rc, 0, out)

    def test_the_exemption_is_the_top_level_directory_only(self):
        write(self.jzen / "server" / ".claude" / "x.java", "x")
        self.assertRefused(self.check(), "server/.claude/x.java")

    def test_it_does_not_write_to_the_checkouts_index(self):
        # A touched, unchanged file is what makes a plain `git status` refresh the index.
        index = self.jzen / ".git" / "index"
        os.utime(self.jzen / "lib.dart", (1, 1))
        before = index.read_bytes()
        rc, out = self.check()
        self.assertEqual(rc, 0, out)
        self.assertEqual(index.read_bytes(), before)

    def test_no_variable_turns_it_off(self):
        head = self.move_head()
        rc, out = self.check(JZEN_REF=head, ALLOW_JZEN=head, JZEN_ALLOW_OTHER="1",
                             ALLOW_FOREIGN="1", FORCE="1")
        self.assertNotEqual(rc, 0, out)

    def test_git_dir_cannot_point_it_elsewhere(self):
        other = self.tmp / "other"
        shutil.copytree(self.jzen, other)
        self.move_head()
        rc, out = self.check(GIT_DIR=str(other / ".git"), GIT_WORK_TREE=str(other))
        self.assertNotEqual(rc, 0, out)

    def test_a_pin_that_cannot_be_trusted_fails(self):
        cases = {"none": "  OTHER: x\n",
                 "twice": "  JZEN_REF: %s\n  JZEN_REF: %s\n" % (self.pin, self.pin),
                 "branch": "  JZEN_REF: main\n",
                 "short": "  JZEN_REF: %s\n" % self.pin[:7],
                 "empty": "  JZEN_REF:\n"}
        for name, definition in cases.items():
            with self.subTest(name):
                self.write_pin(definition)
                self.assertRefused(self.check(), "JZEN_REF")

    def test_a_quoted_pin_with_a_comment_is_read(self):
        self.write_pin("  JZEN_REF: '%s'  # jZen #1\n" % self.pin)
        rc, out = self.check()
        self.assertEqual(rc, 0, out)

    def test_a_missing_pin_file_fails(self):
        (self.project / ".github" / "workflows" / "ci.yml").unlink()
        self.assertRefused(self.check(), "Cannot read the pinned jZen revision")

    def test_no_checkout_fails(self):
        shutil.rmtree(self.jzen)
        self.assertRefused(self.check(), "no jZen checkout")

    def test_a_plain_directory_inside_another_repository_fails(self):
        shutil.rmtree(self.jzen / ".git")
        git(self.tmp, "init", "-q")
        self.assertRefused(self.check(), "not a git checkout")

    def test_the_repositorys_own_pin_is_readable(self):
        sys.path.insert(0, str(ROOT / "scripts"))
        self.addCleanup(sys.path.remove, str(ROOT / "scripts"))
        import verify_jzen_pin
        self.assertEqual(len(verify_jzen_pin.read_pin(ROOT)), 40)


class Deploy(Layout):
    FACTS = dict(GCP_PROJECT="proj", GCP_REGION="reg", SERVICE_NAME="svc", ARTIFACT_REPO="repo",
                 RUNTIME_SERVICE_ACCOUNT="sa@proj.iam.gserviceaccount.com",
                 WEB_API_URL="https://svc-1.reg.run.app", SUPABASE_URL="https://ref.supabase.co",
                 SUPABASE_KEY="sb_publishable_testkey123", AUTH_REDIRECT_URIS="prudent://auth-callback",
                 SMTP_HOST="smtp.example.org", SMTP_FROM="noreply@example.org")

    def assertNothingRan(self):
        # Not even gcloud or the secret check: the refusal is the deploy's first act.
        self.assertEqual(self.calls(), [])

    def test_a_good_checkout_gets_past_the_check(self):
        # The control: the secrets are checked and the next step (the origin check) is what stops
        # this run, so the failures below are the jZen check's and not this layout's.
        rc, out = self.run_task("deploy:cloudrun", **self.FACTS)
        self.assertIn("is at JZEN_REF", out)
        self.assertIn("secret_bundle check", self.calls())
        self.assertIn("Could not read the project number", out)

    def test_a_moved_jzen_stops_the_deploy_before_a_secret_is_read(self):
        head = self.move_head()
        self.assertRefused(self.run_task("deploy:cloudrun", **self.FACTS), head, self.pin)
        self.assertNothingRan()

    def test_a_dirty_jzen_stops_the_deploy_before_a_secret_is_read(self):
        write(self.jzen / "scripts" / "zen-secrets.py", "# edited\n")
        self.assertRefused(self.run_task("deploy:cloudrun", **self.FACTS), "zen-secrets.py")
        self.assertNothingRan()

    def test_prepare_installs_cleanly_from_the_checked_tree(self):
        rc, out = self.run_task("deploy:prepare-jzen")
        self.assertEqual(rc, 0, out)
        self.assertIn("mvnw -B -q clean install -DskipTests", self.calls())
        self.assertIn("jzen generate:l10n", self.calls())

    def test_prepare_installs_nothing_from_a_refused_checkout(self):
        self.move_head()
        self.assertRefused(self.run_task("deploy:prepare-jzen"), self.pin)
        self.assertEqual([c for c in self.calls() if c != "mvnw --version"], [])

    def test_prepare_fails_if_preparing_dirties_the_checkout(self):
        write(self.jzen / "Taskfile.yml", STUB_JZEN_TASKFILE + "      - echo x >> lib.dart\n")
        git(self.jzen, "commit", "-q", "-a", "-m", "A generator that rewrites a tracked file")
        self.write_pin("  JZEN_REF: %s\n" % git(self.jzen, "rev-parse", "HEAD"))
        self.assertRefused(self.run_task("deploy:prepare-jzen"), "lib.dart")


class TaskfileShape(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        text = (ROOT / "Taskfile.yml").read_text()
        body = text[text.index("\n  deploy:cloudrun:"):text.index("\n  deploy:pin:")]
        cls.body = body[body.index("    cmds:"):]  # the commands, not the prose of the summary

    def places(self, needle):
        self.assertIn(needle, self.body)
        return [i for i in range(len(self.body)) if self.body.startswith(needle, i)]

    def test_the_check_is_the_deploys_first_command(self):
        first = self.body.split("\n")[1:]
        commands = [line for line in first if line.strip() and not line.strip().startswith("#")]
        self.assertEqual(commands[0].strip(), "- task: deploy:check-jzen")

    def test_checked_before_the_builds_and_again_between_them_and_the_push(self):
        checks = self.places("- task: deploy:check-jzen\n")
        prepare = self.places("- task: deploy:prepare-jzen\n")[0]
        first_build = self.places("- task: build:web\n")[0]
        last_build = self.places("- task: build:server:native\n")[0]
        push = self.places("docker push")[0]
        self.assertLess(checks[0], prepare)
        self.assertLess(prepare, first_build)
        self.assertTrue(any(last_build < c < push for c in checks), checks)


if __name__ == "__main__":
    unittest.main()
