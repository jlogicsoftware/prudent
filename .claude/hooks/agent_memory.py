"""What each subagent has looked at. Used by agent_guard.py.

A review is remembered as the changed lines it was started on, not as a branch or a
commit. So code written after the review is unseen, while a commit, a rebase, a merge
of `main` or another worktree changes nothing, and a review made in another session
counts.

One file per run, under `<git common dir>/claude-agent-runs/`: agents started together
would overwrite a shared one. A run says which transcript it belongs to, and whether it
finished is read from there each time, so a run that failed never counts.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import time

KEEP_DAYS = 14
MAX_UNTRACKED = 2_000_000
GIT_DIFF = ["git", "-c", "core.quotepath=off", "diff", "--no-ext-diff", "--no-textconv", "--no-color",
            "--no-relative", "--src-prefix=a/", "--dst-prefix=b/"]

Lines = dict  # {path: set of marks}


class CannotTell(Exception):
    """Something could not be read, so what is needed is unknown."""


def output(args: list[str], cwd: str) -> str:
    try:
        p = subprocess.run(args, cwd=cwd, capture_output=True, text=True, errors="replace", timeout=40)
    except (OSError, subprocess.SubprocessError) as exc:
        raise CannotTell(f"`{' '.join(args[:3])}` did not run: {exc}") from exc
    if p.returncode != 0:
        raise CannotTell(f"`{' '.join(args[:3])}` failed: {p.stderr.strip()[:300]}")
    return p.stdout


def common_dir(where: str) -> str:
    return os.path.realpath(os.path.join(where, output(["git", "rev-parse", "--git-common-dir"], where).strip()))


def digest(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8", "replace")).hexdigest()[:12]


FILE = digest("the file itself")  # every changed file has it, so a file with no countable line still counts


def mark(sign: str, line: str) -> str:
    """A changed line: `+` or `-`, and the digest of its text."""
    return sign + digest(line.strip())


def worktrees(where: str) -> dict[str, str]:
    """{branch: folder} of every checkout of this repository."""
    found, folder = {}, ""
    for line in output(["git", "worktree", "list", "--porcelain"], where).splitlines():
        if line.startswith("worktree "):
            folder = line[len("worktree "):]
        elif line.startswith("branch refs/heads/"):
            found[line[len("branch refs/heads/"):]] = folder
    return found


def unquote(path: str) -> str:
    """The name git wrote in quotes because it holds a quote, a backslash or a control character."""
    if not path.startswith('"'):
        return path
    plain = {"a": "\a", "b": "\b", "t": "\t", "n": "\n", "v": "\v", "f": "\f", "r": "\r"}
    return re.sub(r"\\([0-7]{3}|.)", lambda m: chr(int(m[1], 8)) if m[1].isdigit() else plain.get(m[1], m[1]),
                  path[1:-1])


def committed_lines(cwd: str, base: str, head: str | None) -> Lines:
    """The changed lines of each file. Blank and one-character lines look alike everywhere: left out."""
    out: Lines = {}
    path, index, old, new = None, "", 0, 0
    args = GIT_DIFF + ["--no-renames", "--unified=0", base] + ([head] if head else [])
    for line in output(args, cwd).split("\n"):
        if path and (old > 0 and line[:1] == "-" or new > 0 and line[:1] == "+"):
            old, new = (old - 1, new) if line[0] == "-" else (old, new - 1)
            if len(line[1:].strip()) > 2:
                out[path].add(mark(line[0], line[1:]))
        elif line.startswith("diff --git "):
            # Without renames this is the same path twice, so half of it is one of them.
            both = line[len("diff --git "):]
            path = unquote(both[:(len(both) - 1) // 2])[2:]
            out[path] = {FILE}
            old = new = 0
        elif line.startswith("index "):
            index = line
        elif line.startswith("Binary files ") and path:
            out[path].add(digest(index))
        elif line.startswith("@@"):
            sizes = re.match(r"@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@", line)
            old, new = (1 if n is None else int(n) for n in sizes.groups()) if sizes else (0, 0)
    return out


def current_lines(folder: str) -> Lines:
    """What this checkout changes against `origin/main`, uncommitted and untracked files included."""
    base = output(["git", "merge-base", "origin/main", "HEAD"], folder).strip()
    out = committed_lines(folder, base, None)
    top = output(["git", "rev-parse", "--show-toplevel"], folder).strip()
    for path in output(["git", "ls-files", "--others", "--exclude-standard", "-z"], top).split("\0"):
        full = os.path.join(top, path)
        if not path or os.path.islink(full) or not os.path.isfile(full):
            continue
        out[path] = {FILE}
        if os.path.getsize(full) <= MAX_UNTRACKED:
            with open(full, encoding="utf-8", errors="replace") as fh:
                out[path] |= {mark("+", line) for line in fh if len(line.strip()) > 2}
    return out


# --- runs --------------------------------------------------------------------------------------------

def store(where: str) -> str:
    return os.path.join(common_dir(where), "claude-agent-runs")


def all_runs(where: str) -> list[dict]:
    directory, found = store(where), []
    if not os.path.isdir(directory):
        return []
    for name in os.listdir(directory):
        path = os.path.join(directory, name)
        if not name.endswith(".json"):
            continue
        if time.time() - os.path.getmtime(path) > KEEP_DAYS * 86400:
            os.remove(path)
            continue
        try:
            with open(path, encoding="utf-8") as fh:
                run = json.load(fh)
            found.append({key: run[key] for key in ("id", "agent", "branch", "transcript", "time", "committed", "files")})
        except (OSError, ValueError, KeyError, TypeError) as exc:
            raise CannotTell(f"The note of an agent's run {path} cannot be read; delete it.") from exc
    return found


def save(where: str, ident: str, agent: str, branch: str, transcript: str, lines: Lines,
         committed: Lines, when: float | None = None) -> None:
    directory = store(where)
    os.makedirs(directory, exist_ok=True)
    path = os.path.join(directory, digest(ident + "\n" + branch) + ".json")
    with open(path + ".tmp", "w", encoding="utf-8") as fh:
        json.dump({"id": ident, "agent": agent, "branch": branch, "transcript": transcript, "time": when or time.time(),
                   "committed": {f: sorted(marks) for f, marks in committed.items()},
                   "files": {f: sorted(marks) for f, marks in lines.items()}}, fh)
    os.replace(path + ".tmp", path)


def named_first(branches: list[str], text: str) -> str | None:
    """The branch that `text` names first: others are mentioned in passing ("do not touch ...")."""
    hits = []
    for branch in branches:
        hit = re.search(r"(?:(?<![\w/-])|(?<=origin/)|(?<=refs/heads/))" + re.escape(branch) + r"(?![\w/-]|\.\w)", text)
        if hit and branch != "main":
            hits.append((hit.start(), branch))
    return min(hits)[1] if hits else None


def remember(payload: dict, project: str) -> None:
    """An agent is being started, or written to: note what it will see.

    A message is a second look only if it names the branch. Any other (a question, a correction) lets the
    agent finish what it was last asked to look at, so it keeps the lines and the time of that look.
    """
    inp, ident = payload.get("tool_input") or {}, payload.get("tool_use_id") or ""
    transcript = payload.get("transcript_path") or ""
    if not ident:
        raise CannotTell("the tool call has no id")
    heads = output(["git", "for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads"], project).split()
    if payload.get("tool_name") == "SendMessage":
        calls = calls_of(transcript, str(inp.get("to") or ""))
        runs = sorted((r for r in all_runs(project) if r["id"] in calls), key=lambda r: r["time"])[-1:]
        if not runs:
            return
        agent, text = runs[0]["agent"], str(inp.get("message") or "")
    else:
        runs, agent, text = [], str(inp.get("subagent_type")), f"{inp.get('prompt')} {inp.get('description')}"
    branch = named_first(heads, text)
    if not branch:
        for run in runs:
            save(project, ident, agent, run["branch"], transcript, run["files"], run["committed"], run["time"])
        return
    folder = worktrees(project).get(branch)
    committed = committed_lines(project, output(["git", "merge-base", "origin/main", branch], project).strip(), branch)
    save(project, ident, agent, branch, transcript, current_lines(folder) if folder else committed, committed)


def records(transcript: str, wanted: list[str]):
    """The transcript's records whose line holds one of `wanted`. It can be tens of megabytes."""
    if not transcript or not os.path.exists(transcript):
        return
    with open(transcript, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if any(w in line for w in wanted):
                try:
                    record = json.loads(line)
                except ValueError:
                    continue
                if isinstance(record, dict):
                    yield record


def blocks(record: dict) -> list[dict]:
    message = record.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    return [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []


def text_of(block: dict) -> str:
    content = block.get("content")
    if isinstance(content, list):
        return " ".join(str(b.get("text", "")) for b in content if isinstance(b, dict))
    return str(content or "")


def calls_of(transcript: str, to: str) -> set[str]:
    """The calls, refused ones left out, that started or wrote to the agent `to` names, by its id or the name it was given."""
    found: set[str] = set()
    if not to:
        return found
    for record in records(transcript, [to]):
        for b in blocks(record):
            if b.get("type") == "tool_use" and isinstance(b.get("input"), dict) \
                    and to == b["input"].get({"Agent": "name", "Task": "name", "SendMessage": "to"}.get(b.get("name"), "")):
                found.add(str(b.get("id")))
            elif b.get("type") == "tool_result" and text_of(b).startswith("Async agent launched") \
                    and f"agentId: {to}" in text_of(b):
                found.add(str(b.get("tool_use_id")))
    # A refused call showed the agent nothing. One that started and was cut short did.
    for record in records(transcript, sorted(found)):
        for b in blocks(record):
            if b.get("type") == "tool_result" and b.get("is_error"):
                found.discard(str(b.get("tool_use_id")))
    return found


def states(transcript: str, idents: set[str]) -> dict[str, str]:
    """{tool call: done | failed | running}; a call the transcript does not hold is left out."""
    found: dict[str, str] = {}
    messages: set[str] = set()  # the calls that only wrote to an agent
    for record in records(transcript, sorted(idents)):
        if record.get("type") == "queue-operation":
            # A background agent reports here. Only the harness writes this record.
            text = record.get("content")
            if isinstance(text, str):
                ident = re.search(r"<tool-use-id>([^<]+)</tool-use-id>", text)
                status = re.search(r"<status>([^<]+)</status>", text)
                if ident and status and ident.group(1) in idents and found.get(ident.group(1)) != "done":
                    found[ident.group(1)] = "done" if status.group(1) == "completed" else "failed"
            continue
        for b in blocks(record):
            if b.get("type") == "tool_use" and b.get("id") in idents:
                found.setdefault(b["id"], "running")
                if b.get("name") == "SendMessage":
                    messages.add(b["id"])
            elif b.get("type") == "tool_result" and b.get("tool_use_id") in idents:
                ident, body = b["tool_use_id"], text_of(b)
                if b.get("is_error"):
                    found[ident] = "failed"
                elif ident in messages:
                    # Only a message that woke a finished agent is a second look.
                    found.setdefault(ident, "running")
                    if "Resuming agent" not in body:
                        found[ident] = "failed"
                elif not body.startswith("Async agent launched"):
                    found[ident] = "done"  # a foreground run returns its report
    return found


class Memory:
    """What the agents have seen of this repository, and which of them this session is waiting for."""

    def __init__(self, where: str, transcript: str, branch: str, agents: set[str], base: str):
        self.where, self.base = where, base
        self.seen: dict[str, Lines] = {}
        self.latest: dict[str, dict] = {}  # each agent's last finished run on this branch
        self.running: set[str] = set()
        runs: dict[str, list[dict]] = {}
        for run in all_runs(where):
            if run["agent"] in agents:
                runs.setdefault(run["transcript"], []).append(run)
        for path, group in runs.items():
            state = states(path, {r["id"] for r in group})
            for run in group:
                if state.get(run["id"]) == "done":
                    seen = self.seen.setdefault(run["agent"], {})
                    for name, marks in run["files"].items():
                        seen.setdefault(name, set()).update(marks)
                    if run["branch"] == branch and run["time"] >= self.latest.get(run["agent"], run)["time"]:
                        self.latest[run["agent"]] = run
                elif state.get(run["id"]) == "running" and run["branch"] == branch and path == transcript:
                    self.running.add(run["agent"])

    def unseen(self, agent: str, files: list[str], lines: Lines) -> tuple[int, int]:
        """(changed lines of `files` the agent has not seen, all of them)."""
        seen = self.seen.get(agent, {})
        total = {f: lines.get(f, {FILE}) for f in files}
        return (sum(len(marks - seen.get(f, set())) for f, marks in total.items()),
                sum(len(marks) for marks in total.values()))

    def gone(self, agent: str, governed, lines: Lines) -> int:
        """Committed lines its last run on this branch saw that the branch no longer changes.

        A guard the branch added and then dropped leaves no trace in the diff; only this shows it. What
        was not committed at the time does not count, since it may never have been meant for the branch,
        and neither does a change that has reached `main`.
        """
        count = 0
        for path, marks in self.latest.get(agent, {"committed": {}})["committed"].items():
            lost = set(marks) - lines.get(path, set()) - {FILE} if governed(path) else set()
            if lost:
                there = {digest(line.strip()) for line in self.on_main(path)}
                count += sum((m[0] == "+" and m[1:] not in there) or (m[0] == "-" and m[1:] in there) for m in lost)
        return count

    def on_main(self, path: str) -> list[str]:
        """The file where the branch left `main`; no lines when it is not there."""
        if not output(["git", "ls-tree", "--full-tree", "--name-only", self.base, "--", path], self.where):
            return []
        return output(["git", "show", f"{self.base}:{path}"], self.where).split("\n")
