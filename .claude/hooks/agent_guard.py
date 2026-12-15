#!/usr/bin/env python3
"""Run the subagents a change needs, so that nobody has to remember their names.

An agent is useful at one moment, and nobody thinks of it at that moment: before
this hook, two of them sat in .claude/agents/ for months and were called three
times. The moment is mechanical, though. Every change passes through
`gh pr create`. This PreToolUse hook reads the files the branch changes, works
out from agent-rules.json which agents they call for, and refuses the command
until those agents have finished. (jZen has the same guard; this one
follows ../jZen/.claude/hooks/agent_guard.py.)

Two modes, because the agents differ in what they cost the user:

  * `run` -- they read and report, or edit documents, so they are started
    without asking. The PR waits until each has returned a report.
  * `offer` -- they take over a browser, a simulator or a device. The refusal
    asks for a plain question to the user, once per session and branch: the
    answer may be no, and a no must not block the PR.

A run counts when it finished (a background agent that was only launched, or
that failed, does not) and its brief names this branch.

What it does not check: what the report said, whether commits were added after
it, or that the documents pass came last. CLAUDE.md asks for those.

Escape hatch, for a review that happened in another session or that the user
does not want: SKIP_AGENTS="<reason>" in front of `gh`. The reason must be
words, and the session has to tell the user it was used.

Once a PR command is recognised, everything that goes wrong here blocks it and
says why: a guard that crashes open is no guard.

Not covered: a PR opened on the GitHub site, in the user's own terminal or by a
script that calls `gh`. A repository with no agent-rules.json is left alone.
"""

from __future__ import annotations

import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from skill_guard import already_delivered, mark_delivered  # noqa: E402

MIN_REASON = 8
RULES = os.path.join(".claude", "hooks", "agent-rules.json")
HEREDOC = re.compile(r"(?<!<)<<-?\s*(['\"]?)([A-Za-z_][\w-]*)\1")
MENTION = re.compile(r"\bpr\s+(?:create|new)\b")
# Run earlier in the same command, these change what the PR holds after this hook has looked.
MOVES_HEAD = {"commit", "switch", "checkout", "merge", "rebase", "cherry-pick", "pull", "revert", "reset", "am"}
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")
# Words that may stand in front of the command that really runs.
PREFIXES = {"if", "then", "else", "elif", "while", "until", "do", "{", "!", "time", "env", "command", "exec",
            "nohup", "timeout", "gtimeout", "sudo", "nice", "caffeinate"}
SHELLS = {"bash", "sh", "zsh", "dash"}
FLAGS_WITH_VALUE = {
    "-R", "--repo", "-t", "--title", "-b", "--body", "-F", "--body-file", "-B", "--base", "-H", "--head",
    "-a", "--assignee", "-l", "--label", "-m", "--milestone", "-p", "--project", "-r", "--reviewer", "-T",
    "--template", "--recover",
}


class CannotTell(Exception):
    """The changed files could not be read, so which agents are needed is unknown."""


def without_heredocs(command: str) -> str:
    """Drop heredoc bodies: a PR body that mentions a command does not run it."""
    lines, out, i = command.replace("\\\n", " ").split("\n"), [], 0
    while i < len(lines):
        out.append(lines[i])
        tags = [m.group(2) for m in HEREDOC.finditer(lines[i])]
        i += 1
        for tag in tags:
            end = next((k for k in range(i, len(lines)) if lines[k].strip() == tag), None)
            if end is not None:  # no such line: it was not a heredoc, so nothing is dropped
                i = end + 1
    return "\n".join(out)


