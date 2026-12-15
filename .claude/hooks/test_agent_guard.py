#!/usr/bin/env python3
"""Tests for agent_guard.py. Run: python3 .claude/hooks/test_agent_guard.py"""
import json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
GUARD = os.path.join(HERE, "agent_guard.py")
FAILURES = []


def check(name, cond, detail=""):
    print(("  ok   " if cond else "  FAIL ") + name + ("" if cond else " :: " + str(detail)[:400]))
    if not cond:
        FAILURES.append(name)


def git(root, *args):
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args], cwd=root, check=True,
                   capture_output=True)


def put(root, path, text):
    full = os.path.join(root, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "w") as f:
        f.write(text)


def start(ident, agent, brief="Review feature/x."):
    return {"type": "assistant", "message": {"content": [
        {"type": "tool_use", "name": "Agent", "id": ident, "input": {"subagent_type": agent, "prompt": brief}}]}}


def result(ident, text, error=False):
    return {"type": "user", "message": {"content": [
        {"type": "tool_result", "tool_use_id": ident, "is_error": error, "content": text}]}}


def note(ident, status="completed"):
    return {"type": "queue-operation", "operation": "enqueue", "content":
            f"<task-notification><tool-use-id>{ident}</tool-use-id><status>{status}</status></task-notification>"}


def ran(agent):
    return [start(agent, agent), result(agent, "MERGE-READY")]


class Repo:
    """A repository whose HEAD differs from origin/main by `files`."""

    def __init__(self, files, before=None):
        self.root = os.path.realpath(tempfile.mkdtemp())
        self.n = 0
        os.makedirs(os.path.join(self.root, ".claude", "hooks"))
        shutil.copy(os.path.join(HERE, "agent-rules.json"), os.path.join(self.root, ".claude", "hooks"))
        git(self.root, "init", "-q", "-b", "main")
        for p, t in {"seed.txt": "x\n", **(before or {})}.items():
            put(self.root, p, t)
        git(self.root, "add", "-A", "--", *{"seed.txt": 1, **(before or {})})
        git(self.root, "commit", "-qm", "base")
        git(self.root, "update-ref", "refs/remotes/origin/main", "HEAD")
        git(self.root, "checkout", "-qb", "feature/x")
        for p, t in files.items():
            put(self.root, p, t)
        git(self.root, "add", "--", *files)
        git(self.root, "commit", "-qm", "change")

    def transcript(self, events, name="transcript"):
        path = os.path.join(self.root, ".git", name + ".jsonl")
        with open(path, "w") as f:
            for e in events:
                f.write(json.dumps(e) + "\n")
        return path

    def launches(self, events, name="transcript", only=None):
        """Run the hook for each agent call in `events`, as Claude Code does before the call."""
        path = self.transcript(events, name)
        for e in events:
            for b in e["message"]["content"] if isinstance(e, dict) and e.get("type") == "assistant" else []:
                if b["name"] in ("Agent", "SendMessage") and only in (None, b["id"]):
                    out = self.hook(hook_event_name="PreToolUse", tool_name=b["name"], tool_input=b["input"],
                                    tool_use_id=b["id"], transcript_path=path)
                    check("an agent may always start", out[0] == 0 and "could not" not in out[2], out) \
                        if out[0] or out[2] else None

    def run(self, command=None, events=(), session=None, cwd=None, forget=True):
        """`gh pr create` after `events`. Agents in them saw the branch as it is now, unless forget=False."""
        self.n += 1
        if forget:
            shutil.rmtree(os.path.join(self.root, ".git", "claude-agent-runs"), ignore_errors=True)
            self.launches(events)
        return self.hook(hook_event_name="PreToolUse", tool_name="Bash", tool_input={"command": command},
                         cwd=cwd or self.root, session_id=session or f"s{self.n}",
                         transcript_path=self.transcript(events))[:2]

    def commit(self, files, message="more"):
        for p, t in files.items():
            put(self.root, p, t)
        git(self.root, "add", "--", *files)
        git(self.root, "commit", "-qm", message)

    def hook(self, env=None, **payload):
        payload = {"cwd": self.root, "session_id": "s", **payload}
        p = subprocess.run([sys.executable, GUARD], input=json.dumps(payload), capture_output=True, text=True,
                           env={**os.environ, "CLAUDE_PROJECT_DIR": self.root, **(env or {})})
        return p.returncode, p.stderr, p.stdout


