#!/usr/bin/env python3
"""Assert that a project holds Prudent's Secret Manager secrets and nothing else (ADR-171, ADR-172).

This is jlogicsoftware/prudent#343's first acceptance criterion as a command: "`gcloud secrets list`
returns exactly 1 secret with 1 enabled version", as ADR-172 refined it: Prudent keeps TWO secrets, the
service's and the migration job's, each with exactly one enabled version. It is what proves a move from
one-secret-per-key is finished, and it keeps proving it: a secret created by hand, or a rotation that
left an older version enabled, makes the next run fail naming it.

Secret Manager bills per ACTIVE secret version, and a DISABLED version is as active as an enabled
one, so a bundle that holds one enabled and one disabled version is a failure here. A DESTROYED
version is not billed and is ignored.

It reads names and states only (`secrets list`, `secrets versions list`). It never reads a secret's
value, so nothing it prints can be one.

    verify_secrets.py --project=PROJECT --secret=PRUDENT_SECRETS --secret=PRUDENT_SECRETS_MIGRATE

Exit 0 when the project holds exactly the named secrets, each with exactly one active version, which
is enabled; non-zero otherwise, with every problem listed. Written to Python 3.9 like the other
scripts.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from typing import List, Optional, Sequence

# Not billed: a destroyed version has no payload left.
NOT_BILLED = ("DESTROYED",)


class AuditError(Exception):
    """A read that could not be made. Never the same as a finding: it stops the run."""


def gcloud(args: Sequence[str]) -> object:
    cmd = ["gcloud", *args, "--format=json"]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    except FileNotFoundError:
        raise AuditError("gcloud is not on PATH.")
    if proc.returncode != 0:
        raise AuditError("`%s` exited %d: %s" % (" ".join(cmd), proc.returncode, proc.stderr.strip()))
    try:
        return json.loads(proc.stdout or "[]")
    except ValueError:
        # An answer that is not JSON must not read as an empty project.
        raise AuditError("`%s` did not answer JSON." % " ".join(cmd))


def last(resource_name: str) -> str:
    return resource_name.rsplit("/", 1)[-1]


def audit(project: str, secrets: Sequence[str]) -> List[str]:
    """Every way the project differs from "these secrets, one active version each"; empty when it does not."""
    problems: List[str] = []

    listing = gcloud(["secrets", "list", "--project=" + project])
    names = sorted(last(item.get("name", "")) for item in listing)
    extra = [n for n in names if n not in secrets]
    for secret in secrets:
        if secret not in names:
            problems.append("the secret %s does not exist in %s" % (secret, project))
    if extra:
        problems.append("%d other secret(s) exist and each bills its own versions: %s"
                        % (len(extra), ", ".join(extra)))

    for secret in secrets:
        if secret not in names:
            continue
        versions = gcloud(["secrets", "versions", "list", secret, "--project=" + project])
        active = [(last(v.get("name", "")), v.get("state", "ENABLED")) for v in versions
                  if v.get("state", "ENABLED") not in NOT_BILLED]
        if len(active) != 1:
            problems.append("%s has %d active version(s), and each one bills (destroy the older ones; "
                            "`task zen:secrets:set` does it on every rotation): %s"
                            % (secret, len(active), ", ".join("%s=%s" % v for v in active) or "none"))
        elif active[0][1] != "ENABLED":
            problems.append("%s's one active version, %s, is %s, so the file cannot be mounted"
                            % (secret, active[0][0], active[0][1]))
    return problems


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--project", required=True)
    parser.add_argument("--secret", required=True, action="append",
                        help="a secret the project must hold; repeat for each one")
    args = parser.parse_args(argv)
    if args.project.startswith("CHANGEME"):
        print("the project is the placeholder %r; set it to the real project id." % args.project,
              file=sys.stderr)
        return 1
    try:
        problems = audit(args.project, args.secret)
    except AuditError as exc:
        print("FAIL  " + str(exc), file=sys.stderr)
        return 1
    if problems:
        for problem in problems:
            print("FAIL  " + problem, file=sys.stderr)
        return 1
    print("ok    %s holds exactly %d secret(s), %s, each with exactly one active version, enabled"
          % (args.project, len(args.secret), ", ".join(args.secret)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
