#!/usr/bin/env python3
"""Fail when Prudent Local's release rules (ADR-100 T10, T18; plan unit 11) are broken.
Run by `task verify:local-release`.

Five checks over the tree, each failing on a real violation and on a scope that matches nothing:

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

Usage: verify_local_release.py [--merged MANIFEST]... [REPO_ROOT]
Stdlib only, 3.9 floor.
"""
import re
import sys
from pathlib import Path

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


def main(argv: "list[str]") -> int:
    merged: "list[Path]" = []
    positional = []
    it = iter(argv)
    for arg in it:
        if arg == "--merged":
            merged.append(Path(next(it)))
        else:
            positional.append(arg)
    root = Path(positional[0]) if positional else Path(__file__).resolve().parent.parent
    checks = (
        ("Android refuses Auto Backup (T10)", check_android(root, merged)),
        ("ZEN_SYNC has one reader, jZen's (T18)", check_zen_sync_reader(root)),
        ("no sync transport is built outside the one starter (T18)", check_transport_construction(root)),
        ("no workflow or repository action sets ZEN_SYNC (T18)", check_workflows(root)),
        ("no web runner", check_no_web(root)),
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