DOCS = ran("docs-and-tickets")
BOTH = ran("pr-reviewer") + DOCS
CREATE = "gh pr create --title 'x' --body 'y'"
JAVA = {"server/src/main/java/prudent/A.java": "class A {}\n"}

print("which agents a change needs")
r = Repo(JAVA)
rc, err = r.run(CREATE)
check("server code needs the reviewer", rc == 2 and "pr-reviewer" in err, err)
check("and no other agent", not any(a in err for a in ("local-merge", "l10n", "device-verify", "regression")), err)
check("the file is named", "A.java" in err, err)
rc, err = Repo({"docs/NOTES.md": "x\n"}).run(CREATE)
check("a documents-only change needs none", rc == 0, err)
rc, err = Repo({"local/prudent_local_store/lib/src/x.dart": "//\n"}).run(CREATE)
check("the Local store needs both reviewers", rc == 2 and "local-merge-reviewer" in err and "pr-reviewer" in err, err)
rc, err = Repo({"packages/prudent_ui/lib/l10n/prudent_uk.arb": "{}\n"}).run(CREATE)
check("strings need the wording check", rc == 2 and "l10n-reviewer" in err, err)
rc, err = Repo({"packages/prudent_proto/lib/generated/a.pb.dart": "//\n"}).run(CREATE)
check("generated code alone needs none", rc == 0, err)
old = {"packages/prudent_ui/lib/a.dart": "".join(f"// {i}\n" for i in range(60))}
rc, err = Repo({"packages/prudent_ui/lib/a.dart": "//\n"}, before=old).run(CREATE)
check("a rewrite needs the regression check", "regression-guard" in err, err)
rc, err = Repo({"packages/prudent_ui/lib/a.dart": old["packages/prudent_ui/lib/a.dart"] + "//\n"}, before=old).run(CREATE)
check("an addition does not", rc == 2 and "regression-guard" not in err, err)

print("what counts as having run")
rc, err = r.run(CREATE, ran("pr-reviewer"))
check("the documents pass is still owed after the review", rc == 2 and "docs-and-tickets" in err and "pr-reviewer" not in err, err)
rc, err = r.run(CREATE, ran("pr-reviewer") + DOCS)
check("with both reports it passes", rc == 0, err)
bg = [start("t1", "pr-reviewer"), result("t1", "Async agent launched successfully.")]
rc, err = r.run(CREATE, bg)
check("a background run still going blocks", rc == 2 and "Still running" in err and "Start these" not in err and "After the findings" in err, err)
rc, err = r.run(CREATE, DOCS + bg + [note("t1")])
check("a finished background run passes", rc == 0, err)
rc, err = r.run(CREATE, bg + [note("t1", "failed")])
check("a failed background run does not", rc == 2 and "Start these" in err, err)
rc, err = r.run(CREATE, [start("t1", "pr-reviewer"), result("t1", "Agent type not found", True)])
check("a refused start does not", rc == 2, err)
rc, err = r.run(CREATE, bg + [result("other", note("t1")["content"])])
check("a notification quoted in tool output does not", rc == 2, err)
rc, err = r.run(CREATE, ran("general-purpose"))
check("another agent does not", rc == 2, err)

print("code written after the review")


def java(first, count):
    return "".join(f"int field{i} = {i};\n" for i in range(first, first + count))


def message(ident, to, text="Look at feature/x again."):
    return {"type": "assistant", "message": {"content": [
        {"type": "tool_use", "name": "SendMessage", "id": ident, "input": {"to": to, "message": text}}]}}


