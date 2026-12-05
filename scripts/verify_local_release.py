#!/usr/bin/env python3
"""Fail when Prudent Local's release rules (ADR-100 T10, T18; plan unit 11) are broken.
Run by `task verify:local-release`.

Six checks over the tree, each failing on a real violation and on a scope that matches nothing:

  A. Android refuses Auto Backup of the store (T10). The app's manifest sets
     `android:allowBackup="false"` and `android:fullBackupContent="false"`, names no
     `android:dataExtractionRules` (the Android 12 route a backup takes), and the debug and profile
     manifests do not set any of them back. Pass the MERGED manifests a build produced
     (`--merged PATH`, repeatable) and they are held to the same rule: a plugin's manifest is merged
     in and can turn a backup back on without the app's own file changing.
  B. `ZEN_SYNC` has one reader (T18). Any code mention counts, not only `fromEnvironment`. jZen's `ZenSyncPlan` refuses the define in a release build;
     that refusal holds only while nothing else reads the define and decides for itself. No Dart
     source under client/, packages/ or local/ calls `String.fromEnvironment('ZEN_SYNC'...)` or
     names `ZEN_SYNC_FOLDER` that way, so the framework's refusal is the only one there is. Not
     duplicated here, and not bypassable by a second reader.
  C. No CI workflow, and no repository action a workflow calls, sets `ZEN_SYNC`. Either one that
     baked it in would build the unencrypted development transport on the runner that makes the
     release artifacts.
  D. Prudent Local has no web runner (jZen ADR-073): no `web/` directory beside its other runners.
  E. The Android release build is never signed with the debug key and never carries a secret
     (ADR-158, jlogicsoftware/prudent#275). `android/app/build.gradle.kts` does not name the debug
     signing config, assigns no literal keystore, alias or password, and still holds the whole
     fail-loud mechanism (the variables, `verifyPrudentReleaseSigning`, its hook on `preReleaseBuild`);
     no keystore or `key.properties` file, and no password in `gradle.properties`, sits under
     `android/`; `task build:local:runners:release` runs `scripts/android_release_signing.py` before
     jZen's release task; and a workflow gives a signing password only from `secrets`. Pass the
     release APK a build produced (`--apk PATH`, repeatable) and it is held to the same rule: it is
     either unsigned (a probe) or signed with a key that is not Android's debug key, and a signature
     that cannot be read is a failure. `--unsigned-apk PATH` (CI's probe build) additionally requires
     that it carries no signature at all.

Usage: verify_local_release.py [--merged MANIFEST]... [--apk APK]... [--unsigned-apk APK]... [REPO_ROOT]
Stdlib only, 3.9 floor.
"""
import fnmatch
import os
import re
import shutil
import struct
import subprocess
import sys
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import android_release_signing as signing  # noqa: E402  (the one list of variable names)

APP = "local/prudent_local_client"
MANIFESTS = (
    f"{APP}/android/app/src/main/AndroidManifest.xml",
    f"{APP}/android/app/src/debug/AndroidManifest.xml",
    f"{APP}/android/app/src/profile/AndroidManifest.xml",
)
MAIN_MANIFEST = MANIFESTS[0]
DART_ROOTS = ("client", "packages", "local")
WORKFLOWS = ".github/workflows"
ACTIONS = ".github/actions"

ATTR = r'android:{name}\s*=\s*"([^"]*)"'
# Any literal mention of the define in code: fromEnvironment, hasEnvironment, a multi-line call, a
# constant that is passed on. Comments are removed first; test code is out of scope (it asserts on
# the define, it ships nothing).
ZEN_SYNC_LITERAL = re.compile(r"ZEN_SYNC")
# Reaching a transport, a plan, or starting sync: only sync_starter.dart may (T18). `is` checks and type
# annotations are fine. Three shapes are refused, each matched across lines and past type arguments:
#   - a call or constructor call: `ZenFolderCloud(`, `ZenFolderCloud.start<T>(`, `ZenSync.start<T>(`;
#   - a tear-off of a constructor or static method, which is a call by another name:
#     `ZenFolderCloud.new`, `ZenSharedFolderSync.start` passed as a value, `final f = ZenSync.start;`;
#   - `ZenSync.start` / `startFor` however they are written.
_TRANSPORTS = r"(?:ZenFolderCloud|ZenSharedFolderSync|ZenCloudKitSync|ZenSyncPlan)"
_TYPE_ARGS = r"(?:<[^;(){}]*>)?"
TRANSPORT_USE = re.compile(
    rf"\b{_TRANSPORTS}\s*{_TYPE_ARGS}\s*(?:\.\s*\w+\s*{_TYPE_ARGS})?\s*\("
    rf"|\b{_TRANSPORTS}\s*{_TYPE_ARGS}\s*\.\s*\w+"
    r"|\bZenSync\s*\.\s*(?:start|startFor)\b")
