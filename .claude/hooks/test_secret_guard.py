#!/usr/bin/env python3
"""Tests for secret_guard.py. Every secret here is invented."""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
GUARD = os.path.join(HERE, "secret_guard.py")
SETTINGS = os.path.join(HERE, "..", "settings.json")
FAILURES = []

FAKE = "not-a-real-secret-0123456789"
FAKE_TOKEN = "ghp_" + "a1B2" * 9


def check(name, cond, detail=""):
    print(("  ok   " if cond else "  FAIL ") + name + ("" if cond else "  " + str(detail)))
    if not cond:
        FAILURES.append(name)


def run(root, payload, *argv):
    return subprocess.run([sys.executable, GUARD, *argv], input=json.dumps(payload), capture_output=True, text=True,
                          cwd=root, env=dict(os.environ, CLAUDE_PROJECT_DIR=root))


def pre(root, tool, tool_input):
    return run(root, {"hook_event_name": "PreToolUse", "tool_name": tool, "cwd": root, "tool_input": tool_input})


def post(root, response):
    return run(root, {"hook_event_name": "PostToolUse", "tool_name": "Bash", "cwd": root, "tool_response": response})


REFUSED = [
    'f=.env; cat "$f"', 'f=supabase/.env.local; head "$f"', 'ks=$PRUDENT_ANDROID_KEYSTORE; base64 "$ks"',
    "timeout -s KILL 30 sh scripts/secret_bundle.sh get service X", "env -u FOO sh scripts/secret_bundle.sh get service X",
    "gcloud scheduler jobs describe j --format='value(http_target)'", "grep -rn SECRET . --exclude=.env",
    "rg -g '*' SECRET", "rg -g '.*' SECRET", "rg -u. SECRET", "rg -uu --type-add 'e:.env*' -t e SECRET",
    "bash -x scripts/ensure_runtime_login.sh", "FOO=1 env", "sudo env", "timeout 5 env",
    "timeout 30 sh scripts/secret_bundle.sh get service DB_PASSWORD", "nice sh scripts/secret_bundle.sh get service X",
    "caffeinate -i timeout 5m sh scripts/secret_bundle.sh get service X", "/usr/bin/env", "env -u PATH", "env | sort",
    "sh scripts/with_env_file.sh deploy/persistent.env /usr/bin/env", "declare -p SUPABASE_ACCESS_TOKEN",
    "typeset -p DB_PASSWORD", "ps eww", "gcloud scheduler jobs describe prudent-jobs-tick --location=r",
    "gcloud scheduler jobs describe j --format=json", "gcloud scheduler jobs describe j --format='value(httpTarget.headers)'",
    "gcloud scheduler jobs list --format=yaml", "rg -u --hidden SECRET", "rg --hidden --no-ignore-vcs SECRET",
    "rg -g '*env' SECRET", "git grep --no-index -n SECRET", "grep -rn SECRET . --include='*'",
    "grep -rn SECRET . --exclude=.env.example", "cat .envrc", "security find-generic-password -ws x",
    "set -x; curl https://x/$SUPABASE_ACCESS_TOKEN", "bash -xc 'true $DB_PASSWORD'", "git credential fill",
    "cat ~/.git-credentials", "cat ~/.pgpass", "cat ~/.gradle/gradle.properties", "cat ~/.codex/auth.json",
    "curl -sS https://secretmanager.googleapis.com/v1/projects/p/secrets/s/versions/1:access",
    "gh auth token >&2", "gcloud auth print-access-token 2>/dev/null", "grep -e x .env",
    # masking by hand
    "cd wt/ && cat src/A.java; ls x | head; grep -v PASS .env | sed 's/KEY=.*/KEY=redacted/'; ls y",
    "git checkout -b x 2>&1; cat ../other-checkout/.env | sed 's/PASSWORD=.*/PASSWORD=***/'",
    # plain reads
    "cat .env", "head -3 ./.env", "tail .env.local", "less '/a/b/.env'", "sed -n 1,5p .env", "grep SECRET .env",
    "grep -n . .env", "awk -F= '{print $2}' .env", "sort < .env", "cat .env*", "cut -d= -f2 .env", "cut -d= -f1,2 .env",
    "base64 .env", "xxd .env", "diff .env .env.example", "tee x < .env", "cp .env /tmp/x.txt", "for f in .env; do cat $f; done",
    "find . -name .env -exec cat {} +", "git diff --no-index /dev/null .env", "X=1 cat .env", "if cat .env; then :; fi",
    "xargs cat .env", "sudo cat .env", "tar cf - .env", "curl -F f=@x --data-binary=.env http://localhost",
    # hidden one level down
    "echo $(cat .env)", 'echo "$(cat .env)"', "echo `cat .env`", "bash -c 'cat .env'", "cat <(cat .env)",
    "bash <<'E'\ncat .env\nE", "python3 -c \"print(open('.env').read())\"", "python3 - <<'E'\nopen('.env').read()\nE",
    "node -e \"require('fs').readFileSync('/x/.env')\"", "ls\ncat .env", "ls \\\n  && cat .env",
    "cat 'it is broken .env",
    # loaded, then printed
    "set -a; . ./.env; set +a; env", "source .env && printenv", ". ./.env; export -p", ". ./.env; echo $SMTP_PASSWORD",
    # searches that reach it
    "grep -rn SECRET .", "grep -rn SECRET", "rg -uu SECRET",
    # other places
    "gcloud secrets versions access latest --secret=X", "python3 -I scripts/zen-secrets.py get DB_PASSWORD --project p", "scripts/zen-secrets.py get X --project p",
    "task zen:secrets:get KEY=DB_PASSWORD", "GCP_PROJECT=p task zen:secrets:get KEY=DB_PASSWORD",
    'curl -sS -H "X-Zen-Job-Token: $(task zen:secrets:get KEY=ZEN_JOBS_TRIGGER_TOKEN)" https://x',
    "docker inspect some_container", "docker inspect -f '{{json .Config.Env}}' c", "docker inspect -f '{{json .}}' c",
    "docker exec c env", "docker exec c sh -c 'printenv'", "docker compose config",
    "security find-generic-password -s x -w", "docker exec -i c printenv", "docker exec c cat /proc/1/environ",
    "docker exec c cat /work/config/application.properties",
    "gcloud auth print-access-token", "gcloud auth application-default print-access-token",
    "gh auth token", "gh auth token --user someone", "gh auth status --show-token", "echo $(gh auth token)",
    "supabase projects api-keys --project-ref x", "supabase secrets list",
    # the shell's own environment
    "env", "env | grep SUPA", "printenv", "printenv | sort", "export -p", "export", "declare -x", "set",
    "printenv SUPABASE_ACCESS_TOKEN", "echo $SUPABASE_ACCESS_TOKEN", 'echo "key=${SUPABASE_SECRET_KEY}"',
    "printf '%s' \"$DB_PASSWORD\"", "echo $DB_PASSWORD | cat",
    # keys and saved logins
    "cat android/key.properties", "base64 upload.jks", "openssl pkcs12 -in cert.p12", "cat AuthKey_1.p8",
    "find . \\( -name .env \\) -exec cat {} \\;", "cat ~/.netrc", "cat ~/.supabase/access-token", "cat ~/.config/gh/hosts.yml", "cat ~/.docker/config.json",
    "cat ~/.config/gcloud/application_default_credentials.json", "grep token $HOME/.config/gcloud/credentials.db",
    # curl -v prints the request's own headers: this is how the production storage key leaked
    "scripts/secret_bundle.sh get service SUPABASE_SECRET_KEY", "sh scripts/secret_bundle.sh get migrate DB_PASSWORD",
    "GCP_PROJECT=p sh scripts/secret_bundle.sh get service APP_DB_PASSWORD", "bash scripts/secret_bundle.sh get service X",
    "echo $(sh scripts/secret_bundle.sh get migrate DB_URL)", "db=$(sh scripts/secret_bundle.sh get migrate DB_PASSWORD); echo ok",
    'curl -sS -H "X-Zen-Job-Token=$(sh scripts/secret_bundle.sh get service ZEN_JOBS_TRIGGER_TOKEN)" https://x',
    "sh -x scripts/secret_bundle.sh check", "scripts/with_env_file.sh deploy/persistent.env env",
    "sh scripts/with_env_file.sh deploy/persistent.env printenv", "sh scripts/with_env_file.sh deploy/persistent.env sh -c 'echo $DB_PASSWORD'",
    "sh scripts/with_env_file.sh deploy/persistent.env sh scripts/secret_bundle.sh get service X",
    "sh scripts/with_env_file.sh .env printenv", "zsh -ic env", "bash -c printenv", "eval env",
    "echo $PRUDENT_ANDROID_KEYSTORE_PASSWORD", "printenv PRUDENT_ANDROID_KEY_PASSWORD", 'base64 "$PRUDENT_ANDROID_KEYSTORE"',
    "cat supabase/.env.local", "cat supabase/.env.keys", "cat ../jZen/.env", "grep -rn SECRET ../jZen", "tail ~/.zsh_history",
    "cat ~/.m2/settings.xml", "security dump-keychain -d",
    'curl -v -H "Authorization: Bearer $KEY" https://x', "curl -sSv -H 'apikey: abc' https://x",
    'curl --trace-ascii - -H "apikey: $SUPABASE_KEY" https://x', "curl -v -u me:pw https://x",
]