late = Repo({"server/A.java": java(0, 100)})
late.launches(BOTH)
rc, err = late.run(CREATE, BOTH, forget=False)
check("the reviewed code passes", rc == 0, err)
late.commit({"server/A.java": java(0, 100) + java(100, 20)})
rc, err = late.run(CREATE, BOTH, forget=False)
check("a small fix of the findings passes", rc == 0, err)
late.commit({"server/B.java": java(200, 40)})
rc, err = late.run(CREATE, BOTH, forget=False)
check("a new piece of code does not", rc == 2 and "has seen part" in err and "pr-reviewer" in err, err)
again = [start("t1", "pr-reviewer"), result("t1", "Async agent launched successfully. agentId: a1b2c3"), note("t1"),
         message("m1", "a1b2c3"), result("m1", '{"success":true,"message":"Resuming agent a1b2c3"}')]
late.launches(again[:1] + BOTH)
late.commit({"server/C.java": java(400, 60)})
rc, err = late.run(CREATE, again[:3] + BOTH, forget=False)
check("still owed before the second look", rc == 2 and "pr-reviewer" in err, err)
late.launches(again + BOTH, only="m1")
rc, err = late.run(CREATE, again + BOTH, forget=False)
check("a second look that is going on is waited for", rc == 2 and "Still running" in err, err)
rc, err = late.run(CREATE, again + [note("m1")] + BOTH, forget=False)
check("a message to the same agent is a second look", "pr-reviewer" not in err and "docs-and-tickets" in err, err)
queued = again[:4] + [result("m1", '{"success":true,"message":"Message queued"}')]
late.launches(queued + BOTH)
late.commit({"server/D.java": java(600, 60)})
late.launches(queued + BOTH, only="m1")
rc, err = late.run(CREATE, queued + BOTH, forget=False)
check("a message that woke nobody is not", rc == 2 and "Still running" not in err, err)
check("a foreground report that quotes a launch is a report",
      late.run(CREATE, [start("t9", "pr-reviewer"), result("t9", "It prints Async agent launched, \"success\":true")]
               + DOCS)[0] == 0)

asked = Repo(JAVA)
question = again[:3] + [message("m1", "a1b2c3", "What did you mean by finding 2?")] + again[4:] + [note("m1")]
asked.launches(question + BOTH, only="t1")
asked.launches(DOCS)
asked.commit({"server/E.java": java(0, 500)})
asked.launches(question + BOTH, only="m1")
rc, err = asked.run(CREATE, question + BOTH, forget=False)
check("a question to the agent is not a second look", rc == 2 and "pr-reviewer" in err, err)
refused = again[:3] + [message("m3", "a1b2c3"), result("m3", "The user declined.", True)]
nameless = refused + question[3:]
asked.launches(refused + BOTH, only="m3")
asked.launches(nameless + BOTH, only="m1")
rc, err = asked.run(CREATE, nameless + BOTH, forget=False)
check("nor is a question after a refused second look", rc == 2 and "pr-reviewer" in err, err)
cut_short = Repo(JAVA)
resumed = again[:2] + [note("t1", "failed")] + question[3:]
cut_short.launches(resumed + BOTH)
rc, err = cut_short.run(CREATE, resumed + DOCS, forget=False)
check("a run that stopped and was woken to finish counts", rc == 0, err)

shrunk = Repo({"server/A.java": java(0, 200)})
shrunk.launches(BOTH)
shrunk.commit({"server/A.java": java(0, 40)})
rc, err = shrunk.run(CREATE, BOTH, forget=False)
check("taking out reviewed lines is owed a look", rc == 2 and "160 lines" in err, err)
whole = Repo({"server/A.java": java(0, 50), "server/B.java": java(100, 50)})
whole.launches(BOTH)
git(whole.root, "rm", "-q", "server/B.java")
git(whole.root, "commit", "-qm", "drop")
rc, err = whole.run(CREATE, BOTH, forget=False)
check("and so is taking out a whole file", rc == 2, err)