STARTER = "local/prudent_local_client/lib/core/sync_starter.dart"

ANDROID_DIR = f"{APP}/android"
GRADLE_FILE = f"{ANDROID_DIR}/app/build.gradle.kts"
GRADLE_PROPERTIES = f"{ANDROID_DIR}/gradle.properties"
RELEASE_TASK = "build:local:runners:release"
SIGNING_SCRIPT = "scripts/android_release_signing.py"
# The debug signing config under any spelling Gradle's Kotlin DSL offers, and `initWith`, which copies
# another build type's signing config along with the rest.
DEBUG_SIGNING = re.compile(
    r"signingConfigs\s*(?:\.\s*(?:getByName|named|findByName|maybeCreate)\s*\(\s*[\"']debug[\"']\s*\)"
    r"|\[\s*[\"']debug[\"']\s*\]|\.\s*debug\b)")
# The debug build type's signing config read through the build type (`buildTypes.getByName("debug").signingConfig`,
# `getByName("debug").signingConfig` inside a build type, `buildTypes.debug.signingConfig`).
DEBUG_BUILD_TYPE_SIGNING = re.compile(
    r"(?:getByName|named|findByName)\s*\(\s*[\"']debug[\"']\s*\)\s*\.\s*signingConfig\b"
    r"|\[\s*[\"']debug[\"']\s*\]\s*\.\s*signingConfig\b|\.\s*debug\s*\.\s*signingConfig\b")
# Every assignment of a build type's signing config must be the release one, by name; anything else, and the
# setter form, is refused whatever it points at.
SIGNING_CONFIG_ASSIGNMENT = re.compile(r"(?<![\w.])signingConfig\s*=\s*(.*)$")
RELEASE_SIGNING_CONFIG = re.compile(r'^signingConfigs\s*\.\s*getByName\s*\(\s*"release"\s*\)\s*$')
SET_SIGNING_CONFIG = re.compile(r"\bsetSigningConfig\s*\(")
INIT_WITH = re.compile(r"\binitWith\s*\(")
# A keystore, alias or password written into the build file instead of read from the environment.
LITERAL_SECRET = re.compile(r"\b(?:storePassword|keyPassword|keyAlias|storeFile)\s*=\s*(?:[Ff]ile\s*\(\s*)?[\"']")
SCAN_SKIPPED_DIRECTORIES = (".git", "node_modules", ".dart_tool", ".gradle", ".pub-cache", "build", "target")
KEYSTORE_FILES = ("*.jks", "*.keystore", "*.p12", "*.pfx", "key.properties", "keystore.properties")
# A signing password in a workflow, as a YAML mapping (`NAME: value`) or a shell assignment (`NAME=value`); the
# value is allowed only when it is exactly one `${{ secrets.NAME }}` expression (optionally quoted), or, for the
# shell form, a variable reference.
SIGNING_PASSWORD_ENV = re.compile(r"PRUDENT_ANDROID_(?:KEYSTORE|KEY)_PASSWORD\s*([:=])\s*(.*)$")
SECRET_REFERENCE = re.compile(r"""^["']?\$\{\{\s*secrets\.[A-Za-z0-9_]+\s*\}\}["']?\s*(?:#.*)?$""")
SHELL_VARIABLE = re.compile(r"""^["']?\$\{?[A-Za-z_]\w*\}?["']?(?:\s|$)""")
V1_SIGNATURE = re.compile(r"^META-INF/[^/]+\.(?:RSA|DSA|EC)$", re.IGNORECASE)
SIGNING_BLOCK_MAGIC = b"APK Sig Block 42"
DEBUG_SUBJECT = re.compile(r"CN\s*=\s*Android Debug", re.IGNORECASE)


