#!/usr/bin/env python3
"""Keep secrets out of tool output.

Whatever a command prints is saved in the agent's transcript and sent to the model. A `sed` or `grep -v` that
masks the lines one thought of still shows the ones one did not, so this guard does not trust masking by hand.

  PreToolUse   refuses a command or a file tool that would show a secrets file, a signing key, a tool's saved
               login, a container's environment, the shell's environment or a Secret Manager value. Loading a
               secrets file, copying it as a secrets file, testing that it exists and listing its key NAMES stay
               allowed.
  PostToolUse  the net below: replaces any secret value (from the local secrets file, or of a well-known shape)
               in the output with `[REDACTED ...]` before the model sees it. It does not run for a failed command.

It stops accidents, not an attacker: a program can always read a file this cannot see it reading.

By hand, to learn WHERE a secret leaked without showing it:

    python3 .claude/hooks/secret_guard.py scan PATH...      # prints file: KEY NAMES, never a value
"""

from __future__ import annotations

import fnmatch
import glob
import json
import os
import re
import shlex
import subprocess
import sys

# Files other than `.env` whose contents are a secret: signing keys (the Android release keystore, also when named
# by its variable), the saved logins of the tools the deploy tasks drive, and shell histories.
OTHER_SECRET_FILES = (r"key\.properties|[\w*-]*\.(?:jks|keystore|p12|p8)|\.netrc|application_default_credentials\.json|"
                      r"credentials\.db|access_tokens\.db|\.zsh_history|\.bash_history|\.git-credentials|\.pgpass|\$\{?PRUDENT_ANDROID_KEYSTORE\}?")
# Named only together with their directory: `hosts.yml` and `config.json` alone mean nothing.
SECRET_LOCATIONS = (r"\.supabase/access-token|\.config/gh/hosts\.yml|\.docker/config\.json|\.m2/settings\.xml|"
                    r"\.gradle/gradle\.properties|\.codex/auth\.json|\.claude/\.credentials\.json|"
                    r"\.config/gcloud(?:/[^'\"`\s]*)?")

# A whole word that is a path to a secrets file: `.env`, `x/.env.local`; not `.env.example`, `persistent.env`.
ENV_PATH = re.compile(r"(?:.*/)?\.env(?!\.example)(?:rc|[.*?\[{][^/]*)?")
SECRET_PATH = re.compile(rf"{ENV_PATH.pattern}|(?:.*/)?(?:{OTHER_SECRET_FILES})|.*(?:{SECRET_LOCATIONS})")
# The same inside program text: a quoted string that ends in the file's name.
ENV_IN_CODE = re.compile(r"""['"/]\.env(?!\.example)(?:\.[\w-]+|\*)?['"`]""")
ENV_ANYWHERE = re.compile(r"(?<![\w.\\-])\.env(?!\.example)(?![\w-])")

SECRET_KEY = re.compile(r"SECRET|PASSWORD|TOKEN|PRIVATE|(?:^|_)KEY(?:$|_)", re.I)
# Names that match and are public: the publishable key (ADR-085) and the name of a key inside the keystore.
PUBLIC_NAMES = re.compile(r"SUPABASE_KEY|SB_PUBLISHABLE_KEY|\w*KEY_ALIAS")
# `${NAME:+set}` and `${#NAME}` print no value, so neither is matched.
SECRET_VAR = re.compile(r"\$\{?\w*(?:SECRET|PASSWORD|TOKEN|_KEY)\w*(?!\w|:?\+)", re.I)
# A secret piped straight into the command that stores it is never shown.
PIPED_SECRET = re.compile(r"\b(?:echo|printf)\b[^;&|\n]*\|(?=\s*(?:[A-Z_]+=\S+\s+)*"
                          r"(?:docker login|task zen:secrets:set|gcloud secrets (?:create|versions add)|"
                          r"(?:(?:ba)?sh\s+)?\S*secret_bundle\.sh\s+set)\b)")
# A login token caught in a variable is not printed; `GH_TOKEN="$(gh auth token ...)"` is how a PR is opened.
TOKEN_COMMAND = r"(?:gh auth token|gcloud auth print-(?:access|identity)-token)[^()|;&]*"
CAPTURED_TOKEN = re.compile(rf"""\b(\w+)=("?)\$\({TOKEN_COMMAND}(?:\|\|\s*{TOKEN_COMMAND})*\)\2""")
MIN_VALUE = 12  # shorter values ("postgres") are not secrets and would redact ordinary words