class Shell:
    """Splits a command line into simple commands, the ones inside $(...) and backticks included.

    Not a shell: it knows quotes, comments, separators and substitutions, which is
    what decides whether `gh pr create` is run or only mentioned.
    """

    def __init__(self, text: str):
        self.text, self.i, self.found = text, 0, []

    def unbalanced(self) -> CannotTell:
        return CannotTell("The command has an unclosed quote or bracket, so it cannot be read.")

    def substitution(self) -> None:
        """At `$(` or a backtick: read what it runs."""
        if self.text[self.i] == "`":
            end = self.text.find("`", self.i + 1)
            if end < 0:
                raise self.unbalanced()
            self.found += commands(self.text[self.i + 1:end])
            self.i = end + 1
        else:
            self.i += 2
            self.read(")")

    def read(self, closer: str | None = None) -> None:
        words: list[str] = []
        word: str | None = None
        text = self.text

        def end_word() -> None:
            nonlocal word
            if word is not None:
                words.append(word)
            word = None

        def end_command() -> None:
            nonlocal words
            end_word()
            if words:
                self.found.append(words)
            words = []

        while self.i < len(text):
            c = text[self.i]
            if c == closer:
                end_command()
                self.i += 1
                return
            if c == "\\":
                word = (word or "") + text[self.i + 1:self.i + 2]
                self.i += 2
            elif c == "'":
                end = text.find("'", self.i + 1)
                if end < 0:
                    raise self.unbalanced()
                word = (word or "") + text[self.i + 1:end]
                self.i = end + 1
            elif c == '"':
                word = (word or "") + self.double_quoted()
            elif c == "`" or text.startswith("$(", self.i):
                self.substitution()
                word = (word or "") + "$(...)"
            elif c == "#" and word is None:
                end = text.find("\n", self.i)
                self.i = len(text) if end < 0 else end
            elif c == "(":
                end_command()
                self.i += 1
                self.read(")")
            elif c in ";&|\n)":
                # `2>&1` and `&>file` are redirections, not the end of a command.
                if c == "&" and (text[self.i - 1:self.i] in (">", "<") or text[self.i + 1:self.i + 2] == ">"):
                    word = (word or "") + c
                else:
                    end_command()
                self.i += 1
            elif c in " \t\r":
                end_word()
                self.i += 1
            else:
                word = (word or "") + c
                self.i += 1
        end_command()
        if closer:
            raise self.unbalanced()

    def double_quoted(self) -> str:
        text, out = self.text, ""
        self.i += 1
        while self.i < len(text):
            c = text[self.i]
            if c == '"':
                self.i += 1
                return out
            if c == "\\":
                out += text[self.i + 1:self.i + 2]
                self.i += 2
            elif c == "`" or text.startswith("$(", self.i):
                self.substitution()
                out += "$(...)"
            else:
                out += c
                self.i += 1
        raise self.unbalanced()


def commands(text: str) -> list[list[str]]:
    shell = Shell(without_heredocs(text))
    shell.read()
    return shell.found


def value_of(words: list[str], *names: str) -> str | None:
    for i, word in enumerate(words):
        if word in names and i + 1 < len(words):
            return words[i + 1]
        for name in names:
            if name.startswith("--") and word.startswith(name + "="):
                return word[len(name) + 1:]
    return None


def positional(words: list[str]) -> list[str]:
    out, i = [], 0
    while i < len(words):
        if words[i] in FLAGS_WITH_VALUE:
            i += 2
            continue
        if not words[i].startswith("-"):
            out.append(words[i])
        i += 1
    return out


def is_reason(text: str) -> bool:
    return sum(c.isalpha() for c in text) >= MIN_REASON


def git_verb(words: list[str]) -> str | None:
    i = 1
    while i < len(words) and words[i].startswith("-"):
        i += 2 if words[i] in ("-C", "-c", "--git-dir", "--work-tree") else 1
    return words[i] if i < len(words) else None


def pr_creates(command: str, cwd: str, skip: str = "", moved: str | None = None) -> list[dict]:
    """Every `gh pr create` that `command` runs and does not skip: [{cwd, head, moved}]."""
    found = []
    for words in commands(command):
        reason = skip
        while words and (ASSIGNMENT.match(words[0]) or os.path.basename(words[0]) in PREFIXES):
            if words[0].startswith("SKIP_AGENTS="):
                reason = words[0].split("=", 1)[1].strip()
            wrapper, words = not ASSIGNMENT.match(words[0]), words[1:]
            while wrapper and words and re.match(r"-|\d+[smhd]?$", words[0]):
                words = words[1:]  # the wrapper's own flags and duration
        if not words:
            continue
        name = os.path.basename(words[0])
        if name == "cd" and len(words) > 1:
            cwd = os.path.normpath(os.path.join(cwd, os.path.expanduser(words[1])))
        elif name == "git" and git_verb(words) in MOVES_HEAD:
            moved = git_verb(words)
        elif name == "eval":
            found += pr_creates(" ".join(words[1:]), cwd, reason, moved)
        elif name in SHELLS:
            at = next((i for i, w in enumerate(words) if re.match(r"-[a-z]*c$", w)), None)
            if at is not None and at + 1 < len(words):
                found += pr_creates(words[at + 1], cwd, reason, moved)
        elif name == "gh" and not {"--help", "-h"} & set(words) and not is_reason(reason) \
                and positional(words[1:])[:2] in (["pr", "create"], ["pr", "new"]):
            found.append({"cwd": cwd, "head": value_of(words, "-H", "--head"), "moved": moved})
    return found


