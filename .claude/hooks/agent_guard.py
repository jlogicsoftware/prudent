#!/usr/bin/env python3
"""Run the subagents a change needs, so that nobody has to remember their names.

An agent is useful at one moment, and nobody thinks of it at that moment: before
this hook, two of them sat in .claude/agents/ for months and were called three
times. The moments are mechanical, though, so this hook watches for them:

  PreToolUse Bash    `gh pr create` is refused until the agents that the changed
                     files call for (agent-rules.json) have finished
  PreToolUse Agent, SendMessage
                     remember what the agent is about to look at (agent_memory.py)
  Stop               an agent whose rule says `early` is asked for once, while the
                     work is still open; only for files this session wrote
  PostToolUse, PostToolUseFailure Bash
                     after `gh pr merge` has merged: what is left to clean up

Two modes, because the agents differ in what they cost the user:

  * `run` -- they read and report, or edit documents, so they are started
    without asking. The PR waits until each has returned a report.
  * `offer` -- they take over a browser, a simulator or a device. The refusal
    asks for a plain question to the user, once per session and branch: the
    answer may be no, and a no must not block the PR.

A run counts for the changed lines it was started on, provided it finished and its
brief named the branch before any other. Lines added or taken out later are unseen:
a few of them are taken for fixes of its findings, `recheck_lines` of them (30 unless the rule says otherwise),
or more than half of the change, are owed a second look.

What it does not check: what the report said, or that the documents pass came
last. CLAUDE.md asks for those.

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
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agent_memory import (GIT_DIFF, CannotTell, Lines, Memory, committed_lines, common_dir,  # noqa: E402
                          current_lines, digest, output, remember, worktrees)
from skill_guard import already_delivered, mark_delivered  # noqa: E402
from worktree_guard import session_paths, subagent_paths  # noqa: E402

MIN_REASON = 8
RECHECK_LINES = 30
RULE_KEYS = {"agent", "mode", "label", "paths", "exclude", "min_deleted", "recheck_lines", "early", "after"}
RULES = os.path.join(".claude", "hooks", "agent-rules.json")
HEREDOC = re.compile(r"(?<!<)<<-?\s*(['\"]?)([A-Za-z_][\w-]*)\1")
MENTION = re.compile(r"\bpr\s+(?:create|new)\b")
MERGE = re.compile(r"\bpr\s+merge\b")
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
    "--template", "--recover", "-A", "--author-email", "--match-head-commit", "--subject",
}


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


def positional(words: list[str], flags: set[str] = FLAGS_WITH_VALUE) -> list[str]:
    out, i = [], 0
    while i < len(words):
        if words[i] in flags:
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


def pr_commands(command: str, cwd: str, skip: str = "", moved: str | None = None) -> list[dict]:
    """Every `gh pr create` and `gh pr merge` that `command` runs: [{verb, cwd, ...}]."""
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
            found += pr_commands(" ".join(words[1:]), cwd, reason, moved)
        elif name in SHELLS:
            at = next((i for i, w in enumerate(words) if re.match(r"-[a-z]*c$", w)), None)
            if at is not None and at + 1 < len(words):
                found += pr_commands(words[at + 1], cwd, reason, moved)
        elif name == "gh" and not {"--help", "-h"} & set(words):
            verb = positional(words[1:])[:2]
            if verb in (["pr", "create"], ["pr", "new"]):
                found.append({"verb": "create", "cwd": cwd, "head": value_of(words, "-H", "--head"),
                              "moved": moved, "skip": is_reason(reason)})
            elif verb == ["pr", "merge"]:
                # Here -m and -r choose the method and take no value.
                rest = positional(words[1:], FLAGS_WITH_VALUE - {"-m", "-r"})
                found.append({"verb": "merge", "cwd": cwd, "pr": rest[2] if len(rest) > 2 else None,
                              "repo": value_of(words, "-R", "--repo")})
    return found


def changed_files(head: str, cwd: str) -> dict[str, int]:
    """{changed path: lines removed from it}. Fixed flags, so that no git setting changes the answer."""
    base = output(["git", "merge-base", "origin/main", head], cwd).strip()
    fields = output(GIT_DIFF + ["--numstat", "-z", "-M", base, head], cwd).split("\0")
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


def governs(rule: dict, path: str) -> bool:
    return matches(path, rule["paths"]) and not matches(path, rule.get("exclude", []))


def needed(rules: list[dict], files: dict[str, int]) -> list[dict]:
    """The rules this change engages."""
    out = []
    for rule in rules:
        hit = [f for f in files if governs(rule, f)]
        if hit and sum(files[f] for f in hit) >= rule.get("min_deleted", 0):
            out.append({**rule, "files": sorted(hit)})
    return out


def load_rules(root: str) -> list[dict]:
    with open(os.path.join(root, RULES), encoding="utf-8") as fh:
        data = json.load(fh)
    rules = data.get("rules") if isinstance(data, dict) else None
    if not isinstance(rules, list) or not rules:
        raise CannotTell(f"{RULES} has no list of rules.")
    for rule in rules:
        if not isinstance(rule, dict) or rule.get("mode") not in ("run", "offer") \
                or not all(isinstance(rule.get(k), str) for k in ("agent", "label")) \
                or not all(isinstance(rule.get(k, []), list) for k in ("paths", "exclude")) or not rule.get("paths") \
                or not isinstance(rule.get("early", False), bool) or set(rule) - RULE_KEYS \
                or not all(isinstance(rule.get(k, 0), int) for k in ("min_deleted", "recheck_lines")):
            raise CannotTell(f"{RULES} has a rule that is incomplete or misspelt: {json.dumps(rule)[:200]}")
    return rules


def rules_for(cwd: str, project: str) -> list[dict]:
    """The branch's own rules. A worktree cut before they existed takes the project's; another
    repository without rules has none."""
    top = output(["git", "rev-parse", "--show-toplevel"], cwd).strip()
    if os.path.exists(os.path.join(top, RULES)):
        return load_rules(top)
    return load_rules(project) if common_dir(top) == common_dir(project) else []


def owes(rule: dict, memory: Memory, lines: Lines) -> int:
    """How many changed lines this agent still has to look at; 0 when what is left is small enough."""
    unseen, total = memory.unseen(rule["agent"], rule["files"], lines)
    # A changed line is one gone and one unseen, so the two are compared and not added up.
    changed = max(unseen, memory.gone(rule["agent"], lambda path: governs(rule, path), lines))
    return changed if 2 * unseen > total or changed >= rule.get("recheck_lines", RECHECK_LINES) else 0


def describe(rule: dict) -> str:
    more = f" and {len(rule['files']) - 3} more" if len(rule["files"]) > 3 else ""
    again = (f"\n      it has seen part of this change, but {rule['owes']} lines changed since: start a new one, or write to the"
             "\n      same agent and name the branch in the message" if rule.get("again") else "")
    return f"  - {rule['agent']}: {rule['label']}\n      for {', '.join(rule['files'][:3])}{more}{again}"


def marker(prefix: str, branch: str, agent: str) -> str:
    return f"{prefix}-{digest(branch)}-{agent}"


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
    base = output(["git", "merge-base", "origin/main", head], cwd).strip()
    lines = committed_lines(cwd, base, head)
    memory = Memory(cwd, transcript, branch, {r["agent"] for r in engaged}, base)
    for r in engaged:
        r["owes"], r["again"] = owes(r, memory, lines), r["agent"] in memory.seen
    due = [r for r in engaged if r["mode"] == "run" and r["owes"]]
    waiting = [r for r in due if r["agent"] in memory.running]
    first = [r for r in due if r["agent"] not in memory.running and not r.get("after")]
    last = [r for r in due if r["agent"] not in memory.running and r.get("after")]
    offers = [r for r in engaged if r["mode"] == "offer" and not r["again"] and r["agent"] not in memory.running
              and not already_delivered(project, session, marker("offer", branch, r["agent"]))]
    if not due and not offers:
        return None

    parts = [f"Blocked by the agent guard (.claude/hooks/agent_guard.py): `{branch}` is missing checks."]
    for title, found in (
        ("Still running. Wait for the report; do not start it again:", waiting),
        ("Start these now with the Agent tool, in parallel. Do not ask the user to name or approve them;\n"
         f"say in one plain sentence what is being checked. Each brief must name `{branch}`, before any other branch\n"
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
        mark_delivered(project, session, marker("offer", branch, r["agent"]))
    parts.append(f"Committing still needs the user's approval. Then re-issue the command. {SKIP_HELP}")
    return "\n\n".join(parts)


def early_checks(payload: dict, project: str) -> str | None:
    """At the end of a turn: an `early` agent that has not seen what this session wrote. Asked once."""
    if payload.get("stop_hook_active"):
        return None
    session, transcript = payload.get("session_id") or "", payload.get("transcript_path") or ""
    parts = []
    for branch, folder in worktrees(project).items():
        if not os.path.isdir(folder):
            continue
        try:
            base = output(["git", "merge-base", "origin/main", "HEAD"], folder).strip()
        except CannotTell:  # an unrelated history: there is no pull request to prepare
            continue
        rules = [r for r in rules_for(folder, project) if r.get("early")]
        rules = [r for r in rules if not already_delivered(project, session, marker("early", branch, r["agent"]))]
        if not rules:
            continue
        lines = current_lines(folder)
        engaged = needed(rules, {f: 0 for f in lines})
        if not engaged:
            continue
        memory = Memory(folder, transcript, branch, {r["agent"] for r in engaged}, base)
        engaged = [r for r in engaged if r["agent"] not in memory.running and owes(r, memory, lines)]
        if not engaged:
            continue
        # Last, because it reads the whole transcript.
        root = os.path.realpath(folder)
        mine = session_paths(transcript, root) | subagent_paths(transcript, root)
        for rule in engaged:
            if mine & set(rule["files"]):
                rule["owes"], rule["again"] = owes(rule, memory, lines), rule["agent"] in memory.seen
                mark_delivered(project, session, marker("early", branch, rule["agent"]))
                parts.append(f"Branch `{branch}`, in {folder}:\n{describe(rule)}")
    if not parts:
        return None
    return ("The agent guard (.claude/hooks/agent_guard.py) asks for an early look, because a finding here is\n"
            "expensive once the rest is built on it. If this piece of work is finished, start the agent now; its\n"
            "brief must name the branch first. If it is not finished, go on: this is asked once per session and branch,\n"
            "and the pull request will ask again.\n\n" + "\n".join(parts))


def after_merge(request: dict, project: str) -> str | None:
    """What a merge leaves behind, or None when nothing was merged or it is not this repository."""
    cwd = request["cwd"]
    if not os.path.isdir(cwd) or not rules_for(cwd, project):
        return None
    args = ["gh", "pr", "view"] + ([request["pr"]] if request["pr"] else [])
    args += ["--repo", request["repo"]] if request["repo"] else []
    pull = json.loads(output(args + ["--json", "number,state,headRefName,headRefOid,isCrossRepository"], cwd))
    if pull["state"] != "MERGED":
        return None
    branch, tip = pull["headRefName"], pull["headRefOid"]
    text = [f"PR {pull['number']} is merged. What is left is in CLAUDE.md, \"The last step: merge and clean up\",",
            "from step 2 on. Do it now if the user's yes covered it; otherwise ask once."]
    if pull["isCrossRepository"]:
        return "\n".join(text + ["The branch is a fork's: a local branch of the same name is another one."])
    folder = worktrees(project).get(branch)
    try:
        local = output(["git", "rev-parse", "--verify", "-q", f"refs/heads/{branch}"], project).strip()
    except CannotTell:
        local = ""
    if folder:
        text.append(f"Its worktree: {folder}")
    if local:
        text.append(f"Its local branch `{branch}` is at the merged commit." if local == tip else
                    f"Its local branch `{branch}` is NOT at the merged commit {tip[:9]}: look at what it holds "
                    "before anything is deleted.")
    return "\n".join(text)


def tell(event: str, text: str) -> None:
    print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}}))


def why(exc: Exception) -> str:
    return str(exc) if isinstance(exc, CannotTell) else f"{type(exc).__name__}: {exc}"


def main() -> int:
    try:
        payload = json.load(sys.stdin)
        event, tool = payload.get("hook_event_name"), payload.get("tool_name")
    except (ValueError, OSError, AttributeError):
        return 0
    here = payload.get("cwd") or os.getcwd()
    project = os.environ.get("CLAUDE_PROJECT_DIR") or here

    if event == "Stop":
        try:
            message = early_checks(payload, project)
        except Exception as exc:  # said, but never a reason to hold the turn: the PR asks again
            print(f"The agent guard could not look for early checks: {why(exc)}", file=sys.stderr)
            return 1
        if message:
            print(message, file=sys.stderr)
        return 2 if message else 0

    if tool in ("Agent", "Task", "SendMessage"):
        try:
            remember(payload, project)
        except Exception as exc:  # the agent may run; its run will not count, and the PR says so
            tell("PreToolUse", f"The agent guard could not note what this agent looks at: {why(exc)}. "
                               "`gh pr create` will not count this run.")
        return 0

    tool_input = payload.get("tool_input")
    command = tool_input.get("command") if tool == "Bash" and isinstance(tool_input, dict) else None
    # A merge that then fails to delete the branch ends in PostToolUseFailure.
    after = event in ("PostToolUse", "PostToolUseFailure")
    if not isinstance(command, str) or not (MERGE if after else MENTION).search(command.replace("\\\n", " ")):
        return 0

    if after:
        try:
            told = [after_merge(r, project) for r in pr_commands(command, here) if r["verb"] == "merge"]
        except Exception as exc:
            told = [f"The agent guard could not tell whether the PR is merged: {why(exc)}. Check it with `gh pr view`."]
        if any(told):
            tell(event, "\n\n".join(t for t in told if t))
        return 0

    try:
        for request in pr_commands(command, here):
            if request["verb"] != "create" or request["skip"]:
                continue
            message = missing_checks(request, project, payload.get("transcript_path") or "",
                                     payload.get("session_id") or "")
            if message:
                print(message, file=sys.stderr)
                return 2
    except Exception as exc:  # any failure blocks: exit code 1 would let the command run
        print(f"Blocked by the agent guard (.claude/hooks/agent_guard.py): it could not tell which checks this\n"
              f"PR needs. {why(exc)}\n\nFix that (`git fetch origin` if `origin/main` is missing) and re-issue the\n"
              f"command. {SKIP_HELP}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