SHAPES = [
    ("Google OAuth secret", re.compile(r"GOCSPX-[\w-]{20,}")),
    ("GitHub token", re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_\w{40,})")),
    ("Supabase secret", re.compile(r"\b(?:sb_secret_[\w-]{20,}|sbp_[a-f0-9]{40})")),
    ("Brevo key", re.compile(r"\bx(?:keysib|smtpsib)-[a-f0-9]{40,}[\w-]*")),
    ("Google access token", re.compile(r"\bya29\.[\w-]{30,}")),
    ("authorization header", re.compile(r"(?i)(?<=authorization: bearer )[\w.~+/=-]{24,}|(?<=apikey: )[\w.~+/=-]{24,}")),
    ("private key", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----[A-Za-z0-9+/=\s\\]{40,}")),
]

HARMLESS = {"test", "[", "[[", "ls", "stat", "rm", "touch", "chmod", "du", "wc", "cd", "realpath", "basename",
            "dirname", "readlink", "file"}
INTERPRETERS = re.compile(r"^(python[\d.]*|node|ruby|perl|php|awk|deno|bun|tsx|ts-node|jshell)$")
SHELLS = {"sh", "bash", "zsh", "dash", "eval"}
PREFIXES = {"if", "then", "else", "elif", "do", "while", "until", "!", "{", "}", "time", "command", "exec", "sudo",
            "nohup", "env", "xargs", "timeout", "gtimeout", "nice", "caffeinate", "stdbuf"}
# these take options and numbers of their own before the command they run
WRAPPERS = {"env", "timeout", "gtimeout", "nice", "caffeinate", "stdbuf", "sudo", "xargs"}
SEPARATORS = set(";&|()\n")
HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_]\w*)\1")


# ---------------------------------------------------------------------------------------------------------------
# shell text
# ---------------------------------------------------------------------------------------------------------------

def split_heredocs(command: str) -> tuple[str, list[tuple[str, str]]]:
    """The command without heredoc bodies, and (the line that opened it, body) for each."""
    out, bodies = [], []
    lines = command.split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        out.append(line)
        i += 1
        for m in HEREDOC.finditer(line):
            body = []
            while i < len(lines) and lines[i].strip() != m.group(2):
                body.append(lines[i])
                i += 1
            i += 1
            bodies.append((line, "\n".join(body)))
    return "\n".join(out), bodies


def segments(text: str) -> list[list[str]]:
    """Simple commands, as word lists. `<`, `>` and `>>` stay as words of their own. ValueError on unclosed quotes."""
    text = re.sub(r"\\\n", " ", text)
    text = re.sub(r"(?m)^\s*#.*$", "", text)
    # `find . \( -name x \)` and `-exec ... \;`: an escaped one is an argument, not the end of the command
    text = re.sub(r"(?<!\\)\\([();])", "_", text)
    lexer = shlex.shlex(text, posix=True, punctuation_chars=";&|()<>\n")
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    lexer.commenters = ""
    result: list[list[str]] = [[]]
    for word in lexer:
        if word and set(word) <= SEPARATORS:
            result.append([])
        else:
            result[-1].append(word)
    return [s for s in result if s]


# options whose value is the next word
VALUED = {"timeout": {"-s", "-k", "--signal", "--kill-after"}, "gtimeout": {"-s", "-k", "--signal", "--kill-after"},
          "env": {"-u", "--unset", "-C", "--chdir"}, "sudo": {"-u", "-g"}}


def command_start(words: list[str]) -> int:
    """Where the command proper begins: after `if`, `timeout 5`, `NAME=value` and the like."""
    i, wrappers = 0, set()
    while i < len(words) - 1:
        word = words[i]
        name = os.path.basename(word)
        if name in PREFIXES or re.match(r"^\w+=", word):
            wrappers |= {name} & WRAPPERS
        elif wrappers and any(word in VALUED.get(w, ()) for w in wrappers):
            i += 1
        elif not (wrappers and re.match(r"^(?:-.*|\d+(?:\.\d+)?[smhd]?)$", word)):
            break
        i += 1
    # a valued option may have run past the end: there is always a last word to stand for the command
    return min(i, max(len(words) - 1, 0))


