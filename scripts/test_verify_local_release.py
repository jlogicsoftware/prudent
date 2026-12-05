#!/usr/bin/env python3
"""Proves scripts/verify_local_release.py can fail. Run by `task verify:local-release` first.

Each test builds a throwaway tree and plants one violation of one rule; the gate must go red and
name it. A gate that stopped matching would read green forever.
"""
import io
import os
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "verify_local_release.py"
REAL_ROOT = Path(__file__).resolve().parent.parent
APP = "local/prudent_local_client"
GRADLE = f"{APP}/android/app/build.gradle.kts"
# The real build file is the clean fixture, so the gate is proven to accept what ships and each test
# below breaks one thing in a copy of it.
REAL_GRADLE = (REAL_ROOT / GRADLE).read_text()
GOOD_TASKFILE = (
    "tasks:\n"
    "  build:local:runners:release:\n"
    "    summary: |\n"
    "      Delegated to zenlocal:build:runners:release; scripts/android_release_signing.py is named here in prose.\n"
    "    cmds:\n"
    "      - python3 scripts/android_release_signing.py check\n"
    "      - task: zenlocal:build:runners:release\n"
    "        vars: {ZEN_ENV: prd}\n"
    "      - python3 scripts/android_release_signing.py name-probe\n"
    "\n"
    "  verify:local-release:\n"
    "    cmds: []\n"
)
GOOD_MANIFEST = (
    '<manifest xmlns:android="http://schemas.android.com/apk/res/android">\n'
    '  <application android:allowBackup="false" android:fullBackupContent="false"/>\n'
    "</manifest>\n"
)
PLAIN_MANIFEST = '<manifest xmlns:android="http://schemas.android.com/apk/res/android"/>\n'


def tree(root: Path) -> None:
    for rel, text in (
        (f"{APP}/android/app/src/main/AndroidManifest.xml", GOOD_MANIFEST),
        (f"{APP}/android/app/src/debug/AndroidManifest.xml", PLAIN_MANIFEST),
        (f"{APP}/android/app/src/profile/AndroidManifest.xml", PLAIN_MANIFEST),
        (f"{APP}/lib/main.dart", "void main() {}\n"),
        (f"{APP}/lib/core/sync_starter.dart", "// ZenSync.start(store) is here\nfinal x = ZenSync.start(s);\n"),
        ("client/lib/main.dart", "void main() {}\n"),
        ("packages/prudent_ui/lib/a.dart", "const a = 1;\n"),
        (".github/workflows/ci.yml", "name: CI\n# ZEN_SYNC is a comment here\n"),
        (GRADLE, REAL_GRADLE),
        ("Taskfile.yml", GOOD_TASKFILE),
    ):
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)


def run(mutate=None, *extra) -> subprocess.CompletedProcess:
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        tree(root)
        if mutate:
            mutate(root)
        args = [a(root) if callable(a) else a for a in extra]
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *args, str(root)],
                              capture_output=True, text=True)


def write(rel: str, text: str):
    def go(root: Path) -> None:
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    return go


MAIN = f"{APP}/android/app/src/main/AndroidManifest.xml"