def attribute(text: str, name: str):
    m = re.search(ATTR.format(name=name), text)
    return m.group(1) if m else None


def check_manifest(label: str, text: str, main: bool) -> "list[str]":
    """The main manifest must refuse backup outright; any other must not undo it."""
    problems = []
    for name, want in (("allowBackup", "false"), ("fullBackupContent", "false")):
        got = attribute(text, name)
        if main and got != want:
            problems.append(f'{label}: android:{name} is {got!r}, must be "{want}" (T10)')
        elif not main and got not in (None, want):
            problems.append(f'{label}: android:{name}="{got}" turns Auto Backup back on (T10)')
    if attribute(text, "dataExtractionRules") is not None:
        problems.append(f"{label}: android:dataExtractionRules names a backup or transfer rule set (T10)")
    # A merge directive that lets another manifest win over the app's own refusal.
    if re.search(r'tools:replace\s*=\s*"[^"]*(allowBackup|fullBackupContent|dataExtractionRules)', text):
        problems.append(f"{label}: tools:replace overrides a backup attribute (T10)")
    return problems


def check_android(root: Path, merged: "list[Path]") -> "list[str]":
    problems = []
    main = root / MAIN_MANIFEST
    if not main.is_file():
        return [f"{MAIN_MANIFEST} does not exist — the scope matches nothing"]
    for rel in MANIFESTS:
        path = root / rel
        if path.is_file():
            problems += check_manifest(rel, path.read_text(), rel == MAIN_MANIFEST)
    for path in merged:
        if not path.is_file():
            problems.append(f"merged manifest {path} does not exist — a build did not produce it")
            continue
        text = path.read_text()
        if "<application" not in text:
            problems.append(f"merged manifest {path} has no <application> — it is not a merged manifest")
            continue
        problems += check_manifest(f"merged manifest {path}", text, True)
    return problems


def strip_dart_comments(text: str, blank_strings: bool = False) -> str:
    """Blank `//` and `/* */` comments (block comments nest, as in Dart), keeping line numbers. With
    [blank_strings] the text of string literals is blanked too, so only code is left: an interpolated
    expression (`${…}`) is code and stays.

    A small Dart scanner, not a pattern: the one thing it must never do is read code as a comment or
    a comment as code.

    **This gate is a lexical tripwire, not a proof.** It catches the plain ways to read the define or to
    reach a transport, and what a careless edit produces; it does not evaluate Dart. Still getting
    through: `'ZEN_' + 'SYNC'`, `'${p}SYNC'`, escapes such as `'ZEN\\x5fSYNC'`, adjacent raw strings,
    `typedef M = ZenFolderCloud; M.start(...)` and `(ZenFolderCloud).start`. The real refusal is jZen's
    `ZenSyncPlan` in a release build, which `task test:local-release-refusal` proves on a built app;
    this gate only keeps a second reader from appearing by accident.

    String literals are skipped whole, so a `//` or `/*` inside one
    (`'https://…'`) hides nothing, and a define named inside a string is still seen. It handles ', ",
    raw strings (no escapes, no interpolation) and the triple-quoted forms, and it parses
    `$name` and `${ expression }` interpolation: the expression is code again, with strings and
    comments of its own, so `'${'//'} ZEN_SYNC'` cannot flip the scanner into thinking the rest of the
    line is a comment."""
    out: "list[str]" = []
    n = len(text)

    def blank(chunk: str) -> str:
        return re.sub(r"[^\n]", " ", chunk)

    def literal(chunk: str) -> str:
        return blank(chunk) if blank_strings else chunk

    def code(i: int, until_brace: bool) -> int:
        """Scan code from [i]; stop after the `}` that closes an interpolation when [until_brace]."""
        depth = 0
        while i < n:
            c = text[i]
            two = text[i:i + 2]
            if two == "//":
                j = text.find("\n", i)
                i = n if j < 0 else j
            elif two == "/*":
                depth_c, j = 1, i + 2
                while j < n and depth_c:
                    if text.startswith("/*", j):
                        depth_c, j = depth_c + 1, j + 2
                    elif text.startswith("*/", j):
                        depth_c, j = depth_c - 1, j + 2
                    else:
                        j += 1
                out.append(blank(text[i:j]))
                i = j
            elif c in "'\"":
                i = string(i)
            elif c == "{":
                depth += 1
                out.append(c)
                i += 1
            elif c == "}":
                out.append(c)
                i += 1
                if until_brace and depth == 0:
                    return i
                depth -= 1
            else:
                out.append(c)
                i += 1
        return i

    def string(i: int) -> int:
        """Scan the string literal that starts at [i]; return the index after it."""
        raw = i > 0 and text[i - 1] == "r" and not (i > 1 and (text[i - 2].isalnum() or text[i - 2] in "_$"))
        quote = text[i:i + 3] if text[i:i + 3] in ("'''", '"""') else text[i]
        out.append(quote)
        i += len(quote)
        while i < n:
            if text.startswith(quote, i):
                out.append(quote)
                return i + len(quote)
            c = text[i]
            if len(quote) == 1 and c == "\n":
                return i  # an unterminated single-line string ends at the line
            if c == "\\" and not raw:
                out.append(literal(text[i:i + 2]))
                i += 2
            elif c == "$" and not raw and text.startswith("{", i + 1):
                out.append("${")
                i = code(i + 2, True)
            else:
                out.append(literal(c))
                i += 1
        return i

    code(0, False)
    return "".join(out)