def output(args: list[str], cwd: str) -> str:
    try:
        p = subprocess.run(args, cwd=cwd, capture_output=True, text=True, errors="replace", timeout=40)
    except (OSError, subprocess.SubprocessError) as exc:
        raise CannotTell(f"`{' '.join(args[:3])}` did not run: {exc}") from exc
    if p.returncode != 0:
        raise CannotTell(f"`{' '.join(args[:3])}` failed: {p.stderr.strip()[:300]}")
    return p.stdout


def changed_files(head: str, cwd: str) -> dict[str, int]:
    """{changed path: lines removed from it}. Fixed flags, so that no git setting changes the answer."""
    base = output(["git", "merge-base", "origin/main", head], cwd).strip()
    fields = output(["git", "diff", "--numstat", "-z", "-M", "--no-ext-diff", "--no-textconv", "--no-color",
                     "--no-relative", base, head], cwd).split("\0")
    files: dict[str, int] = {}
    i = 0
    while i < len(fields) and fields[i]:
        parts = fields[i].split("\t", 2)
        if len(parts) != 3:
            raise CannotTell("`git diff --numstat` gave an answer this hook cannot read.")
        path = parts[2]
        if not path:  # a rename: the old and the new path follow
            path = fields[i + 2]
            i += 2
        files[path] = int(parts[1]) if parts[1].isdigit() else 0
        i += 1
    return files


def matches(path: str, patterns: list[str]) -> bool:
    return any(fnmatch.fnmatch(path, p) or fnmatch.fnmatch(os.path.basename(path), p) for p in patterns)


def needed(rules: list[dict], files: dict[str, int]) -> list[dict]:
    """The rules this change engages."""
    out = []
    for rule in rules:
        hit = [f for f in files if matches(f, rule["paths"]) and not matches(f, rule.get("exclude", []))]
        if hit and sum(files[f] for f in hit) >= rule.get("min_deleted", 0):
            out.append({**rule, "files": sorted(hit)})
    return out