def strip_prefixes(words: list[str]) -> list[str]:
    """The command proper: without `if`, `env`, `NAME=value` and the like in front of it."""
    return words[command_start(words):]


def substitutions(word: str) -> list[str]:
    return [word[word.index("$(") + 2:word.rindex(")")]] if "$(" in word and ")" in word else []


def is_secret_name(name: str) -> bool:
    return bool(SECRET_KEY.search(name)) and not PUBLIC_NAMES.fullmatch(name)


def is_env(word: str) -> bool:
    if word.startswith("--exclude"):
        return False
    if SECRET_PATH.fullmatch(word):
        return True
    return "=" in word and bool(SECRET_PATH.fullmatch(word.split("=", 1)[1]))


# ---------------------------------------------------------------------------------------------------------------
# what is refused
# ---------------------------------------------------------------------------------------------------------------

def env_files(cwd: str) -> list[str]:
    """Every `.env` file this checkout can reach: its own, the main checkout's and the sibling jZen's."""
    roots = {os.path.realpath(cwd)}
    if os.environ.get("CLAUDE_PROJECT_DIR"):
        roots.add(os.path.realpath(os.environ["CLAUDE_PROJECT_DIR"]))
    for root in list(roots):
        try:
            out = subprocess.run(["git", "-C", root, "rev-parse", "--path-format=absolute", "--git-common-dir",
                                  "--show-toplevel"], capture_output=True, text=True, timeout=5).stdout.split("\n")
        except (OSError, subprocess.SubprocessError):
            continue
        if out[0]:
            roots.add(os.path.realpath(os.path.dirname(out[0])))
        if len(out) > 1 and out[1]:
            roots.add(os.path.realpath(out[1]))
    roots.update(os.path.realpath(os.path.join(root, "..", "jZen")) for root in list(roots))
    found: set[str] = set()
    for root in roots:
        for pattern in (".env*", "apps/*/*/.env*", "client/.env*", "server/.env*", "admin/.env*", "supabase/.env*",
                        "local/*/.env*"):
            found.update(glob.glob(os.path.join(glob.escape(root), pattern)))
    return sorted(p for p in found if os.path.isfile(p) and ENV_PATH.fullmatch(p))


def option_values(args: list[str], *names: str) -> list[str]:
    """The values given to any of these options, as `--x=v`, `--x v` or `-xv`."""
    values = []
    for i, a in enumerate(args):
        for n in names:
            if a == n:
                values += args[i + 1:i + 2]
            elif a.startswith(n + "=") or (len(n) == 2 and a.startswith(n) and len(a) > 2):
                values.append(a[len(n):].lstrip("="))
    return values


def recursive_search_hits_env(words: list[str], cwd: str) -> bool:
    name, args = os.path.basename(words[0]), words[1:]
    if name == "git" and args[:1] == ["grep"] and ("--no-index" in args or "--no-exclude-standard" in args):
        name, args = "grep", ["-r", *args[1:]]
    flags = [w for w in args if w.startswith("-")]
    short = "".join(f[1:] for f in flags if not f.startswith("--"))
    if re.search(r"[qlc]", short) or any(f.startswith(("--files", "--quiet", "--count")) for f in flags):
        return False
    files = env_files(cwd)
    if name in ("grep", "egrep", "fgrep", "ugrep"):
        if not re.search(r"[rR]", short) and "--recursive" not in flags:
            return False
        include, exclude = option_values(args, "--include"), option_values(args, "--exclude")
        files = [f for f in files
                 if (not include or any(fnmatch.fnmatch(os.path.basename(f), g) for g in include))
                 and not any(fnmatch.fnmatch(os.path.basename(f), g) for g in exclude)]
    elif name == "rg":
        globs = option_values(args, "-g", "--glob")
        # any -g that matches a file overrides the ignore rules
        globbed = [f for f in files for g in globs
                   if not g.startswith("!") and fnmatch.fnmatch(os.path.basename(f), g)]
        hidden = "--hidden" in flags or "." in short
        types = option_values(args, "--type-add")
        unignored = "uu" in short or any(f.startswith("--no-ignore") for f in flags) or ("u" in short and hidden) \
            or any("env" in t for t in types)
        if not unignored:
            files = globbed
        elif any(f.startswith("--type") for f in flags) and not any("env" in t for t in types):
            return False
        files = [f for f in files
                 if not any(g.startswith("!") and fnmatch.fnmatch(os.path.basename(f), g[1:]) for g in globs)]
    else:
        return False
    values = option_values(args, "-g", "--glob", "--include", "--exclude", "--type-add", "-t", "--type")
    paths = [w for w in args if not w.startswith("-") and w not in values][1:] or ["."]
    for p in paths:
        base = os.path.realpath(os.path.join(cwd, os.path.expanduser(p)))
        if any(f.startswith(base.rstrip("/") + "/") for f in files):
            return True
    return False