def join_adjacent_strings(text: str) -> str:
    """`'ZEN_' 'SYNC'` is one literal in Dart. Used only to look for the define a second time, with
    the seams between adjacent literals removed; a false join can only add a finding."""
    return re.sub(r"""(['"])\s*\1""", "", text)


def app_dart_files(root: Path):
    """Shipped Dart under client/, packages/ and local/: not tests, not generated, not build output."""
    for top in DART_ROOTS:
        for path in sorted((root / top).rglob("*.dart")):
            parts = path.relative_to(root).parts
            if any(p in (".dart_tool", "build", "generated", "test", "integration_test") for p in parts):
                continue
            if path.name.endswith("_test.dart"):
                continue
            yield path


def check_zen_sync_reader(root: Path) -> "list[str]":
    problems = []
    scanned = 0
    for path in app_dart_files(root):
        scanned += 1
        text = strip_dart_comments(path.read_text())
        # Once as written, and once with the seams between adjacent literals removed: Dart reads
        # `'ZEN_' 'SYNC'` as one string. The second read can place the line a little early when a seam
        # spans lines; it can only add findings.
        numbers = {text.count("\n", 0, m.start()) + 1 for m in ZEN_SYNC_LITERAL.finditer(text)}
        joined = join_adjacent_strings(text)
        numbers |= {joined.count("\n", 0, m.start()) + 1 for m in ZEN_SYNC_LITERAL.finditer(joined)}
        for number in sorted(numbers):
            problems.append(
                f"{path.relative_to(root)}:{number} names ZEN_SYNC in code — only jZen's "
                "ZenSyncPlan reads it, so its release refusal is the one refusal (T18)")
    if scanned == 0:
        problems.append("no Dart source found under client/, packages/ or local/ — the scope matches nothing")
    return problems


def check_transport_construction(root: Path) -> "list[str]":
    """A transport built anywhere but the one starter would skip jZen's release refusal (T18). A lexical
    tripwire like [strip_dart_comments]: an alias or a parenthesised name gets past it."""
    problems = []
    for path in app_dart_files(root):
        rel = path.relative_to(root).as_posix()
        if rel == STARTER:
            continue
        text = strip_dart_comments(path.read_text(), blank_strings=True)
        # Matched across lines and type arguments (`ZenFolderCloud<T>\n(`), so a reformatted call is seen.
        for m in TRANSPORT_USE.finditer(text):
            number = text.count("\n", 0, m.start()) + 1
            what = re.sub(r"\s+", "", m.group(0))
            problems.append(f"{rel}:{number} calls {what} — only {STARTER} may start "
                            "or build sync, through ZenSync.start (T18)")
    if not (root / STARTER).is_file():
        problems.append(f"{STARTER} does not exist — the one starter the rule names is gone")
    return problems