shrunk.launches(again[:3] + BOTH)
rc, err = shrunk.run(CREATE, again[:3] + BOTH, forget=False)
check("which a second look settles", rc == 0, err)
later = again[:3] + [message("m2", "a1b2c3", "What did finding 2 mean?"), again[4], note("m2")]
later[4] = result("m2", again[4]["message"]["content"][0]["content"])
shrunk.launches(later + BOTH, only="m2")
rc, err = shrunk.run(CREATE, later + BOTH, forget=False)
check("and a question afterwards does not undo", rc == 0, err)
put(shrunk.root, "server/A.java", java(0, 40) + java(500, 40))
rc, err = shrunk.run(CREATE, again[:3] + BOTH)
check("uncommitted lines in a reviewed file do not hold the PR", rc == 0, err)

landed = Repo({"server/A.java": java(0, 60), "server/B.java": java(100, 100)}, before={"server/C.java": java(700, 50)})
landed.commit({"server/C.java": java(700, 5)})
landed.launches(BOTH)
git(landed.root, "switch", "-q", "main")
landed.commit({"server/A.java": java(0, 60), "server/C.java": java(700, 5)}, "part of it lands first")
git(landed.root, "update-ref", "refs/remotes/origin/main", "HEAD")
git(landed.root, "switch", "-q", "feature/x")
git(landed.root, "merge", "-q", "--no-edit", "main")
rc, err = landed.run(CREATE, BOTH + ran("regression-guard"), forget=False)
check("part of the branch landing on main first asks for nothing", rc == 0, err)

passing = Repo(JAVA)
git(passing.root, "branch", "feature/other", "main")
rc, err = passing.run(CREATE, [start("t", "pr-reviewer", "Review feature/other. Do not touch feature/x."),
                               result("t", "ok")] + DOCS)
check("a branch mentioned in passing is not reviewed", rc == 2 and "pr-reviewer" in err, err)
for name in ('server/a"b.java', "server/a\\b.java"):
    odd = Repo({name: java(0, 5)})
    rc, err = odd.run(CREATE, BOTH)
    check(f"a file called {name} can pass", rc == 0, err)
put(odd.root, ".git/claude-agent-runs/broken.json", "")
rc, err = odd.run(CREATE, BOTH, forget=False)
check("an unreadable note blocks and is named", rc == 2 and "broken.json" in err, err)

moved = Repo({"server/A.java": java(0, 50)})
moved.launches(BOTH)
git(moved.root, "switch", "-q", "main")
moved.commit({"server/Other.java": java(900, 80)}, "main moves on")
git(moved.root, "update-ref", "refs/remotes/origin/main", "HEAD")
git(moved.root, "switch", "-q", "feature/x")
git(moved.root, "merge", "-q", "--no-edit", "main")
rc, err = moved.run(CREATE, BOTH, forget=False)
check("merging main asks for nothing new", rc == 0, err)
git(moved.root, "branch", "-m", "feature/renamed")
rc, err = moved.run(CREATE, BOTH, forget=False)
check("nor does another name for the branch", rc == 0, err)

early = Repo({"server/A.java": "x\n"})
put(early.root, "server/New.java", java(0, 50))
early.launches(BOTH, "other-session")
early.commit({"server/New.java": java(0, 50)})
rc, err = early.run(CREATE, forget=False)
check("a review of uncommitted work, made in another session, counts", rc == 0, err)
early.transcript([], "other-session")
rc, err = early.run(CREATE, forget=False)
check("but not one that other session never finished", rc == 2, err)

print("the end of a turn")


def wrote(path):
    return {"type": "assistant", "message": {"content": [
        {"type": "tool_use", "name": "Edit", "id": "e", "input": {"file_path": path}}]}}


DART = "local/prudent_local_store/lib/src/x.dart"
store = Repo({"docs/NOTES.md": "x\n"})
put(store.root, DART, java(0, 20))
mine = [wrote(os.path.join(store.root, DART))]


def stop(events, session, **more):
    return store.hook(hook_event_name="Stop", transcript_path=store.transcript(events), session_id=session, **more)