def agent_runs(transcript: str, branch: str) -> tuple[set[str], set[str]]:
    """(agents with a finished run for this branch, agents still running for it)."""
    runs: dict[str, str] = {}  # tool use id -> agent, for briefs that name the branch
    done: set[str] = set()
    failed: set[str] = set()
    named = re.compile(r"(?:(?<![\w/-])|(?<=origin/)|(?<=refs/heads/))" + re.escape(branch) + r"(?![\w/-]|\.\w)")
    if not transcript or not os.path.exists(transcript):
        return set(), set()
    with open(transcript, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            # Transcripts reach tens of megabytes; parse only the lines that can matter.
            if not ('"Agent"' in line or '"Task"' in line or "tool_result" in line or "<tool-use-id>" in line):
                continue
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if not isinstance(e, dict):
                continue
            if e.get("type") == "queue-operation":
                # A background agent reports here. Only the harness writes this record.
                text = e.get("content")
                if not isinstance(text, str):
                    continue
                ident = re.search(r"<tool-use-id>([^<]+)</tool-use-id>", text)
                status = re.search(r"<status>([^<]+)</status>", text)
                if ident and status:
                    (done if status.group(1) == "completed" else failed).add(ident.group(1))
                continue
            message = e.get("message")
            content = message.get("content") if isinstance(message, dict) else None
            for b in content if isinstance(content, list) else []:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "tool_use" and b.get("name") in ("Agent", "Task"):
                    inp = b.get("input") if isinstance(b.get("input"), dict) else {}
                    if named.search(f"{inp.get('description')} {inp.get('prompt')}"):
                        runs[str(b.get("id"))] = str(inp.get("subagent_type"))
                elif b.get("type") == "tool_result" and b.get("tool_use_id") in runs:
                    if b.get("is_error"):
                        failed.add(b["tool_use_id"])
                    elif "Async agent launched" not in json.dumps(b.get("content")):
                        done.add(b["tool_use_id"])
    finished = {a for i, a in runs.items() if i in done}
    return finished, {a for i, a in runs.items() if i not in done and i not in failed} - finished


def load_rules(root: str) -> list[dict]:
    with open(os.path.join(root, RULES), encoding="utf-8") as fh:
        data = json.load(fh)
    rules = data.get("rules") if isinstance(data, dict) else None
    if not isinstance(rules, list) or not rules:
        raise CannotTell(f"{RULES} has no list of rules.")
    for rule in rules:
        if not isinstance(rule, dict) or rule.get("mode") not in ("run", "offer") \
                or not all(isinstance(rule.get(k), str) for k in ("agent", "label")) \
                or not all(isinstance(rule.get(k, []), list) for k in ("paths", "exclude")) or not rule.get("paths"):
            raise CannotTell(f"{RULES} has a rule that is incomplete or misspelt: {json.dumps(rule)[:200]}")
    return rules


def rules_for(cwd: str, project: str) -> list[dict]:
    """The branch's own rules. A worktree cut before they existed takes the project's; another
    repository without rules has none."""
    top = output(["git", "rev-parse", "--show-toplevel"], cwd).strip()
    if os.path.exists(os.path.join(top, RULES)):
        return load_rules(top)

    def store(where: str) -> str:
        return os.path.realpath(os.path.join(where, output(["git", "rev-parse", "--git-common-dir"], where).strip()))
    return load_rules(project) if store(top) == store(project) else []


def describe(rule: dict) -> str:
    more = f" and {len(rule['files']) - 3} more" if len(rule["files"]) > 3 else ""
    return f"  - {rule['agent']}: {rule['label']}\n      for {', '.join(rule['files'][:3])}{more}"


SKIP_HELP = ('If the user declined, or it was done in another session, put SKIP_AGENTS="<reason in words>"\n'
             "directly in front of `gh` and tell the user that you did.")


def missing_checks(request: dict, project: str, transcript: str, session: str) -> str | None:
    """What to do before this PR may open, or None when nothing is missing."""
    cwd = request["cwd"]
    if not os.path.isdir(cwd):
        raise CannotTell(f"There is no folder `{cwd}`. Use a literal path in `cd`, not a variable.")
    rules = rules_for(cwd, project)
    if not rules:
        return None
    if request["moved"]:
        raise CannotTell(f"`git {request['moved']}` runs in the same command, before the PR is opened, so this\n"
                         "hook cannot see what the PR will hold. Run it first, and `gh pr create` on its own.")
    head = (request["head"] or "HEAD").split(":")[-1]
    branch = head if request["head"] else output(["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd).strip()
    if branch == "HEAD":
        raise CannotTell("No branch is checked out there.")
    engaged = needed(rules, changed_files(head, cwd))
    finished, running = agent_runs(transcript, branch)
    due = [r for r in engaged if r["mode"] == "run" and r["agent"] not in finished]
    waiting = [r for r in due if r["agent"] in running]
    first = [r for r in due if r["agent"] not in running and not r.get("after")]
    last = [r for r in due if r["agent"] not in running and r.get("after")]
    marker = "offer-" + hashlib.sha256(branch.encode()).hexdigest()[:12] + "-"
    offers = [r for r in engaged if r["mode"] == "offer" and r["agent"] not in finished | running
              and not already_delivered(project, session, marker + r["agent"])]
    if not due and not offers:
        return None

    parts = [f"Blocked by the agent guard (.claude/hooks/agent_guard.py): `{branch}` is missing checks."]
    for title, found in (
        ("Still running. Wait for the report; do not start it again:", waiting),
        ("Start these now with the Agent tool, in parallel. Do not ask the user to name or approve them;\n"
         f"say in one plain sentence what is being checked. Each brief must name the branch `{branch}`\n"
         "(a run that does not name it is not counted), the worktree path, the range and the issue.\n"
         "Then fix every MUST FIX they report:", first),
        ("Offer these to the user in ONE question, in their language and in plain words (what will be\n"
         "looked at and where, not the agent's name). Run what they accept; a no does not block the PR:", offers),
        ("After the findings above are settled, start this one the same way. Pass it the reviewers' notes on\n"
         "documents and read its edits:", last),
    ):
        if found:
            parts.append(title + "\n" + "\n".join(describe(r) for r in found))
    for r in offers:
        mark_delivered(project, session, marker + r["agent"])
    parts.append(f"Committing still needs the user's approval. Then re-issue the command. {SKIP_HELP}")
    return "\n\n".join(parts)


def main() -> int:
    try:
        payload = json.load(sys.stdin)
        command = payload["tool_input"]["command"] if payload["tool_name"] == "Bash" else None
    except (ValueError, OSError, KeyError, TypeError):
        return 0
    if not isinstance(command, str) or not MENTION.search(command.replace("\\\n", " ")):
        return 0
    here = payload.get("cwd") or os.getcwd()
    project = os.environ.get("CLAUDE_PROJECT_DIR") or here
    try:
        for request in pr_creates(command, here):
            message = missing_checks(request, project, payload.get("transcript_path") or "",
                                     payload.get("session_id") or "")
            if message:
                print(message, file=sys.stderr)
                return 2
    except Exception as exc:  # any failure blocks: exit code 1 would let the command run
        reason = str(exc) if isinstance(exc, CannotTell) else f"{type(exc).__name__}: {exc}"
        print(f"Blocked by the agent guard (.claude/hooks/agent_guard.py): it could not tell which checks this\n"
              f"PR needs. {reason}\n\nFix that (`git fetch origin` if `origin/main` is missing) and re-issue the\n"
              f"command. {SKIP_HELP}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