ALLOWED = [
    "rg env", "rg -n env", "rg -w env", "git log --grep env", "ls env", "rm -rf env", "which env",
    "python3 -m venv env", "git add server/env", "grep -rn SECRET . --exclude='.env*'", "rg -g '*.dart' SECRET",
    "sh scripts/ensure_runtime_login.sh",
    "cp .env wt/.env 2>/dev/null", 'GH_TOKEN="$(gh auth token --user a || gh auth token)" gh pr create --fill',
    "PRUDENT_ANDROID_KEYSTORE=$HOME/keys/release.jks task build:local:runners:release",
    "grep -n '.env' README.md", "grep -n '.jks' scripts/verify_local_release.py",
    "gcloud auth print-access-token >/dev/null 2>&1 || echo no-login", "timeout 30 ./mvnw test", "env -i PATH=/bin ./x",
    "ps aux", "ps -o pid,etime -p 1", "gcloud scheduler jobs describe j --format='value(state)'",
    "gcloud scheduler jobs list", "rg --hidden SECRET", "grep -rn SECRET . --include='*.dart'", "set -x; ./mvnw test",
    "declare -p PATH", "cat client/android/gradle.properties", "git grep -n SECRET",
    "sh scripts/secret_bundle.sh check", "GCP_PROJECT=p scripts/secret_bundle.sh check service",
    "sh scripts/secret_bundle.sh keys service", "sh scripts/secret_bundle.sh name migrate",
    "openssl rand -base64 32 | sh scripts/secret_bundle.sh set service ZEN_JOBS_TRIGGER_TOKEN",
    "printf '%s' \"$DB_PASSWORD\" | sh scripts/secret_bundle.sh set migrate DB_PASSWORD",
    "cat scripts/secret_bundle.sh", "grep -n get scripts/secret_bundle.sh", "python3 scripts/test_secret_bundle.py",
    "sh scripts/with_env_file.sh deploy/persistent.env task verify:mail-templates:hosted", "task deploy:persistent",
    "cat server/src/test/resources/secret-bundle.properties", "echo $SUPABASE_KEY", "printenv PRUDENT_ANDROID_KEY_ALIAS",
    "echo \"${PRUDENT_ANDROID_KEYSTORE_PASSWORD:+set}\"", "test -f \"$PRUDENT_ANDROID_KEYSTORE\" && echo yes",
    "python3 scripts/android_release_signing.py check", "supabase start", "zsh -ic 'echo ${SUPABASE_ACCESS_TOKEN:+set}'",
    "curl -v http://localhost:8080/", 'curl -sS -H "Authorization: Bearer $KEY" https://x', "curl -sSD - https://x",
    "ls -la", "cat .env.example", "cat deploy/persistent.env", "test -f .env && echo yes", "[ -f .env ] || exit 1",
    "ls -la .env", "cp .env.example .env", "cp /a/.env .env", "cp $R/.env wt/.env", "cp .env wt/", "rm -f .env",
    "cut -d= -f1 .env", "grep -q '^KEY=.' .env && echo set", "grep -c = .env", "set -a; . ./.env; set +a; ./mvnw test",
    "source .env && ./mvnw -q test", "git check-ignore .env", "find . -maxdepth 2 -name .env",
    "docker run --env-file .env image", "docker run --env-file=.env image", "echo 'X=1' >> .env",
    "git commit -m 'docs: say how to fill .env in'", "echo 'copy the .env file'", "grep -rnE '\\.env' scripts",
    "gh issue create --title x --body 'never cat the .env file'", "cat > x.md <<'E'\nrun cat .env\nE",
    "grep -rn foo src", "grep -rln SECRET .", "grep -rn SECRET . --exclude='.env*'", "rg SECRET",
    "echo \"it's process.env.X\"", "node -e 'console.log(process.env.HOME)'", "# cat .env\nls",
    "docker inspect -f '{{.State.Status}}' c", "docker exec c psql -U postgres -c 'select 1'", "docker ps",
    "env FOO=1 ./mvnw test", "gcloud secrets list", "python3 -I scripts/zen-secrets.py check --project p",
    "python3 .claude/hooks/secret_guard.py scan target", "pbpaste | task zen:secrets:set KEY=DB_PASSWORD", "task zen:secrets:check",
    "for i in 1 2; do echo $i; done", "x=$(git rev-parse HEAD); echo \"$x\"", "./scripts/run-dev.sh",
    "printf '%s' \"$DB_PASSWORD\" | task zen:secrets:set KEY=DB_PASSWORD",
    'GH_TOKEN="$(gh auth token --user someone)" gh pr create --fill', "TOKEN=$(gcloud auth print-access-token)",
    "gh auth status", "supabase status", "set -euo pipefail", "set -a", "export ZEN_ENV=dev", "declare -a xs=(1 2)",
    "printenv PATH ZEN_ENV", 'echo "${SUPABASE_ACCESS_TOKEN:+set}"', 'echo "${#DB_PASSWORD}"',
    "find . -name '*.jks'", "find . \\( -name '.env*' -o -name '*.p12' \\) -not -path '*/x/*'", "ls ~/.config/gcloud/", "cat ~/.config/gh/config.yml",
    "cat server/.mvn/wrapper/maven-wrapper.properties",
    "cat server/src/main/resources/application.properties",
]


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = os.path.join(os.path.realpath(tmp), "repo")
        sibling = os.path.join(os.path.dirname(root), "jZen")
        os.mkdir(sibling)
        with open(os.path.join(sibling, ".env"), "w") as fh:
            fh.write("SIBLING_TOKEN=sibling-" + FAKE + "\n")
        subprocess.run(["git", "init", "-q", root], check=True)
        for d in ("src", "scripts", "wt", "out"):
            os.mkdir(os.path.join(root, d))
        with open(os.path.join(root, ".env"), "w") as fh:
            fh.write(f'# c\nDB_PASSWORD=postgres\nOAUTH_SECRET="{FAKE}"\nSUPABASE_URL=http://localhost:54321\n')

        with open(os.path.join(root, ".env.local"), "w") as fh:
            fh.write("OTHER_URL=x\n")

        for cmd in REFUSED:
            p = pre(root, "Bash", {"command": cmd})
            check("refused: " + cmd.replace("\n", "\\n")[:70], p.returncode == 2 and "secret guard" in p.stderr, p)
        for cmd in ALLOWED:
            p = pre(root, "Bash", {"command": cmd})
            check("allowed: " + cmd.replace("\n", "\\n")[:70], p.returncode == 0, p.stderr[:120])

        sub = {"hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": os.path.join(root, "src"),
               "tool_input": {"command": "grep -rn SECRET .."}}
        check("refused: recursive search from a subfolder", run(root, sub).returncode == 2)

        for tool, inp, code in [
            ("Read", {"file_path": root + "/.env"}, 2), ("Read", {"file_path": root + "/.env.local"}, 2),
            ("Edit", {"file_path": ".env"}, 2), ("Write", {"file_path": root + "/wt/.env"}, 2),
            ("SendUserFile", {"files": ["a.md", root + "/.env"]}, 2), ("Grep", {"path": ".env"}, 2),
            ("Read", {"file_path": "/h/.netrc"}, 2), ("Read", {"file_path": root + "/android/key.properties"}, 2),
            ("Read", {"file_path": root + "/.env.example"}, 0), ("Read", {"file_path": root + "/src/env.ts"}, 0),
        ]:
            p = pre(root, tool, inp)
            check(f"{tool} {inp} -> {code}", p.returncode == code, p)

        p = post(root, {"stdout": f"a {FAKE} b {FAKE_TOKEN}", "stderr": "", "interrupted": False})
        check("redacts: no value is left in the hook's answer", FAKE not in p.stdout and FAKE_TOKEN not in p.stdout)
        out = json.loads(p.stdout)["hookSpecificOutput"]
        check("redacts: keeps the output's shape", out["updatedToolOutput"] == {
            "stdout": "a [REDACTED OAUTH_SECRET] b [REDACTED GitHub token]", "stderr": "", "interrupted": False}, out)
        check("redacts: says which secret", "OAUTH_SECRET" in out["additionalContext"])
        p = post(root, {"stdout": "", "stderr": "> Authorization: Bearer " + FAKE_TOKEN[4:] + "\n> apikey: " + "k" * 40})
        check("redacts: curl's request headers", FAKE_TOKEN[4:] not in p.stdout and "k" * 40 not in p.stdout, p.stdout)
        p = post(root, {"file": {"content": f"1\t{FAKE}", "numLines": 1}, "list": [FAKE]})
        check("redacts: nested output", FAKE not in p.stdout and "REDACTED" in p.stdout)
        p = post(root, {"stdout": "x sibling-" + FAKE})
        check("redacts: a value of the sibling jZen's file", "[REDACTED SIBLING_TOKEN]" in p.stdout, p.stdout)
        public = "SUPABASE_KEY=sb_publishable_" + "p" * 30
        os.environ["SUPABASE_KEY"] = public.split("=")[1]
        p = post(root, {"stdout": public})
        check("leaves the publishable key alone", p.stdout == "", p.stdout)
        del os.environ["SUPABASE_KEY"]

        p = post(root, {"stdout": "DB_PASSWORD=postgres http://localhost:54321", "stderr": ""})
        check("leaves ordinary output alone", p.returncode == 0 and p.stdout == "", p)

        os.environ["FAKE_ACCESS_TOKEN"] = "exported-" + FAKE
        p = post(root, {"stdout": "x exported-" + FAKE})
        check("redacts: a secret the shell exports", "[REDACTED FAKE_ACCESS_TOKEN]" in p.stdout, p.stdout)
        del os.environ["FAKE_ACCESS_TOKEN"]

        wt = os.path.join(os.path.dirname(root), "linked")
        git = ["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com"]
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "x"], check=True)
        subprocess.run(git + ["worktree", "add", "-q", "--detach", wt], check=True)
        p = run(wt, {"hook_event_name": "PostToolUse", "cwd": wt, "tool_response": {"stdout": FAKE}})
        check("worktree: knows the main checkout's values", "REDACTED OAUTH_SECRET" in p.stdout, p.stdout)
        check("worktree: refuses a read", pre(wt, "Bash", {"command": f"cat {root}/.env"}).returncode == 2)

        for i, folder in enumerate(("client", "server", "admin", "supabase", "local/app")):
            os.makedirs(os.path.join(root, folder), exist_ok=True)
            with open(os.path.join(root, folder, ".env.local"), "w") as fh:
                fh.write(f"SUB{i}_TOKEN=folder-{i}-{FAKE}\n")
            p = post(root, {"stdout": f"x folder-{i}-{FAKE}"})
            check(f"redacts: a value from {folder}/", f"[REDACTED SUB{i}_TOKEN]" in p.stdout, p.stdout)
        deeper = os.path.join(wt, "src")
        os.mkdir(deeper)
        with open(os.path.join(wt, ".env"), "w") as fh:
            fh.write(f"WT_TOKEN=worktree-{FAKE}\n")
        p = subprocess.run([sys.executable, GUARD], capture_output=True, text=True, cwd=deeper,
                           env=dict(os.environ, CLAUDE_PROJECT_DIR=deeper),
                           input=json.dumps({"hook_event_name": "PostToolUse", "cwd": deeper,
                                             "tool_response": {"stdout": "worktree-" + FAKE}}))
        check("redacts: the worktree's own file, from a subfolder", "[REDACTED WT_TOKEN]" in p.stdout, p.stdout)
        os.environ["FAKE_PATH_TOKEN"] = "/path/to/a/token-file"
        p = post(root, {"stdout": "/path/to/a/token-file"})
        check("leaves a path alone", p.stdout == "", p.stdout)
        del os.environ["FAKE_PATH_TOKEN"]

        leak = os.path.join(root, "out", "log.txt")
        with open(leak, "w") as fh:
            fh.write("x " + FAKE)
        p = run(root, {}, "scan", os.path.join(root, "out"), root + "/src")
        check("scan: names the file and the key, not the value",
              "log.txt: OAUTH_SECRET" in p.stdout and FAKE not in p.stdout + p.stderr, p)

        check("garbage on stdin is ignored", subprocess.run([sys.executable, GUARD], input="x", text=True).returncode == 0)

    with open(SETTINGS, encoding="utf-8") as fh:
        settings = json.load(fh)
    hooks = settings["hooks"]
    for event, tool in [("PreToolUse", "Bash"), ("PreToolUse", "Read"), ("PreToolUse", "Edit"), ("PostToolUse", "Bash"),
                        ("PostToolUse", "Read")]:
        wired = any(tool in h["matcher"].split("|") and any("secret_guard" in x["command"] for x in h["hooks"])
                    for h in hooks.get(event, []))
        check(f"settings.json runs it: {event} {tool}", wired)
    for tool in ("Monitor", "mcp__terminal__run_in_terminal"):
        check(f"settings.json runs it: PreToolUse {tool}",
              any(tool in h["matcher"].split("|") and any("secret_guard" in x["command"] for x in h["hooks"])
                  for h in hooks["PreToolUse"]))
    with open(os.path.join(HERE, "..", "..", ".codex", "hooks.json"), encoding="utf-8") as fh:
        codex = json.load(fh)["hooks"]
    for event in ("PreToolUse", "PostToolUse"):
        check(f".codex/hooks.json runs it: {event}",
              any("secret_guard" in x["command"] for h in codex.get(event, []) for x in h["hooks"]))
    deny = settings["permissions"].get("deny", [])
    check("settings.json denies reading signing keys and saved logins",
          {"Read(**/*.jks)", "Read(**/key.properties)", "Read(~/.config/gh/hosts.yml)"} <= set(deny))
    # a deny on .env also refuses `cut -d= -f1`, `grep -q` and `cp` of it (tried with Claude Code 2.1.347)
    check("settings.json leaves .env to the guard", not any("/.env" in r for r in deny))

    print(f"\n{len(FAILURES)} FAILED: {FAILURES}" if FAILURES else "\nall tests passed")
    return 1 if FAILURES else 0


if __name__ == "__main__":
    sys.exit(main())