rc, err, _ = stop(mine, "e1")
check("an offline-store change is asked about early", rc == 2 and "local-merge-reviewer" in err, err)
check("and only that agent", "pr-reviewer" not in err, err)
rc, err, _ = stop(mine, "e1")
check("once", rc == 0, err)
rc, err, _ = stop(mine, "e2", stop_hook_active=True)
check("not while another hook holds the turn", rc == 0, err)
rc, err, _ = stop([], "e3")
check("not for what this session did not write", rc == 0, err)
look = [start("l1", "local-merge-reviewer"), result("l1", "Async agent launched successfully.")]
store.launches(look)
rc, err, _ = stop(mine + look, "e4")
check("not while the agent is looking", rc == 0, err)
rc, err, _ = stop(mine + look + [note("l1")], "e5")
check("nor after it has looked", rc == 0, err)
orphan = os.path.join(tempfile.mkdtemp(), "orphan")
git(store.root, "worktree", "add", "-q", "--detach", orphan)
git(orphan, "switch", "-q", "--orphan", "unrelated")
git(orphan, "commit", "-q", "--allow-empty", "-m", "x")
rc, err, _ = stop(mine + look, "e7")
check("an unrelated history in another checkout is stepped over", rc == 0 and not err, err)
put(store.root, ".claude/hooks/agent-rules.json", "{")
rc, err, _ = stop(mine, "e6")
check("a failure is said but never holds the turn", rc == 1 and "could not look" in err, (rc, err))

print("after a merge")
done = Repo(JAVA)
tip = subprocess.run(["git", "rev-parse", "HEAD"], cwd=done.root, capture_output=True, text=True).stdout.strip()
stub = os.path.join(tempfile.mkdtemp(), "gh")


def merged(command, answer, code=0, event="PostToolUse"):
    with open(stub, "w") as f:
        f.write(f"#!/bin/sh\necho \"$@\" > '{stub}.args'\ncat <<'E'\n{json.dumps(answer)}\nE\nexit {code}\n")
    os.chmod(stub, 0o755)
    rc, err, out = done.hook(hook_event_name=event, tool_name="Bash", tool_input={"command": command},
                             env={"PATH": os.path.dirname(stub) + os.pathsep + os.environ["PATH"]})
    return rc, json.loads(out)["hookSpecificOutput"]["additionalContext"] if out else "", open(stub + ".args").read()


PULL = {"number": 7, "state": "MERGED", "headRefName": "feature/x", "headRefOid": tip, "isCrossRepository": False}
rc, text, args = merged("gh pr merge 7 -m -d | tail -1", PULL)
check("the clean-up is handed over", rc == 0 and "The last step" in text and done.root in text
      and "at the merged commit" in text and "NOT" not in text, text)
check("the PR number is read past the method flag", "pr view 7 " in args, args)
rc, text, _ = merged("gh pr merge 7 --squash", {**PULL, "headRefOid": "0" * 40})
check("a branch with more commits is not to be deleted", "NOT at the merged commit" in text, text)
rc, text, _ = merged("gh pr merge 7 -d", PULL, event="PostToolUseFailure")
check("a merge whose branch could not be deleted is seen", "The last step" in text, text)
rc, text, _ = merged("gh pr merge 7 --auto", {**PULL, "state": "OPEN"})
check("nothing is said when it did not merge", rc == 0 and not text, text)
rc, text, _ = merged("gh pr merge 7", {**PULL, "isCrossRepository": True})
check("a fork's branch is not mistaken for ours", "fork" in text and done.root not in text, text)
rc, text, _ = merged("gh pr merge 7", {}, 1)
check("an unreadable PR is said", rc == 0 and "could not tell" in text, text)

print("offers")
ui = Repo({"packages/prudent_ui/lib/a.dart": "//\n"})
rc, err = ui.run(CREATE, ran("pr-reviewer") + DOCS, session="same")
check("a screen change is offered for a look", rc == 2 and "Offer these" in err and "device-verify" in err
      and "visual-verify" in err and "Start these" not in err, err)
rc, err = ui.run(CREATE, ran("pr-reviewer") + DOCS, session="same")
check("once: a no does not block the PR", rc == 0, err)
rc, err = ui.run(CREATE, session="same")
check("but a required review still does", rc == 2 and "Offer these" not in err, err)