def file_words(words: list[str]) -> list[str]:
    """The words that can name a file: not `NAME=value` in front of the command, not a search's pattern."""
    i = 0
    while i < len(words) and re.match(r"^\w+=", words[i]):
        i += 1
    words = words[i:] or words
    if words and os.path.basename(words[0]) in ("grep", "egrep", "fgrep", "rg") \
            and not any(re.match(r"^-[A-Za-z]*[ef]|^--(?:regexp|file)", w) for w in words):
        for j in range(1, len(words)):
            if not words[j].startswith("-"):
                return words[:j] + words[j + 1:]
    return words


def env_use_allowed(words: list[str]) -> bool:
    """May this simple command, which names a secrets file, run? Only if its output cannot hold a value."""
    if any(w in ("<", "<>") and is_env(words[i + 1]) for i, w in enumerate(words[:-1])):
        return False
    # a secrets file that is only written to is not read
    out = (">", ">>", ">|", "&>", ">&")
    read = [w for i, w in enumerate(words) if w not in out and not (i and words[i - 1] in out)
            and not (w.isdigit() and words[i + 1:i + 2] and words[i + 1] in out)]
    if not any(is_env(w) for w in read):
        return True
    read = strip_prefixes(read)
    name, args = os.path.basename(read[0]), read[1:]
    short = "".join(a[1:] for a in args if re.match(r"^-[A-Za-z]+$", a))
    if name in HARMLESS or read[0] in (".", "source") or name in ("echo", "printf"):
        return True
    if name in ("cp", "mv", "ln", "install"):
        dest = args[-1] if args else ""
        return is_env(dest) or dest == "." or dest.endswith("/")
    if name == "git":
        return bool(args) and args[0] in ("check-ignore", "ls-files", "status", "add")
    if name in ("grep", "egrep"):
        return bool(re.search(r"[qcl]", short)) or "--quiet" in args
    if name == "cut":
        return "-f1" in args and ("-d=" in args or ("-d" in args and "=" in args))
    if name == "find":
        return not any(a.startswith(("-exec", "-ok")) for a in args)
    if name == "sed":
        return bool(args) and args[0].startswith("-i")
    if name in ("docker", "supabase"):
        uses = [i for i, a in enumerate(args) if is_env(a)]
        return "config" not in args and all(args[i].startswith("--env-file=") or (i and args[i - 1] == "--env-file")
                                            for i in uses)
    return False


def script_args(words: list[str], script: str) -> list[str]:
    """The arguments given to `script`, run directly or through a shell; [] when this command does not run it."""
    i = 0
    if os.path.basename(words[0]) in SHELLS | {".", "source"}:
        i = 1
        while i < len(words) - 1 and words[i].startswith("-"):
            i += 1
    return words[i + 1:] if i < len(words) and os.path.basename(words[i]) == script else []