def check_workflows(root: Path) -> "list[str]":
    flows = sorted((root / WORKFLOWS).glob("*.yml"))
    if not flows:
        return [f"{WORKFLOWS} has no workflow — the scope matches nothing"]
    # A composite action's steps run inside the job, so its `env:` and commands count the same.
    actions = sorted((root / ACTIONS).rglob("*.yml")) + sorted((root / ACTIONS).rglob("*.yaml"))
    return [f"{f.relative_to(root)}:{n} mentions ZEN_SYNC — CI must not build the development transport (T18)"
            for f in flows + actions
            for n, line in enumerate(f.read_text().splitlines(), 1)
            if "ZEN_SYNC" in line and not line.lstrip().startswith("#")]


def check_no_web(root: Path) -> "list[str]":
    app = root / APP
    if not (app / "android").is_dir():
        return [f"{APP}/android does not exist — the scope matches nothing"]
    return [f"{APP}/web exists — a Local application has no web target (jZen ADR-073)"] if (app / "web").exists() else []


def strip_kotlin_comments(text: str) -> str:
    """Blank `//` and `/* */` comments of a Gradle Kotlin script, keeping line numbers and strings
    (a `//` inside a string literal does not start a comment)."""
    out = []
    i, n = 0, len(text)
    while i < n:
        c, two = text[i], text[i:i + 2]
        if two == "//":
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif two == "/*":
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out.append(re.sub(r"[^\n]", " ", text[i:j]))
            i = j
        elif c == '"':
            quote = '"""' if text.startswith('"""', i) else '"'
            j = i + len(quote)
            while j < n and not text.startswith(quote, j):
                j += 2 if text[j] == "\\" and quote == '"' else 1
            j = min(n, j + len(quote))
            out.append(text[i:j])
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)


def check_gradle_signing(root: Path) -> "list[str]":
    path = root / GRADLE_FILE
    if not path.is_file():
        return [f"{GRADLE_FILE} does not exist — the scope matches nothing"]
    raw = path.read_text()
    code = strip_kotlin_comments(raw)
    problems = []
    for number, line in enumerate(code.splitlines(), 1):
        if DEBUG_SIGNING.search(line):
            problems.append(f"{GRADLE_FILE}:{number} names the debug signing config — a release build must "
                            "never be signed with the debug key (ADR-158)")
        if DEBUG_BUILD_TYPE_SIGNING.search(line):
            problems.append(f"{GRADLE_FILE}:{number} reads the debug build type's signing config — a release build "
                            "must never be signed with the debug key (ADR-158)")
        assigned = SIGNING_CONFIG_ASSIGNMENT.search(line)
        if assigned and not RELEASE_SIGNING_CONFIG.match(assigned.group(1).strip()):
            problems.append(f"{GRADLE_FILE}:{number} assigns a signing config that is not signingConfigs.getByName(\"release\") — "
                            "the only key a build type may use (ADR-158)")
        if SET_SIGNING_CONFIG.search(line):
            problems.append(f"{GRADLE_FILE}:{number} sets a signing config through setSigningConfig — assign "
                            "signingConfigs.getByName(\"release\") instead (ADR-158)")
        if INIT_WITH.search(line):
            problems.append(f"{GRADLE_FILE}:{number} uses initWith, which copies another build type's signing "
                            "config, the debug one included (ADR-158)")
        if LITERAL_SECRET.search(line):
            problems.append(f"{GRADLE_FILE}:{number} writes a keystore, alias or password into the build file — "
                            "they come from the environment only (ADR-158)")
    # The fail-loud mechanism must still be there: a build file with no check and no signing would
    # silently produce an unsigned "release" that nothing asked for.
    for needle in signing.ALL_VARIABLES + ("verifyPrudentReleaseSigning", "preReleaseBuild"):
        if needle not in code:
            problems.append(f"{GRADLE_FILE} no longer mentions {needle} — the release signing check is incomplete (ADR-158)")
    if not re.search(r"tasks\s*\.\s*matching\s*\{[^}]*preReleaseBuild[^}]*\}\s*\.\s*configureEach\s*\{[^}]*dependsOn\s*\(\s*verifyPrudentReleaseSigning",
                     code, re.DOTALL):
        problems.append(f"{GRADLE_FILE} does not make preReleaseBuild depend on verifyPrudentReleaseSigning — "
                        "a release build could start with no keystore (ADR-158)")
    return problems