print("which branch a run belongs to")
for brief, counts in {
    "Review feature/x, range origin/main...feature/x": True,
    "Review `feature/x`": True,
    "Review origin/feature/x.": True,
    "Review refs/heads/feature/x": True,
    "Review feature/xyz": False,
    "Review feature/x-2": False,
    "Review feature/x/y": False,
    "Review the change": False,
}.items():
    rc, err = r.run(CREATE, DOCS + [start("t", "pr-reviewer", brief), result("t", "ok")])
    check(f"{'counts' if counts else 'does not count'}: {brief}", (rc == 0) == counts, err)
rc, err = r.run("gh pr create --head feature/y", BOTH)
check("--head names another branch", rc == 2, err)

print("reading the command")
for name, command in {
    "after other commands": "git push -q && gh pr create --title \"it's\" --body x",
    "with the repo flag first": "gh -R o/r pr create -t x -b y",
    "after a heredoc": "cat > b.md <<'E'\nit's text\nE\ngh pr create --body-file b.md",
    "over several lines": "gh pr create \\\n  --title x",
    "after a variable": "GH_HOST=github.com gh pr create",
    "after an empty skip": "SKIP_AGENTS= gh pr create",
    "in a quoted substitution": 'URL="$(gh pr create -t x)"',
    "in backticks": "URL=`gh pr create -t x`",
    "in quoted backticks": 'echo "`gh pr create -t x`"',
    "after a comment with an apostrophe": "# it's ready\ngh pr create",
    "after a trailing comment": "git push # don't force\ngh pr create",
    "in a condition": "if true; then gh pr create; fi",
    "in braces": "{ gh pr create; }",
    "negated": "! gh pr create",
    "under timeout": "timeout 60 gh pr create",
    "under env": "env -i A=b gh pr create",
    "under time": "time gh pr create",
    "in bash -c": "bash -lc 'cd . && gh pr create'",
    "in a subshell with a redirection": "(gh pr create 2>&1) | tail -1",
    "with a body from a heredoc": "gh pr create --body \"$(cat <<'E'\nit's (done\nE\n)\"",
    "after a here-string": "cat <<<word\ngh pr create",
    "with an unclosed quote": "echo 'oops\ngh pr create",
    "after a skipped one": "SKIP_AGENTS='reviewed elsewhere' gh pr create; gh pr create",
    "after a skip without words": "SKIP_AGENTS=12345678 gh pr create",
    "after a skip that says nothing": "SKIP_AGENTS=1 gh pr create",
}.items():
    rc, err = r.run(command)
    check(f"seen {name}", rc == 2, err)
for name, command in {
    "other gh commands": "gh pr view 12",
    "a mention in quotes": "echo 'then gh pr create'",
    "a mention in a heredoc": "cat > b.md <<'E'\ngh pr create\nE",
    "a mention in a comment": "ls # then gh pr create",
    "a mention in a commit message": "git commit -m \"then gh pr create\"",
    "a search": "grep -rn 'gh pr merge' docs",
    "a heredoc with a hyphen in its tag": "cat > b.md <<'END-X'\nit's gh pr create\nEND-X",
    "short help": "gh pr create -h",
    "help": "gh pr create --help",
    "a merge": "gh pr merge 12 --squash",
    "a merge it cannot read": "gh pr merge 12 --body 'oops",
    "a skip with a reason": "git push && SKIP_AGENTS=\"reviewed in another session\" gh pr create",
}.items():
    rc, err = r.run(command)
    check(f"let through: {name}", rc == 0, err)
rc, err = r.run(f"cd '{r.root}' && {CREATE}", cwd=tempfile.gettempdir())
check("follows `cd` into a worktree", rc == 2 and "pr-reviewer" in err and "could not tell" not in err, err)
rc, err = r.run(CREATE, ran("pr-reviewer"), cwd=tempfile.gettempdir())
check("outside a repository it blocks and says so", rc == 2 and "could not tell" in err, err)

rc, err = r.run('cd "$W" && gh pr create', BOTH)
check("a variable in `cd` is explained", rc == 2 and "literal path" in err, err)