def other_source(words: list[str]) -> str | None:
    """Places other than the secrets file that print secrets."""
    text = " ".join(words)
    name = os.path.basename(words[0])
    # sent to /dev/null, nothing is shown: how a task checks that a login works
    silent = any(w in (">", "&>") and words[i + 1:i + 2] == ["/dev/null"] and words[i - 1] != "2"
                 for i, w in enumerate(words))
    if name == "gcloud" and "secrets versions access" in text:
        return "it prints a Secret Manager value"
    if name == "gcloud" and re.search(r"\bscheduler jobs (?:describe|list)\b", text):
        formats = re.findall(r"--format[= ](\S+(?: \S+)*)", text)
        narrow = formats and re.match(r"^(?:value|table)\(", formats[-1]) and \
            not re.search(r"(?i)header|http_?target[,)]", formats[-1])
        if not narrow and ("describe" in words or formats):
            return "a scheduler job's description holds its token header (use --format='value(state)')"
    if name == "git" and words[1:3] == ["credential", "fill"]:
        return "it prints a saved password"
    if name == "curl" and re.search(r"secretmanager\.googleapis\.com\S*:access", text):
        return "it prints a Secret Manager value"
    if not silent and name == "gcloud" and re.search(r"auth (?:application-default )?print-(?:access|identity)-token|config-helper", text):
        return "it prints a login token (capture it: TOKEN=$(...))"
    if (name == "task" and re.search(r"(?:^|\s)zen:secrets:get\b", text)) or \
            ((INTERPRETERS.match(name) or name == "zen-secrets.py") and re.search(r"zen-secrets\.py\b.*\sget\b", text)):
        return "it prints a production secret"
    if script_args(words, "secret_bundle.sh")[:1] == ["get"]:
        return "it prints a production secret"
    if name in SHELLS and any(re.match(r"^-\w*x", w) for w in words[1:]) \
            and any(script_args(words, script) or words[-1].endswith("/" + script)
                    for script in ("secret_bundle.sh", "ensure_runtime_login.sh")):
        return "tracing that script prints the values it reads"
    if name == "gh" and (words[1:3] == ["auth", "token"] and not silent or
                         (words[1:3] == ["auth", "status"] and re.search(r"\s(?:-t|--show-token)\b", text))):
        return "it prints the GitHub token (capture it: GH_TOKEN=$(gh auth token ...))"
    if name == "supabase" and re.search(r"\bprojects api-keys\b|\bsecrets list\b", text):
        return "it prints a Supabase project's keys"
    why = environment_problem(words)
    if why:
        return why
    if name == "security" and re.search(r"dump-keychain\b.*\s-\w*d", text):
        return "it prints Keychain passwords"
    if name == "security" and re.search(r"find-(?:generic|internet)-password\b.*\s-\w*[wg]", text):
        return "it prints a Keychain password"
    if name == "curl":
        loud = any(re.match(r"^-[a-zA-Z]*v[a-zA-Z]*$|^--(?:verbose|trace)", w) for w in words[1:])
        if loud and re.search(r"authorization|api-?key|\$\{?\w*(?:KEY|TOKEN|SECRET|AUTH)|\s(?:-u|--user|-K|--config)\s", text, re.I):
            return "curl -v prints the request headers, the key among them (use -sS, or -D - for the answer's headers)"
    if name == "docker":
        if "inspect" in words[1:3]:
            fmt = re.search(r"(?:--format|-f)[= ](.*)", text)
            if not fmt or re.search(r"Env\b|json \.\s*\}|json \.Config\s*\}", fmt.group(1)):
                return "a container's description holds its environment (use --format with the one field you need)"
        if "exec" in words[1:3] and re.search(r"\b(?:env|printenv)(?:\s|$)|/proc/\w+/environ", text):
            return "it prints a container's environment"
        if "exec" in words[1:3] and "/work/config" in text:
            return "it reads the secrets mounted into the container"
        if "compose" in words[1:2] and "config" in words:
            return "it prints the resolved environment"
    return None


def dumps_environment(words: list[str]) -> bool:
    """`env` with options and assignments but no command to run."""
    if not words or os.path.basename(words[0]) != "env":
        return False
    rest = iter(words[1:])
    for word in rest:
        if word in ("-u", "--unset", "-C", "--chdir"):
            next(rest, None)
        elif word in (">", ">>", ">&", "&>"):
            next(rest, None)
        elif not (word.startswith("-") or re.match(r"^\w+=", word) or word.isdigit()):
            return False
    return True


def environment_problem(words: list[str]) -> str | None:
    """A dump of the shell's environment: the operator's deploy tokens are exported there."""
    name, args = os.path.basename(words[0]), words[1:]
    named = [a for a in args if not a.startswith(("-", ">", "<")) and not a.isdigit()]
    if dumps_environment(words) or (name == "printenv" and not named) \
            or (name in ("export", "declare", "typeset") and not named) or words == ["set"]:
        return "it prints the whole environment (ask for one variable: printenv ZEN_ENV)"
    if name in ("export", "declare", "typeset") and any(re.match(r"^-\w*p", a) for a in args) \
            and any(is_secret_name(a) for a in named):
        return "it prints a secret variable"
    # BSD flags without a dash: `ps eww` shows each process's environment
    if name == "ps" and args and (re.match(r"^[a-zA-Z]*e[a-zA-Z]*$", args[0]) or "-E" in args):
        return "it prints processes' environments"
    if name == "printenv" and any(is_secret_name(a) for a in named):
        return "it prints a secret variable"
    if name in ("echo", "printf") and any(is_secret_name(m.group(0).lstrip("${"))
                                          for a in args for m in SECRET_VAR.finditer(a)):
        return "it prints a secret variable (test it with: echo \"${NAME:+set}\")"
    return None