class Gate(unittest.TestCase):
    def test_clean_tree_passes(self):
        r = run()
        self.assertEqual(r.returncode, 0, r.stdout)

    # T10
    def test_allow_backup_true_fails(self):
        r = run(write(MAIN, GOOD_MANIFEST.replace('allowBackup="false"', 'allowBackup="true"')))
        self.assertEqual(r.returncode, 1)
        self.assertIn("android:allowBackup", r.stdout)

    def test_allow_backup_removed_fails(self):
        r = run(write(MAIN, PLAIN_MANIFEST))
        self.assertEqual(r.returncode, 1)
        self.assertIn("android:allowBackup", r.stdout)

    def test_full_backup_content_rules_file_fails(self):
        r = run(write(MAIN, GOOD_MANIFEST.replace('fullBackupContent="false"', 'fullBackupContent="@xml/rules"')))
        self.assertEqual(r.returncode, 1)
        self.assertIn("android:fullBackupContent", r.stdout)

    def test_data_extraction_rules_fail(self):
        r = run(write(MAIN, GOOD_MANIFEST.replace("<application ", '<application android:dataExtractionRules="@xml/x" ')))
        self.assertEqual(r.returncode, 1)
        self.assertIn("dataExtractionRules", r.stdout)

    def test_tools_replace_fails(self):
        r = run(write(MAIN, GOOD_MANIFEST.replace("<application ", '<application tools:replace="android:allowBackup" ')))
        self.assertEqual(r.returncode, 1)
        self.assertIn("tools:replace", r.stdout)

    def test_debug_manifest_turning_backup_on_fails(self):
        r = run(write(f"{APP}/android/app/src/debug/AndroidManifest.xml",
                      GOOD_MANIFEST.replace('allowBackup="false"', 'allowBackup="true"')))
        self.assertEqual(r.returncode, 1)
        self.assertIn("debug/AndroidManifest.xml", r.stdout)

    def test_merged_manifest_with_backup_on_fails(self):
        def plant(root: Path) -> None:
            (root / "merged.xml").write_text(GOOD_MANIFEST.replace('allowBackup="false"', 'allowBackup="true"'))
        r = run(plant, "--merged", lambda root: str(root / "merged.xml"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("merged manifest", r.stdout)

    def test_clean_merged_manifest_passes(self):
        def plant(root: Path) -> None:
            (root / "merged.xml").write_text(GOOD_MANIFEST)
        r = run(plant, "--merged", lambda root: str(root / "merged.xml"))
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_missing_merged_manifest_fails(self):
        r = run(None, "--merged", lambda root: str(root / "nope.xml"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("did not produce it", r.stdout)

    def test_missing_manifest_is_a_failure_not_a_pass(self):
        def drop(root: Path) -> None:
            (root / MAIN).unlink()
        r = run(drop)
        self.assertEqual(r.returncode, 1)
        self.assertIn("matches nothing", r.stdout)

    # T18
    def test_a_second_zen_sync_reader_fails(self):
        r = run(write(f"{APP}/lib/sync.dart", "const s = String.fromEnvironment('ZEN_SYNC');\n"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("names ZEN_SYNC in code", r.stdout)

    def test_a_zen_sync_reader_in_client_fails(self):
        r = run(write("client/lib/x.dart", 'const s = String.fromEnvironment( "ZEN_SYNC_FOLDER");\n'))
        self.assertEqual(r.returncode, 1)

    def test_has_environment_fails(self):
        r = run(write(f"{APP}/lib/a.dart", "const on = bool.hasEnvironment('ZEN_SYNC');\n"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("names ZEN_SYNC in code", r.stdout)

    def test_multiline_from_environment_fails(self):
        r = run(write(f"{APP}/lib/b.dart", "const s = String.fromEnvironment(\n  'ZEN_SYNC',\n);\n"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("b.dart:2", r.stdout)

    def test_block_comment_mention_passes_but_code_after_it_fails(self):
        self.assertEqual(run(write(f"{APP}/lib/c.dart", "/* ZEN_SYNC\n is jZen's */\n")).returncode, 0)
        r = run(write(f"{APP}/lib/c.dart", "/* x */ const k = 'ZEN_SYNC';\n"))
        self.assertEqual(r.returncode, 1)

    def test_a_test_may_name_zen_sync(self):
        r = run(write(f"{APP}/test/t_test.dart", "const s = 'ZEN_SYNC';\n"))
        self.assertEqual(r.returncode, 0, r.stdout)

    # T18: one starter
    def test_folder_cloud_built_outside_the_starter_fails(self):
        r = run(write(f"{APP}/lib/x.dart", "final t = ZenFolderCloud(store: s);\n"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("only local/prudent_local_client/lib/core/sync_starter.dart", r.stdout)

    def test_zen_sync_start_for_outside_the_starter_fails(self):
        r = run(write(f"{APP}/lib/y.dart", "final t = ZenSync.startFor(plan, s);\n"))
        self.assertEqual(r.returncode, 1)

    def test_a_plan_built_outside_the_starter_fails(self):
        r = run(write("packages/prudent_ui/lib/p.dart", "const p = ZenSyncPlan('macos', '');\n"))
        self.assertEqual(r.returncode, 1)

    def test_a_type_check_on_a_transport_passes(self):
        r = run(write(f"{APP}/lib/z.dart", "bool f(Object t) => t is ZenSharedFolderSync;\n"))
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_missing_starter_fails(self):
        def go(root):
            (root / APP / "lib/core/sync_starter.dart").unlink()
        r = run(go)
        self.assertEqual(r.returncode, 1)
        self.assertIn("does not exist", r.stdout)

    def test_a_url_in_a_string_does_not_hide_the_define(self):
        r = run(write(f"{APP}/lib/u.dart", "const u = 'https://x'; const k = 'ZEN_SYNC';\n"))
        self.assertEqual(r.returncode, 1)

    def test_a_comment_marker_in_a_string_is_not_a_comment(self):
        r = run(write(f"{APP}/lib/v.dart", "const s = '/* not a comment'; const k = 'ZEN_SYNC';\n"))
        self.assertEqual(r.returncode, 1)

    def test_a_reformatted_transport_call_is_seen(self):
        r = run(write(f"{APP}/lib/w.dart", "final t = ZenFolderCloud<Object>\n  (\n    store,\n  );\n"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("w.dart:1", r.stdout)

    # T18: the comment stripper reads Dart, not lines (jlogicsoftware/prudent#278)
    def test_a_comment_marker_in_an_interpolated_string_does_not_hide_the_define(self):
        # `'${'//'}'` holds a string inside an interpolation; a scanner that ends the outer string at the
        # inner quote reads `//'}'; …` as a comment and never sees the define on the same line.
        for name, code in (
            ("i1", "const a = '${'//'}'; const k = 'ZEN_SYNC';\n"),
            ("i2", "const a = '${'/*'}'; const k = 'ZEN_SYNC';\n"),
            ("i3", 'const a = "${"//"}"; const k = "ZEN_SYNC";\n'),
            ("i4", "const a = '${f('${'//'}')}'; const k = 'ZEN_SYNC';\n"),
            ("i5", "const a = '''${'//'} //''' + 'ZEN_SYNC';\n"),
        ):
            r = run(write(f"{APP}/lib/{name}.dart", code))
            self.assertEqual(r.returncode, 1, f"{name}: {r.stdout}")
            self.assertIn("names ZEN_SYNC in code", r.stdout, name)

    def test_triple_quoted_and_raw_strings_do_not_hide_the_define(self):
        for name, code in (
            ("t1", "const a = '''https://x // y /* z'''; const k = 'ZEN_SYNC';\n"),
            ("t2", "const a = r'\\'; const k = 'ZEN_SYNC';\n"),
            ("t3", "const a = r'${//}'; const k = 'ZEN_SYNC';\n"),
            ("t4", 'const a = "it\\"s // not a comment"; const k = "ZEN_SYNC";\n'),
        ):
            r = run(write(f"{APP}/lib/{name}.dart", code))
            self.assertEqual(r.returncode, 1, f"{name}: {r.stdout}")

    def test_a_comment_inside_an_interpolation_is_still_a_comment(self):
        r = run(write(f"{APP}/lib/ic.dart", "const a = '${1 /* ZEN_SYNC */}';\nconst b = '${2 // ZEN_SYNC\n}';\n"))
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_the_define_split_into_adjacent_literals_is_seen(self):
        for name, code in (
            ("a1", "const s = String.fromEnvironment('ZEN_' 'SYNC');\n"),
            ("a2", "const s = String.fromEnvironment(\n  'ZEN_'\n  'SYNC',\n);\n"),
            ("a3", 'const s = bool.hasEnvironment("ZEN_SY" "NC");\n'),
        ):
            r = run(write(f"{APP}/lib/{name}.dart", code))
            self.assertEqual(r.returncode, 1, f"{name}: {r.stdout}")
            self.assertIn("names ZEN_SYNC in code", r.stdout, name)

    # T18: one starter, whichever way a transport is reached
    def test_every_way_of_reaching_a_transport_outside_the_starter_fails(self):
        for name, code in (
            ("s1", "final t = ZenSync.start<Object>(store);\n"),
            ("s2", "final t = ZenSync\n    .start\n    <Object>(\n  store,\n);\n"),
            ("s3", "final t = ZenSync.startFor<List<int>>(plan, store);\n"),
            ("s4", "final t = ZenFolderCloud<List<int>>(store);\n"),
            ("s5", "final t = ZenFolderCloud\n    .start(store, dir);\n"),
            ("s6", "final make = ZenFolderCloud.new;\n"),
            ("s7", "final make = ZenSharedFolderSync.start;\n"),
            ("s8", "final go = ZenSync.start;\n"),
            ("s9", "final go = ZenSync.startFor;\n"),
            ("s10", "final make = ZenFolderCloud<Object>.new;\n"),
            ("s11", "final make = ZenCloudKitSync .start;\n"),
            ("s12", "final p = ZenSyncPlan.new;\n"),
            ("s13", "final t = prefix.ZenSync.start(store);\n"),
        ):
            r = run(write(f"{APP}/lib/{name}.dart", code))
            self.assertEqual(r.returncode, 1, f"{name}: {r.stdout}")
            self.assertIn(f"{name}.dart:1", r.stdout, name)

    def test_a_transport_reached_after_a_string_with_a_comment_marker_fails(self):
        r = run(write(f"{APP}/lib/sc.dart", "const u = 'https://x'; final t = ZenFolderCloud.new;\n"))
        self.assertEqual(r.returncode, 1)

    def test_a_transport_inside_an_interpolation_is_code_and_fails(self):
        r = run(write(f"{APP}/lib/ip.dart", "final s = 'sync: ${ZenFolderCloud.new}';\n"))
        self.assertEqual(r.returncode, 1, r.stdout)

    def test_names_that_are_not_a_way_to_a_transport_pass(self):
        r = run(write(f"{APP}/lib/ok.dart", (
            "import 'package:zen_store_sync/zen_store_sync.dart';\n"
            "final plan = ZenSync.plan;\n"
            "bool a(Object t) => t is ZenFolderCloud;\n"
            "ZenSharedFolderSync? b;\n"
            "final k = ZenSyncKind.cloudKit;\n"
            "// ZenFolderCloud.new and ZenSync.start are named in a comment\n"
            "const s = 'ZenFolderCloud.new in a string';\n")))
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_a_commented_mention_passes(self):
        r = run(write(f"{APP}/lib/doc.dart", "// String.fromEnvironment('ZEN_SYNC') is jZen's\n"))
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_workflow_setting_zen_sync_fails(self):
        r = run(write(".github/workflows/ci.yml", "jobs:\n  b:\n    run: task zen:build:runners:release ZEN_SYNC=folder\n"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("ci.yml:3", r.stdout)

    def test_repository_action_setting_zen_sync_fails(self):
        for name in ("action.yml", "action.yaml"):
            r = run(write(f".github/actions/build/{name}", "runs:\n  env:\n    ZEN_SYNC: folder\n"))
            self.assertEqual(r.returncode, 1, name)
            self.assertIn(f"{name}:3", r.stdout)

    # No web
    def test_a_web_runner_fails(self):
        r = run(write(f"{APP}/web/index.html", "<html/>\n"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("no web target", r.stdout)


def stub_apksigner(directory: Path, subject: str, exit_code: int = 0) -> Path:
    tool = directory / "apksigner"
    tool.write_text("#!/bin/sh\n" + (f'echo "Signer #1 certificate DN: {subject}"\n' if subject else "") + f"exit {exit_code}\n")
    tool.chmod(tool.stat().st_mode | stat.S_IXUSR)
    return tool


def make_apk(path: Path, v1: bool = False, block: bool = False) -> Path:
    """A zip shaped like an APK: optionally with a v1 signature file, optionally with an APK Signing
    Block (its magic just before the central directory, where a v2/v3 signature sits)."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr("classes.dex", b"dex")
        if v1:
            z.writestr("META-INF/CERT.RSA", b"cert")
    data = buf.getvalue()
    if block:
        eocd = data.rfind(b"PK\x05\x06")
        (cd,) = struct.unpack("<I", data[eocd + 16:eocd + 20])
        inserted = b"\0" * 8 + b"APK Sig Block 42"
        data = (data[:cd] + inserted + data[cd:eocd] + data[eocd:eocd + 16]
                + struct.pack("<I", cd + len(inserted)) + data[eocd + 20:])
    path.write_bytes(data)
    return path


class AndroidSigning(unittest.TestCase):
    """ADR-158: the Android release build is never signed with the debug key and holds no secret."""

    def fails(self, mutate, fragment, *extra):
        r = run(mutate, *extra)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn(fragment, r.stdout)

    def test_the_real_build_file_passes(self):
        self.assertEqual(run().returncode, 0)

    def test_the_debug_signing_config_fails_in_every_spelling(self):
        for spelling in ('signingConfigs.getByName("debug")', 'signingConfigs.named("debug")',
                         'signingConfigs.findByName( "debug" )', 'signingConfigs["debug"]', "signingConfigs.debug"):
            planted = REAL_GRADLE.replace('signingConfig = signingConfigs.getByName("release")',
                                          f"signingConfig = {spelling}")
            self.assertNotEqual(planted, REAL_GRADLE)
            self.fails(write(GRADLE, planted), "debug signing config")

    def test_the_templates_original_line_fails(self):
        planted = REAL_GRADLE.replace("buildTypes {\n        release {", 'buildTypes {\n        release {\n            signingConfig = signingConfigs.getByName("debug")')
        self.assertNotEqual(planted, REAL_GRADLE)
        self.fails(write(GRADLE, planted), "debug signing config")

    def test_init_with_fails(self):
        planted = REAL_GRADLE.replace("buildTypes {\n        release {", 'buildTypes {\n        release {\n            initWith(getByName("debug"))')
        self.fails(write(GRADLE, planted), "initWith")

    def test_a_commented_debug_mention_passes(self):
        planted = REAL_GRADLE.replace("buildTypes {", '// never signingConfigs.getByName("debug")\n    buildTypes {', 1)
        self.assertEqual(run(write(GRADLE, planted)).returncode, 0)

    def test_a_literal_password_or_keystore_fails(self):
        for literal in ('storePassword = "hunter2"', 'keyPassword = "x"', 'keyAlias = "upload"',
                        'storeFile = File("/keys/a.jks")', 'storeFile = file("a.jks")'):
            planted = REAL_GRADLE.replace("signingConfigs {", f"signingConfigs {{\n        {literal}", 1)
            self.fails(write(GRADLE, planted), "writes a keystore, alias or password")

    def test_dropping_the_check_fails(self):
        self.fails(write(GRADLE, REAL_GRADLE.replace("verifyPrudentReleaseSigning", "somethingElse")),
                   "verifyPrudentReleaseSigning")

    def test_unhooking_the_check_from_the_release_build_fails(self):
        planted = REAL_GRADLE.replace("dependsOn(verifyPrudentReleaseSigning)", "dependsOn(tasks.named(\"clean\"))")
        self.fails(write(GRADLE, planted), "does not make preReleaseBuild depend")

    def test_a_missing_build_file_is_a_failure_not_a_pass(self):
        def drop(root: Path) -> None:
            (root / GRADLE).unlink()
        self.fails(drop, "does not exist")

    def test_a_keystore_file_in_the_tree_fails(self):
        for name in ("release.jks", "upload.keystore", "key.properties", "app/release.p12"):
            self.fails(write(f"{APP}/android/{name}", "x"), "inside the repository")

    def test_a_password_in_gradle_properties_fails(self):
        self.fails(write(f"{APP}/android/gradle.properties", "org.gradle.jvmargs=-Xmx4G\nRELEASE_STORE_PASSWORD=x\n"),
                   "gradle.properties:2")

    def test_the_release_task_must_run_the_preflight_first(self):
        planted = GOOD_TASKFILE.replace("      - python3 scripts/android_release_signing.py check\n", "")
        self.fails(write("Taskfile.yml", planted), "does not run scripts/android_release_signing.py")
        reordered = GOOD_TASKFILE.replace(
            "      - python3 scripts/android_release_signing.py check\n      - task: zenlocal:build:runners:release\n",
            "      - task: zenlocal:build:runners:release\n      - python3 scripts/android_release_signing.py check\n")
        self.fails(write("Taskfile.yml", reordered), "does not run scripts/android_release_signing.py")

    def test_the_release_task_must_rename_a_probe_after_the_build(self):
        planted = GOOD_TASKFILE.replace("      - python3 scripts/android_release_signing.py name-probe\n", "")
        self.fails(write("Taskfile.yml", planted), "name-probe")
        before = GOOD_TASKFILE.replace(
            "      - task: zenlocal:build:runners:release\n        vars: {ZEN_ENV: prd}\n"
            "      - python3 scripts/android_release_signing.py name-probe\n",
            "      - python3 scripts/android_release_signing.py name-probe\n"
            "      - task: zenlocal:build:runners:release\n        vars: {ZEN_ENV: prd}\n")
        self.fails(write("Taskfile.yml", before), "name-probe")

    def test_the_debug_build_types_signing_config_fails_however_it_is_reached(self):
        for expr in ('buildTypes.getByName("debug").signingConfig', 'getByName("debug").signingConfig',
                     'buildTypes["debug"].signingConfig', "buildTypes.debug.signingConfig",
                     'buildTypes.named("debug").get().signingConfig'):
            planted = REAL_GRADLE.replace('signingConfig = signingConfigs.getByName("release")', f"signingConfig = {expr}")
            self.fails(write(GRADLE, planted), "signing config")

    def test_any_other_signing_config_assignment_fails(self):
        for expr in ('signingConfigs.getByName("upload")', "someVariable", 'signingConfigs.create("x")'):
            planted = REAL_GRADLE.replace('signingConfig = signingConfigs.getByName("release")', f"signingConfig = {expr}")
            self.fails(write(GRADLE, planted), "not signingConfigs.getByName")

    def test_set_signing_config_fails(self):
        planted = REAL_GRADLE.replace("buildTypes {\n        release {", 'buildTypes {\n        release {\n            setSigningConfig(x)')
        self.fails(write(GRADLE, planted), "setSigningConfig")

    def test_a_keystore_anywhere_in_the_repository_fails(self):
        for rel in ("deploy/upload.jks", "server/src/main/resources/release.keystore", "docs/keys/a.p12", "key.properties"):
            self.fails(write(rel, "x"), rel)

    def test_keystores_in_build_output_and_other_worktrees_are_not_the_repositorys(self):
        for rel in (f"{APP}/build/app/x.jks", "admin/node_modules/y/z.pfx", ".claude/worktrees/other/deploy/a.jks"):
            self.assertEqual(run(write(rel, "x")).returncode, 0, rel)

    def test_a_missing_release_task_is_a_failure(self):
        self.fails(write("Taskfile.yml", "tasks:\n  other:\n    cmds: []\n"), "has no build:local:runners:release")

    def test_a_workflow_with_a_literal_signing_password_fails(self):
        planted = "jobs:\n  b:\n    env:\n      PRUDENT_ANDROID_KEYSTORE_PASSWORD: hunter2\n"
        self.fails(write(".github/workflows/ci.yml", planted), "ci.yml:4")

    def test_a_quoted_secret_reference_passes_and_a_secret_with_a_fallback_fails(self):
        for good in ('"${{ secrets.ANDROID_STORE }}"', "'${{ secrets.ANDROID_STORE }}'", "${{secrets.ANDROID_STORE}}",
                     '"${{ secrets.ANDROID_STORE }}" # the upload key'):
            text = f"jobs:\n  b:\n    env:\n      PRUDENT_ANDROID_KEY_PASSWORD: {good}\n"
            self.assertEqual(run(write(".github/workflows/ci.yml", text)).returncode, 0, good)
        for bad in ("${{ secrets.X || 'literal' }}", "${{ secrets.X }}literal", "'${{ vars.X }}'", "hunter2"):
            text = f"jobs:\n  b:\n    env:\n      PRUDENT_ANDROID_KEY_PASSWORD: {bad}\n"
            r = run(write(".github/workflows/ci.yml", text))
            self.assertEqual(r.returncode, 1, bad)
            self.assertIn("ci.yml:4", r.stdout)

    def test_a_shell_assignment_of_a_signing_password(self):
        ok = "jobs:\n  b:\n    steps:\n      - run: PRUDENT_ANDROID_KEY_PASSWORD=$STORE task build:local:runners:release\n"
        self.assertEqual(run(write(".github/workflows/ci.yml", ok)).returncode, 0)
        bad = "jobs:\n  b:\n    steps:\n      - run: PRUDENT_ANDROID_KEYSTORE_PASSWORD=hunter2 task build:local:runners:release\n"
        self.fails(write(".github/workflows/ci.yml", bad), "ci.yml:4")

    def test_a_workflow_taking_passwords_from_secrets_or_probing_passes(self):
        text = ("jobs:\n  b:\n    env:\n      PRUDENT_ANDROID_KEYSTORE_PASSWORD: ${{ secrets.ANDROID_STORE }}\n"
                "      PRUDENT_ANDROID_KEY_PASSWORD: ${{ secrets.ANDROID_KEY }}\n      PRUDENT_ANDROID_UNSIGNED_PROBE: \"1\"\n")
        self.assertEqual(run(write(".github/workflows/ci.yml", text)).returncode, 0)

    # The artefact a build produced (`--apk`).
    def apk_run(self, make, subject=None, exit_code=0, with_tool=True, flag="--apk"):
        with tempfile.TemporaryDirectory() as d:
            apk = make(Path(d) / "app-release.apk")
            env = dict(os.environ, PATH="/usr/bin:/bin")
            env.pop("ANDROID_HOME", None)
            env.pop("ANDROID_SDK_ROOT", None)
            if with_tool and subject is not None:
                env["APKSIGNER"] = str(stub_apksigner(Path(d), subject, exit_code))
            else:
                env.pop("APKSIGNER", None)
            with tempfile.TemporaryDirectory() as r:
                tree(Path(r))
                return subprocess.run([sys.executable, "-I", str(SCRIPT), flag, str(apk), r],
                                      capture_output=True, text=True, env=env)

    def test_an_unsigned_apk_passes(self):
        self.assertEqual(self.apk_run(make_apk).returncode, 0)

    def test_a_probe_apk_must_carry_no_signature_at_all(self):
        self.assertEqual(self.apk_run(make_apk, flag="--unsigned-apk").returncode, 0)
        for kwargs in ({"v1": True}, {"block": True}):
            r = self.apk_run(lambda p: make_apk(p, **kwargs), "CN=Prudent Release", flag="--unsigned-apk")
            self.assertEqual(r.returncode, 1, r.stdout)
            self.assertIn("must be left UNSIGNED", r.stdout)

    def test_an_apk_signed_with_a_release_key_passes(self):
        for kwargs in ({"v1": True}, {"block": True}):
            r = self.apk_run(lambda p: make_apk(p, **kwargs), "CN=Prudent Release, O=Prudent")
            self.assertEqual(r.returncode, 0, r.stdout)

    def test_an_apk_signed_with_the_debug_key_fails_for_v1_and_v2(self):
        for kwargs in ({"v1": True}, {"block": True}):
            r = self.apk_run(lambda p: make_apk(p, **kwargs), "C=US, O=Android, CN=Android Debug")
            self.assertEqual(r.returncode, 1, r.stdout)
            self.assertIn("debug key", r.stdout)

    def test_a_signed_apk_whose_signer_cannot_be_read_fails(self):
        self.assertEqual(self.apk_run(lambda p: make_apk(p, v1=True), "", with_tool=True).returncode, 1)
        r = self.apk_run(lambda p: make_apk(p, v1=True), "CN=Whoever", exit_code=1)
        self.assertEqual(r.returncode, 1)
        self.assertIn("could not verify", r.stdout)

    def test_a_signed_apk_with_no_apksigner_fails_rather_than_passes(self):
        r = self.apk_run(lambda p: make_apk(p, block=True), subject=None)
        self.assertEqual(r.returncode, 1)
        self.assertIn("apksigner was not found", r.stdout)

    def test_a_missing_or_unreadable_apk_fails(self):
        r = self.apk_run(lambda p: p)
        self.assertEqual(r.returncode, 1)
        self.assertIn("does not exist", r.stdout)
        r = self.apk_run(lambda p: (p.write_bytes(b"not a zip"), p)[1])
        self.assertEqual(r.returncode, 1)
        self.assertIn("could not be read", r.stdout)


if __name__ == "__main__":
    unittest.main()