docs = Repo({"docs/NOTES.md": "x\n"})
for command in ("git commit -m x && git push && gh pr create", "git switch other; gh pr create",
                "git -C . checkout other && bash -c 'gh pr create'"):
    rc, err = docs.run(command)
    check(f"the branch changes in the same command: {command}", rc == 2 and "on its own" in err, err)
rc, err = docs.run("git add x && git push -u origin HEAD && gh pr create")
check("a push in the same command is fine", rc == 0, err)
rc, err = docs.run("gh pr create && git switch main")
check("and so is a switch afterwards", rc == 0, err)

print("other repositories, git settings and broken input")
other = Repo(JAVA)
os.remove(os.path.join(other.root, ".claude", "hooks", "agent-rules.json"))
rc, err = r.run(f"cd {other.root} && gh pr create")
check("another repository without rules is left alone", rc == 0, err)
tree = os.path.join(tempfile.mkdtemp(), "old")
git(r.root, "worktree", "add", "-q", "-b", "feature/old", tree, "origin/main")
put(tree, "server/B.java", "class B {}\n")
git(tree, "add", "server/B.java")
git(tree, "commit", "-qm", "b")
rc, err = r.run(f"cd {tree} && gh pr create")
check("an older worktree of this repository takes the project's rules", rc == 2 and "pr-reviewer" in err, err)
for key, value in {"diff.noprefix": "true", "color.ui": "always", "diff.external": "true"}.items():
    git(r.root, "config", key, value)
    rc, err = r.run(CREATE)
    check(f"{key} does not hide the files", rc == 2 and "A.java" in err, err)
    git(r.root, "config", "--unset", key)
rc, err = Repo({"server/zażółć plik.java": "x\n"}).run(CREATE)
check("a path with spaces and other letters is read", rc == 2 and "zażółć" in err, err)
rc, err = r.run(CREATE, [["tool_result"], {"message": "tool_result"}, {"message": {"content": ["tool_result"]}}] + BOTH)
check("odd transcript lines are stepped over", rc == 0, err)
rules_file = os.path.join(r.root, ".claude", "hooks", "agent-rules.json")
good = open(rules_file).read()
for name, text in {"a list": "[]", "no JSON": "{", "a misspelt mode": good.replace('"mode": "run"', '"mode": "runn"', 1),
                   "a misspelt option": good.replace('"early"', '"erly"', 1),
                   "a rule without a label": good.replace('"label"', '"lable"', 1)}.items():
    put(r.root, ".claude/hooks/agent-rules.json", text)
    rc, err = r.run(CREATE, BOTH)
    check(f"rules that are {name} block", rc == 2 and "could not tell" in err, (rc, err))
put(r.root, ".claude/hooks/agent-rules.json", good)

print("the rules themselves")
with open(os.path.join(HERE, "agent-rules.json")) as f:
    rules = json.load(f)["rules"]
agents = {n[:-3] for n in os.listdir(os.path.join(HERE, "..", "agents")) if n.endswith(".md")}
check("every agent has a moment, and every rule an agent", {x["agent"] for x in rules} == agents,
      {x["agent"] for x in rules} ^ agents)
check("modes are known", all(x["mode"] in ("run", "offer") for x in rules))
with open(os.path.join(HERE, "..", "settings.json")) as f:
    hooks = json.load(f)["hooks"]
wired = {(event, m) for event, groups in hooks.items() for h in groups
         if any("agent_guard.py" in x["command"] for x in h["hooks"]) for m in h.get("matcher", "").split("|")}
check("settings.json wires every moment", wired == {("PreToolUse", "Bash"), ("PreToolUse", "Agent"), ("PreToolUse", "Task"),
      ("PreToolUse", "SendMessage"), ("PostToolUse", "Bash"), ("PostToolUseFailure", "Bash"), ("Stop", "")}, wired)

print("\n" + ("all tests passed" if not FAILURES else f"{len(FAILURES)} FAILED: {FAILURES}"))
sys.exit(1 if FAILURES else 0)