def command_problem(command: str, cwd: str, depth: int = 0) -> str | None:
    """Why this command must not run, or None."""
    if depth > 3:
        return None
    command = CAPTURED_TOKEN.sub(r"\1=captured", PIPED_SECRET.sub("true |", command))
    text, bodies = split_heredocs(command)
    for opener, body in bodies:
        consumer = re.split(r"[|;&(]", opener.split("<<")[0])[-1].split()
        name = os.path.basename(strip_prefixes(consumer)[0]) if consumer else ""
        if INTERPRETERS.match(name) and ENV_IN_CODE.search(body):
            return "a script in it reads the secrets file"
        if name in SHELLS:
            problem = command_problem(body, cwd, depth + 1)
            if problem:
                return problem
    # outside single quotes, backticks run what they hold; the tokenizer would split them at the spaces
    for inner in re.findall(r"`([^`]+)`", re.sub(r"'[^']*'", "''", text)):
        problem = command_problem(inner, cwd, depth + 1)
        if problem:
            return problem
    try:
        parts = segments(text)
    except ValueError:
        return "it names the secrets file and cannot be parsed" if ENV_ANYWHERE.search(text) else None

    for words in parts:
        core = strip_prefixes(words)
        name = os.path.basename(core[0])
        nested = [inner for word in words for inner in substitutions(word)]
        if name == "eval":
            nested.append(" ".join(core[1:]))
        elif name in SHELLS:
            nested += [word for word in core[1:] if " " in word]
            # `zsh -ic env`: what follows -c runs, one word or not
            nested += [core[i + 1] for i, word in enumerate(core[:-1]) if re.match(r"^-[a-z]*c$", word)]
        # the env-file wrapper runs what follows the file, with the operator's environment
        wrapped = script_args(core, "with_env_file.sh")[1:]
        if wrapped:
            nested.append(shlex.join(wrapped))
        for inner in nested:
            problem = command_problem(inner, cwd, depth + 1)
            if problem:
                return problem
        if name == "cd" and len(core) > 1:
            cwd = os.path.join(cwd, os.path.expanduser(core[1]))
        if INTERPRETERS.match(name) and any(ENV_IN_CODE.search(w) for w in core[1:]):
            return "a script in it reads the secrets file"
        # `env` is a prefix, so a dump of it is looked for before the prefixes are taken off
        if any(dumps_environment(words[i:]) for i in range(command_start(words) + 1)):
            return "it prints the whole environment (ask for one variable: printenv ZEN_ENV)"
        traced = (name == "set" and any(re.match(r"^-\w*x|^xtrace$", w) for w in core[1:])) or \
            (name in SHELLS and any(re.match(r"^-\w*x", w) for w in core[1:]))
        if traced and any(is_secret_name(m.group(0).lstrip("${")) for m in SECRET_VAR.finditer(command)):
            return "tracing prints the value of a secret variable"
        why = other_source(core)
        if why:
            return why
        if recursive_search_hits_env(core, cwd):
            return "a recursive search here also prints lines of the secrets file (add --exclude='.env*')"
        if any(is_env(w) for w in file_words(words)) and not env_use_allowed(words):
            return "it can print values of the secrets file"
    return None


def path_problem(tool_input: dict) -> str | None:
    paths = [tool_input.get(k) for k in ("file_path", "notebook_path", "path", "glob")]
    paths += tool_input.get("files") or []
    if any(isinstance(p, str) and SECRET_PATH.fullmatch(p) for p in paths):
        return "the tool's answer shows the file's contents"
    return None


# ---------------------------------------------------------------------------------------------------------------
# values
# ---------------------------------------------------------------------------------------------------------------

def secret_values(cwd: str) -> dict[str, str]:
    """value -> key name, for the keys of the local secrets files whose name says they are secret."""
    values: dict[str, str] = {}
    for path in env_files(cwd):
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    m = re.match(r"\s*(?:export\s+)?(\w+)\s*=\s*(.*?)\s*$", line)
                    if m and is_secret_name(m.group(1)):
                        value = m.group(2).strip("\"'")
                        if len(value) >= MIN_VALUE:
                            values[value] = m.group(1)
        except OSError:
            continue
    return values


