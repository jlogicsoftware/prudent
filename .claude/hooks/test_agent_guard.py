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

    def run(self, command=None, events=(), session=None, cwd=None):
        self.n += 1
        transcript = os.path.join(self.root, "transcript.jsonl")
        with open(transcript, "w") as f:
            for e in events:
                f.write(json.dumps(e) + "\n")
        payload = {"tool_name": "Bash", "tool_input": {"command": command}, "cwd": cwd or self.root,
                   "session_id": session or f"s{self.n}", "transcript_path": transcript}
        p = subprocess.run([sys.executable, GUARD], input=json.dumps(payload), capture_output=True, text=True,
                           env=dict(os.environ, CLAUDE_PROJECT_DIR=self.root))
        return p.returncode, p.stderr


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
    hooks = json.load(f)["hooks"]["PreToolUse"]
wired = {m for h in hooks if any("agent_guard.py" in x["command"] for x in h["hooks"]) for m in h["matcher"].split("|")}
check("settings.json wires it to Bash", wired == {"Bash"}, wired)

print("\n" + ("all tests passed" if not FAILURES else f"{len(FAILURES)} FAILED: {FAILURES}"))
sys.exit(1 if FAILURES else 0)
