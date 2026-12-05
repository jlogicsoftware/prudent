#!/usr/bin/env python3
"""Fail fast when an Android RELEASE build of Prudent Local has no way to be signed (ADR-158).

Run by `task build:local:runners:release` before jZen's release task, so a missing keystore stops the
build at once rather than minutes later, inside Gradle, after the macOS and iOS legs have compiled.
Gradle (`local/prudent_local_client/android/app/build.gradle.kts`) is the authority and repeats the
check, because `flutter build apk --release` can be run without this task; this script only reads the
same four variables and the same probe switch and refuses early.

A release build must be one of two things, and never the debug key:

  1. SIGNED with the release keystore, supplied by the environment and never by a file in the
     repository:
       PRUDENT_ANDROID_KEYSTORE            absolute path of the keystore file, OUTSIDE this repository
       PRUDENT_ANDROID_KEY_ALIAS           the key's alias
       PRUDENT_ANDROID_KEYSTORE_PASSWORD   the keystore's password
       PRUDENT_ANDROID_KEY_PASSWORD        the key's password
  2. an UNSIGNED PROBE, chosen on purpose with PRUDENT_ANDROID_UNSIGNED_PROBE=1 (what CI does): the
     release code compiles and no signature is written, so the artefact cannot be installed or
     uploaded anywhere and cannot be mistaken for a shippable one.

Setting both, setting only some of the four, a keystore that is missing or lies inside this
repository, or setting nothing at all is an error that names the variables and never prints a value.

Flutter calls every release APK `app-release.apk`, so an unsigned probe would look like a signed build by
its name. `name-probe`, run after the build, renames a probe's APK to `app-release-unsigned-probe.apk` (and
fails if a probe was asked for and left no APK); it does nothing for a signed build. The APK directory is
`local/prudent_local_client/build/app/outputs/flutter-apk`, or PRUDENT_ANDROID_APK_DIR when that is set.

Usage: android_release_signing.py [check | name-probe]
Stdlib only, 3.9 floor.
"""
import os
import sys
from pathlib import Path

KEYSTORE = "PRUDENT_ANDROID_KEYSTORE"
KEY_ALIAS = "PRUDENT_ANDROID_KEY_ALIAS"
KEYSTORE_PASSWORD = "PRUDENT_ANDROID_KEYSTORE_PASSWORD"
KEY_PASSWORD = "PRUDENT_ANDROID_KEY_PASSWORD"
UNSIGNED_PROBE = "PRUDENT_ANDROID_UNSIGNED_PROBE"
SIGNING_VARIABLES = (KEYSTORE, KEY_ALIAS, KEYSTORE_PASSWORD, KEY_PASSWORD)
ALL_VARIABLES = SIGNING_VARIABLES + (UNSIGNED_PROBE,)

APK_DIR = "PRUDENT_ANDROID_APK_DIR"
REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_APK_DIR = REPO_ROOT / "local" / "prudent_local_client" / "build" / "app" / "outputs" / "flutter-apk"
RELEASE_APK = "app-release.apk"
PROBE_APK = "app-release-unsigned-probe.apk"


def problems(env: "dict[str, str]", repo_root: Path = REPO_ROOT) -> "list[str]":
    """What stops an Android release build from being signed or deliberately unsigned. Values are
    never quoted: a password must not reach a log."""
    given = [name for name in SIGNING_VARIABLES if env.get(name)]
    probe = env.get(UNSIGNED_PROBE, "")
    if probe not in ("", "1"):
        return [f"{UNSIGNED_PROBE} must be 1 or unset"]
    if probe == "1":
        if given:
            return [f"{UNSIGNED_PROBE}=1 asks for an unsigned build and {', '.join(given)} asks for a signed "
                    "one — set one or the other"]
        return []
    if not given:
        return [
            "an Android release build needs a release keystore and none is configured. Set "
            + ", ".join(SIGNING_VARIABLES) + " (the keystore file must live OUTSIDE this repository), "
            f"or set {UNSIGNED_PROBE}=1 for a compile-only build that is deliberately left UNSIGNED. "
            "The debug key is never used for a release build (ADR-158)."]
    missing = [name for name in SIGNING_VARIABLES if name not in given]
    if missing:
        return [f"the Android release signing configuration is incomplete; not set: {', '.join(missing)}"]
    path = Path(env[KEYSTORE])
    if not path.is_absolute():
        return [f"{KEYSTORE} must be an absolute path"]
    if not path.is_file():
        return [f"{KEYSTORE} does not name an existing file"]
    resolved = path.resolve()
    if resolved == repo_root or repo_root in resolved.parents:
        return [f"{KEYSTORE} points inside the repository ({repo_root}); a release keystore must live outside it"]
    return []


def name_probe(env: "dict[str, str]") -> int:
    if env.get(UNSIGNED_PROBE) != "1":
        return 0
    directory = Path(env[APK_DIR]) if env.get(APK_DIR) else DEFAULT_APK_DIR
    built = directory / RELEASE_APK
    if not built.is_file():
        print(f"FAIL  the unsigned probe left no {RELEASE_APK} in {directory}", file=sys.stderr)
        return 1
    built.replace(directory / PROBE_APK)
    print(f">> UNSIGNED PROBE, not a release: {directory / PROBE_APK}")
    return 0


def main(argv: "list[str]") -> int:
    if argv == ["name-probe"]:
        return name_probe(dict(os.environ))
    if argv not in ([], ["check"]):
        print(__doc__)
        return 2
    found = problems(dict(os.environ))
    for message in found:
        print(f"FAIL  {message}", file=sys.stderr)
    if not found:
        mode = "an UNSIGNED probe" if os.environ.get(UNSIGNED_PROBE) == "1" else "signed with the release keystore"
        print(f"ok    the Android release build is {mode}")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