def repository_files(root: Path):
    """Every file of the repository's tree, not only the Android project's: a keystore committed anywhere is
    one. Dependency and build output directories, and other worktrees checked out under `.claude/worktrees`,
    are not the repository's own files."""
    for dirpath, dirnames, filenames in os.walk(root):
        here = Path(dirpath)
        dirnames[:] = sorted(d for d in dirnames if d not in SCAN_SKIPPED_DIRECTORIES
                             and (here / d).relative_to(root).as_posix() != ".claude/worktrees")
        for name in sorted(filenames):
            yield here / name


def check_no_keystore_in_tree(root: Path) -> "list[str]":
    if not (root / ANDROID_DIR).is_dir():
        return [f"{ANDROID_DIR} does not exist — the scope matches nothing"]
    problems = []
    for path in repository_files(root):
        if any(fnmatch.fnmatch(path.name, pattern) for pattern in KEYSTORE_FILES):
            problems.append(f"{path.relative_to(root)} is a keystore or signing file inside the repository — "
                            "a release keystore lives outside it and is named by the environment (ADR-158)")
    props = root / GRADLE_PROPERTIES
    if props.is_file():
        for number, line in enumerate(props.read_text().splitlines(), 1):
            if not line.lstrip().startswith("#") and re.search(r"password|storeFile|keyAlias|keystore", line, re.IGNORECASE):
                problems.append(f"{GRADLE_PROPERTIES}:{number} holds a signing setting — the environment is the only source (ADR-158)")
    return problems


def check_release_task(root: Path) -> "list[str]":
    """`build:local:runners:release` runs the preflight BEFORE jZen's release task, so a missing keystore
    stops it at once. Read from the Taskfile text: the task is a few lines."""
    taskfile = root / "Taskfile.yml"
    if not taskfile.is_file():
        return ["Taskfile.yml does not exist — the scope matches nothing"]
    text = taskfile.read_text()
    m = re.search(rf"^  {re.escape(RELEASE_TASK)}:\n(.*?)(?=^  \S|\Z)", text, re.DOTALL | re.MULTILINE)
    if not m:
        return [f"Taskfile.yml has no {RELEASE_TASK} — the scope matches nothing"]
    # Only the commands count: the summary above them names both, in prose.
    _, sep, commands = m.group(1).partition("\n    cmds:\n")
    if not sep:
        return [f"{RELEASE_TASK} has no cmds — the scope matches nothing"]
    body = "\n".join(l for l in commands.splitlines() if not l.lstrip().startswith("#"))
    check, build = body.find(SIGNING_SCRIPT), body.find("zenlocal:build:runners:release")
    if build < 0:
        return [f"{RELEASE_TASK} no longer calls zenlocal:build:runners:release — the scope matches nothing"]
    if check < 0 or check > build:
        return [f"{RELEASE_TASK} does not run {SIGNING_SCRIPT} before the release build — a missing "
                "keystore would not stop it at once (ADR-158)"]
    after = body.find(f"{SIGNING_SCRIPT} name-probe")
    if after < build:
        return [f"{RELEASE_TASK} does not run `{SIGNING_SCRIPT} name-probe` after the release build — an "
                f"unsigned probe would keep the name of a release instead of {signing.PROBE_APK} (ADR-158)"]
    return []


def check_workflow_secrets(root: Path) -> "list[str]":
    flows = sorted((root / WORKFLOWS).glob("*.yml"))
    actions = sorted((root / ACTIONS).rglob("*.yml")) + sorted((root / ACTIONS).rglob("*.yaml"))
    if not flows:
        return [f"{WORKFLOWS} has no workflow — the scope matches nothing"]
    problems = []
    for f in flows + actions:
        for n, line in enumerate(f.read_text().splitlines(), 1):
            if line.lstrip().startswith("#"):
                continue
            for m in SIGNING_PASSWORD_ENV.finditer(line):
                separator, value = m.group(1), m.group(2).strip()
                shell_variable = separator == "=" and SHELL_VARIABLE.match(value)
                if value and not SECRET_REFERENCE.match(value) and not shell_variable:
                    problems.append(f"{f.relative_to(root)}:{n} gives a signing password a value that is not a secret — "
                                    "a password comes from a single `${{ secrets.… }}` reference only (ADR-158)")
    return problems