def environment_values() -> dict[str, str]:
    """The same, for secrets the operator exported into the shell."""
    return {v: k for k, v in os.environ.items()
            if is_secret_name(k) and len(v) >= MIN_VALUE and not v.startswith("/")}


def redact(obj, values: dict[str, str], hits: set[str]):
    if isinstance(obj, str):
        for value in sorted(values, key=len, reverse=True):
            if value in obj:
                hits.add(values[value])
                obj = obj.replace(value, f"[REDACTED {values[value]}]")
        for label, shape in SHAPES:
            if shape.search(obj):
                hits.add(label)
                obj = shape.sub(f"[REDACTED {label}]", obj)
        return obj
    if isinstance(obj, list):
        return [redact(x, values, hits) for x in obj]
    if isinstance(obj, dict):
        return {k: redact(v, values, hits) for k, v in obj.items()}
    return obj


# ---------------------------------------------------------------------------------------------------------------
# entry points
# ---------------------------------------------------------------------------------------------------------------

def refuse(why: str) -> int:
    print("Blocked by the secret guard (.claude/hooks/secret_guard.py): " + why + ".\n\n"
          "Whatever a command prints is saved and sent to the model, so secrets must never be printed, not even\n"
          "with some lines masked. Do not work around this. What is allowed:\n"
          "  - key names only:    cut -d= -f1 .env\n"
          "  - is a key set:      grep -q '^KEY=.' .env && echo set\n"
          "  - load it:           set -a; . ./.env; set +a; <a command that does not print it>\n"
          "  - into a worktree:   cp <root>/.env <worktree>/.env\n"
          "  - has one leaked:    python3 .claude/hooks/secret_guard.py scan PATH...\n"
          "  - Secret Manager:    scripts/secret_bundle.sh check (names what is missing)\n"
          "If the task really needs a value, ask the owner to do that step.", file=sys.stderr)
    return 2


def scan(paths: list[str]) -> int:
    values = {v.encode(): k for v, k in secret_values(os.getcwd()).items()}
    if not values:
        print("no secrets file found, nothing to look for", file=sys.stderr)
        return 1
    found = 0
    for start in paths:
        tree = os.walk(start) if os.path.isdir(start) else [(os.path.dirname(start), [], [os.path.basename(start)])]
        for folder, _, names in tree:
            for name in names:
                path = os.path.join(folder, name)
                if ENV_PATH.fullmatch(name) or not os.path.isfile(path) or os.path.islink(path):
                    continue
                try:
                    with open(path, "rb") as fh:
                        data = fh.read()
                except OSError:
                    continue
                hit = sorted(k for v, k in values.items() if v in data)
                if hit:
                    found += 1
                    print(f"{path}: {', '.join(hit)}")
    print(f"{found} file(s) hold a secret", file=sys.stderr)
    return 0


def main() -> int:
    if len(sys.argv) > 2 and sys.argv[1] == "scan":
        return scan(sys.argv[2:])
    raw = sys.stdin.read()
    try:
        payload = json.loads(raw)
    except ValueError:
        return 0
    event = payload.get("hook_event_name")
    tool_input = payload.get("tool_input") or {}
    cwd = payload.get("cwd") or os.getcwd()

    if event == "PreToolUse":
        try:
            command = tool_input.get("command")
            why = command_problem(command, cwd) if isinstance(command, str) else path_problem(tool_input)
        except Exception as exc:  # a bug here must not open the door it guards
            why = f"the guard failed ({type(exc).__name__}) on a call that names the secrets file" \
                if ENV_ANYWHERE.search(raw) else None
        return refuse(why) if why else 0

    if event == "PostToolUse":
        hits: set[str] = set()
        clean = redact(payload.get("tool_response"), {**environment_values(), **secret_values(cwd)}, hits)
        if hits:
            print(json.dumps({"hookSpecificOutput": {
                "hookEventName": "PostToolUse",
                "updatedToolOutput": clean,
                "additionalContext": f"The secret guard removed a secret ({', '.join(sorted(hits))}) from this "
                                     "output. Do not try to read it again. Tell the owner in your next message which "
                                     "secret it was and which command showed it.",
            }}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