def apk_signature(path: Path) -> str:
    """'unsigned' when the APK has neither a v1 signature file nor a v2/v3 signing block, else 'signed'."""
    with zipfile.ZipFile(path) as z:
        if any(V1_SIGNATURE.match(name) for name in z.namelist()):
            return "signed"
    data = path.read_bytes()
    eocd = data.rfind(b"PK\x05\x06")
    if eocd < 0:
        raise ValueError("no end-of-central-directory record")
    (central_directory,) = struct.unpack("<I", data[eocd + 16:eocd + 20])
    if data[max(0, central_directory - 16):central_directory] == SIGNING_BLOCK_MAGIC:
        return "signed"
    return "unsigned"


def find_apksigner() -> "str | None":
    if os.environ.get("APKSIGNER"):
        return os.environ["APKSIGNER"]
    for var in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        sdk = os.environ.get(var)
        if sdk:
            tools = sorted((Path(sdk) / "build-tools").glob("*/apksigner"),
                           key=lambda p: [int(x) if x.isdigit() else 0 for x in re.split(r"[.-]", p.parent.name)])
            if tools:
                return str(tools[-1])
    return shutil.which("apksigner")


def check_apks(apks: "list[Path]", unsigned: "list[Path]" = ()) -> "list[str]":
    problems = []
    for apk in unsigned:
        if not apk.is_file():
            problems.append(f"release APK {apk} does not exist — a build did not produce it")
            continue
        try:
            if apk_signature(apk) != "unsigned":
                problems.append(f"release APK {apk} carries a signature, and a probe build must be left UNSIGNED "
                                "so that it can never be installed or shipped (ADR-158)")
        except (zipfile.BadZipFile, ValueError) as e:
            problems.append(f"release APK {apk} could not be read ({e})")
    for apk in apks:
        if not apk.is_file():
            problems.append(f"release APK {apk} does not exist — a build did not produce it")
            continue
        try:
            kind = apk_signature(apk)
        except (zipfile.BadZipFile, ValueError) as e:
            problems.append(f"release APK {apk} could not be read ({e})")
            continue
        if kind == "unsigned":
            continue
        tool = find_apksigner()
        if tool is None:
            problems.append(f"release APK {apk} is signed and apksigner was not found (set APKSIGNER, ANDROID_HOME "
                            "or put it on PATH), so its signer cannot be shown not to be the debug key")
            continue
        r = subprocess.run([tool, "verify", "--print-certs", str(apk)], capture_output=True, text=True)
        subjects = re.findall(r"certificate DN:\s*(.*)", r.stdout)
        if r.returncode != 0 or not subjects:
            problems.append(f"release APK {apk}: apksigner could not verify its signature (exit {r.returncode})")
        elif any(DEBUG_SUBJECT.search(s) for s in subjects):
            problems.append(f"release APK {apk} is signed with Android's debug key — a release build must never be (ADR-158)")
    return problems


def check_android_signing(root: Path, apks: "list[Path]", unsigned: "list[Path]") -> "list[str]":
    return (check_gradle_signing(root) + check_no_keystore_in_tree(root) + check_release_task(root)
            + check_workflow_secrets(root) + check_apks(apks, unsigned))


def main(argv: "list[str]") -> int:
    merged: "list[Path]" = []
    apks: "list[Path]" = []
    unsigned: "list[Path]" = []
    positional = []
    it = iter(argv)
    for arg in it:
        if arg == "--merged":
            merged.append(Path(next(it)))
        elif arg == "--apk":
            apks.append(Path(next(it)))
        elif arg == "--unsigned-apk":
            unsigned.append(Path(next(it)))
        else:
            positional.append(arg)
    root = Path(positional[0]) if positional else Path(__file__).resolve().parent.parent
    checks = (
        ("Android refuses Auto Backup (T10)", check_android(root, merged)),
        ("ZEN_SYNC has one reader, jZen's (T18)", check_zen_sync_reader(root)),
        ("no sync transport is built outside the one starter (T18)", check_transport_construction(root)),
        ("no workflow or repository action sets ZEN_SYNC (T18)", check_workflows(root)),
        ("no web runner", check_no_web(root)),
        ("the Android release build is signed with a release key from outside the repository, or left unsigned, "
         "never with the debug key (ADR-158)", check_android_signing(root, apks, unsigned)),
    )
    failed = False
    for title, problems in checks:
        if problems:
            failed = True
            for p in problems:
                print(f"FAIL  {p}")
        else:
            print(f"ok    {title}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
