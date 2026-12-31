# Security remediation plan

> **Status:** written 2026-12-28 after a static security review of `main` at `35ac5c8`
> (jZen pinned at `9aa2fba`), revised the same day so that a session with no history can run any
> unit from this file alone. **Nothing in this plan is built.** The review read code only: no
> request was sent to any environment, nothing was run, and no hosted setting (Supabase Auth, GCP
> IAM, the stored `DB_URL`) was read. Every finding says whether it was confirmed by reading the
> whole code path or is still a hypothesis, and stage 0 turns the hypotheses into facts before
> anything is fixed on their strength.

**Tracking issue:** jlogicsoftware/prudent#417. It lists every unit by stage; the per-unit issues
are opened by unit 0.1.

This plan covers **all 47** findings of that review, including the ones whose answer is "accept and
record" or "the owner does this by hand". A finding with no unit would be a finding that is
silently dropped.

**How to read it.** Section 1 is the procedure every session follows. Section 2 is the list of
decisions only the owner can make, asked once. Section 3 is the findings table. The stages follow.
**Appendix B holds the evidence for every finding** (files, lines, the scenario): a session starts
from its unit and the cards of the findings the unit names, and needs nothing from the review's
conversation. Appendix C lists what the review found sound, so nobody re-checks it. Appendix D
lists every fact in this file that was written from memory and not checked against a source.

All line numbers are as of Prudent `35ac5c8` and jZen `9aa2fba`. A session **re-reads the cited
lines before relying on them**; if the code has moved, the card's description decides, not the
number.

## 1. How the work is run

These are the repository's standing rules (`CLAUDE.md`: "Working agreement", "The agents run
themselves", "The working tree is shared"), applied to this plan.

1. **One unit, one clean session, one worktree.** The coordinating session starts sessions and does
   not implement a unit itself. Each unit is implemented in a **new** session with no history. A
   session never switches branches in the main checkout, which holds the owner's uncommitted work.
2. **The review is another clean session.** After the build session reports its suites green, a
   **second new session** reviews the branch. It is read-only. Its MUST FIX findings go back to
   the build session, and the review session looks again after the fixes.
3. **Approvals are not loosened.** No commit or push without the owner's yes; never onto `main`;
   commit subject at most 50 characters; commits and PRs as `konter-dev` (check `gh auth status`
   before every `gh pr` command and `gh pr view <n> --json author -q .author.login` after it);
   everything published in English; new user-facing wording is shown per language (`en`, `uk`,
   `pl`) in a table and approved by the owner before it is applied.
4. **A jZen limitation is a jZen issue, and a unit blocked on it waits.** Nothing under `../jZen`
   is edited from a Prudent session and no framework source is copied here. No interim workaround
   is built while the issue is open.
5. **No gate exemption for convenience.** If a change trips `verify:controls`,
   `verify:boundaries`, `verify:local-release`, `verify:secrets` or any other gate, the content is
   fixed, not excluded.
6. **A decision is an ADR.** Units marked **ADR: yes** append one entry to `docs/DECISIONS.md`
   with the `add-adr` skill. The number is the next free one **at commit time** (several units run
   in parallel; none is reserved here). The "Current state" section of `CLAUDE.md` is updated in
   the same commit when the unit changes something that section says.
7. **Nothing is deployed by a unit.** Stage 8 is the only deploy, it is the owner's, and it runs
   from the main checkout.
8. **Never print a secret.** Key names only; `scripts/secret_bundle.sh check`, never `get` into
   the transcript. See `CLAUDE.md`, "Never print a secret, masked or not".
9. **Suites that take minutes run in the background** (`long-job` skill); a command that fails
   twice with the same error is handed to the owner, not retried.

### Names

| Thing | Rule | Example for unit 1.4 |
|---|---|---|
| Branch | `fix/sec-<unit>-<slug>` (`docs/sec-<unit>-<slug>` for a documents-only unit); the unit gives the slug | `fix/sec-1-4-env-allowlist` |
| Worktree | The one the app made for the session, if it made one; otherwise `git worktree add -b <branch> ../prudent-sec-<unit> origin/main` | `../prudent-sec-1-4` |
| Issue | The number 0.1 wrote into the unit's heading | |
| PR title | The commit subject, at most 50 characters | |

### The build session's brief

The coordinator sends exactly this, filled in, and nothing from its own analysis:

```
Unit <id> of docs/plans/SECURITY-REMEDIATION-PLAN.md, issue jlogicsoftware/prudent#<n>.
Model: <the unit's Build model>.
Read, in this order: CLAUDE.md; section 1 of the plan; unit <id>; the Appendix B cards of
<finding ids>; Appendix A if it has an entry for them; the owner's answers in section 2 that the
unit names.
Work in a worktree on branch <branch>, made from origin/main.
Do what the unit's "Change" says, write the tests its "Tests" says, run its "Suites".
Stop and report, without committing, when: every "Done when" line holds, or a cited line of code
is not what the card says, or a decision is needed that section 2 does not answer.
Report: what changed (files), each "Done when" line with the evidence (test name, command,
output line), what was not verified, and the wording table if strings were added.
Do not commit, push or open a PR until told.
```

### The review session's brief

```
Review of unit <id> of docs/plans/SECURITY-REMEDIATION-PLAN.md, issue jlogicsoftware/prudent#<n>.
Model: <the unit's Review model>. Read-only: change nothing, commit nothing.
Branch <branch>, worktree <path>, range origin/main..<branch>.
Read: CLAUDE.md; section 1 of the plan; unit <id>; the Appendix B cards of <finding ids>.
Run the reviewers the unit lists (pr-reviewer always), each with the branch name, the worktree
path, the range and the issue number in its brief.
Judge the change against the unit's "Done when" lines and against the finding's scenario: would
the scenario still work? Answer with: a verdict; MUST FIX, SHOULD FIX and nits, each with
file:line; which "Done when" lines you could not confirm and why; a "Documents" note of every
sentence in CLAUDE.md, docs/ or the skills the change makes untrue.
```

The review session's answer comes back to the coordinator as its report. MUST FIX findings are
sent to the build session by message; SHOULD FIX findings are listed to the owner with the merge
question. After the fixes, the coordinator messages the **same** review session with the branch
name and asks it to look again. Then: `docs-and-tickets` with the "Documents" notes, one request
to the owner covering the commit of the work, the fixes and the document edits, the PR, merge
(squash) on green CI when no MUST FIX is open, and "The last step" of `CLAUDE.md` (pull `main`,
remove the worktree and both branches, archive the two sessions).

### Models

A unit names the model that is **necessary and sufficient**: a cheaper one is expected to miss
the stated risk, a dearer one buys nothing.

| Model | Used for |
|---|---|
| `claude-haiku-5-5` | A mechanical change with one deterministic check: a value, a checksum, a digest. |
| `claude-sonnet-5-6` | A bounded change in one tier with a test to write and an ADR or runbook paragraph. |
| `claude-opus-5-6` | A change across tiers, a concurrency or transaction rule, a wire-contract change, or a gate whose false negatives are a security hole. |
| `claude-fable-5-2` | An authentication protocol design, or anything two or three offline devices can interleave. |

The review never runs on a cheaper model than the build; where the risk is in what the change
*misses*, it runs one tier higher.

### Files several units touch

`docs/DECISIONS.md`, `CLAUDE.md`, `docs/persistent-environment.md` and `docs/jzen/README.md` are
appended to by many units; the three `.arb` files of `packages/prudent_ui/lib/l10n/` by every
unit that adds wording. A session that meets a conflict there rebases onto `origin/main` and
re-runs its suites; it never resolves a conflict by dropping the other unit's lines. Code files
shared by units are named in each stage's **Order** line, and those units run one after another.

## 2. Decisions the owner made

**Decided on 2026-12-28: the owner accepted all fourteen proposals below as written.** The
"Proposal" column is therefore the decision, and a unit that names one of these lines may start.
Two of them carry the owner's own words or a remainder:

- **O1.** The repository is public but has no users, so the owner treats the deployed service as
  a test: issues are filed now and may name each defect plainly. The rule that an issue carries
  no step-by-step attack on the deployed service stays, as a matter of form.
- **O14.** Accepted as proposed, which leaves open **who** runs 0.5: the owner runs it, unless
  the owner tells a session to in those words. No session moves the sibling checkout on the
  strength of this line alone.

A question that comes up later and is not on this list goes to the owner; it is not answered by
analogy with these.

| Id | Question | Proposal | Units |
|---|---|---|---|
| O1 | The repository is public. Are the issues for S1, A1, A3, L1 and D1 (and jZen's for A2, A3, A4, L2, L5) filed now, or only after their fix merges? | File now with the defect and the fix, without a step-by-step attack on the deployed service; the deployed service holds test data only. | 0.1, 0.2 |
| O2 | Length limits, in code points. | Names and titles 200 (account name; category, record, transfer, correction and plan title; goal name); payee 200; category description 500; every note 500 (already the cap on envelope, carry-reset and import-row notes). | 2.1 |
| O3 | If a row on the persistent environment is longer than O2 when the migration runs. | The migration stops and names the count by table; the owner shortens or deletes (test data only). | 2.1 |
| O4 | Plans per user; rows per occurrence or reminder read. | 200 plans; 500 rows with a "there are more" flag. | 2.3 |
| O5 | Imported rows a user may commit in 24 hours. | 20 000 (four full statements). | 2.4 |
| O6 | A cap on records per user? | None now; 2.6 pages the reads, and the question is asked again with the storage arithmetic. | 2.6 |
| O7 | What "Forgot PIN?" does in Prudent Local. | Erase this device's copy **and forget the sync key and folder**: the app opens empty and unpaired, and the data returns only by pairing again from another device. | 4.1 |
| O8 | A reminder's text in Prudent Local on Android. | A generic title with no plan name, because the plugin keeps it in plain preferences. | 4.3 |
| O9 | "Copy to the clipboard" for the privacy export in the server-connected app. | Remove it; "Save to a file" exists on every platform. | 4.4 |
| O10 | Hosted Supabase Auth values. | Minimum password length 10, no composition rule, leaked-password check on if the plan has it, reauthentication to change a password on, anonymous sign-ins off, mail confirmation on, access token 3600 s, one-time code 3600 s; rate limits by 5.2's arithmetic. | 5.2 |
| O11 | A required review on `main`. | Required only for the CODEOWNERS paths of 5.3. | 5.3 |
| O12 | `sslmode` if `verify-full` cannot be met without adding a CA file to the image. | Add the CA file to the image. | 1.3 |
| O13 | The lock that keeps a concurrent write out of an erasure. | 3.1's proposal (a per-user advisory lock, shared in the eight create paths nothing else serialises, exclusive in the erasure). The alternative is to record the residual as accepted. | 3.1 |
| O14 | Putting `../jZen` back on the pin (0.5): the checkout is seven commits ahead. | The owner does it, or says the words. | 0.5 |

Wording questions (new `en`, `uk`, `pl` strings, a sentence in a privacy policy) are not on this
list: they are asked per unit, with the table, because the wording does not exist until the unit
writes it.

## 3. The findings

"Confirmed" means the whole path was read. "Hypothesis" means a step depends on behaviour that was
not observed (GoTrue, Cloud Run, a platform) or on a value outside the repository. The evidence
is in Appendix B under the same id.

| Id | Finding | Severity | State | Owner of the fix | Unit |
|---|---|---|---|---|---|
| S1 | A plan with a very long title plus one read of the occurrence list exhausts the 256 Mi single instance | medium | confirmed (size needed is an estimate) | Prudent | 2.1, 2.2, 2.3 |
| S2 | Most free-text fields have no length limit and no small request-body limit exists | medium | confirmed (10 MB default assumed) | Prudent | 2.1, 2.2 |
| S3 | No per-user quotas; record, analytics and occurrence reads load everything; import commits are unbounded | medium | confirmed (volumes are arithmetic) | Prudent | 2.3 to 2.7 |
| S4 | A still-valid access token keeps working after sign-out, password change and erasure; after erasure it can write rows nothing removes | low | confirmed in Prudent; jZen's retention selection not read | jZen, then Prudent | 6.6, 7.4 |
| S5 | A write that races an erasure can survive it; a commit that fails after the sign-in record is deleted leaves the data with nobody able to sign in | low | confirmed by reading, narrowed on re-read (see the card) | Prudent | 3.1 |
| S6 | A constraint violation outside the import key is logged with its row detail | low | confirmed | Prudent | 1.9 |
| S7 | Out-of-range input answers 500 instead of 400 in several places | info | confirmed | Prudent | 2.8 |
| A1 | Session cookies are issued without `Secure` in production | medium | confirmed (not seen on the wire) | Prudent, and jZen's default | 1.1, 6.1 |
| A2 | Registration and password recovery reveal whether an address has an account | medium | jZen path confirmed; GoTrue's half is a hypothesis | jZen | 6.2, 7.1 |
| A3 | An auth link silently replaces the current session with the link's account | medium | confirmed by reading client and server | jZen | 6.3, 7.2 |
| A4 | Rate limits are keyed on the full address: an IPv6 /64 walks around them, there is no counter per mail address, one client can spend the provider's shared budget | medium | keying confirmed; IPv6 reachability and hosted limits are hypotheses | jZen, and hosted settings | 6.4, 7.3, 5.2 |
| A5 | The Supabase project is reachable directly with the public key and nothing asserts its Auth hardening | low-medium | reachability confirmed; hosted values unknown | Prudent | 5.2 |
| A6 | The `prudent://` return address lets another app take a one-time recovery hash | low (documented, ADR-013) | confirmed | Prudent, needs a domain | 9.1 |
| A7 | One-time hashes are in request logs and in the mail relay's click log | info | URL shapes confirmed; logs not read | Prudent | 5.5 |
| A8 | The JWKS refresh interval is probably 60 hours, and one of the two properties may not exist | info | hypothesis | Prudent | 1.2 |
| A9 | No audience check on the token | info | confirmed | Prudent | 1.2 |
| A10 | An anonymised profile keeps its role | info | confirmed | Prudent and jZen | 3.2, 6.6 |
| L1 | "Forgot PIN?" erases the store but keeps the sync key, so folder sync restores everything with no PIN | medium | confirmed by reading, not run | Prudent | 4.1 |
| L2 | The re-lock timer and the PIN lockout trust the wall clock | low-medium | confirmed | jZen | 6.7, 7.5 |
| L3 | On Android the lock storage uses `resetOnError: true` and shares a file with the store key | low | confirmed in the plugin's source | jZen | 6.8, 7.5 |
| L4 | Folder sync follows a symlinked device directory; erase-everywhere deletes what is in it | low | hypothesis | jZen | 6.9, 7.5 |
| L5 | A removed device that still writes to the folder can inject records into, or erase, a device that has not paired again | low | confirmed | jZen | 6.10, 7.5 |
| L6 | Sync reads a whole file before authenticating it, with no size bound | low | confirmed | jZen | 6.11, 7.5 |
| L7 | The sync key is kept under a weaker Keychain class than the store key | low | confirmed | Prudent | 4.2 |
| L8 | The pairing code, which is the sync key, is shown with no re-authentication | info | confirmed | jZen | 6.12, 7.5 |
| L9 | Device-to-device transfer is not excluded for Prudent Local on Android | info | from Android's documentation | Prudent | 1.8 |
| L10 | Reminder text sits in plain app preferences on Android, and Local's manifest declares none of the plugin's receivers | info | confirmed | Prudent | 4.3 |
| L11 | `verify_local_release.py` reads `.yml` workflows only, and jZen's release refusal does not cover a `--profile` build | info | confirmed | Prudent and jZen | 1.7, 6.13 |
| C1 | The server-connected Android app allows backup and signs release with the debug key | low | confirmed | Prudent | 1.6 |
| C2 | The native cookie jar ignores cookie scope | info (not reachable today) | confirmed | jZen | 6.14 |
| C3 | The privacy export can be put on the clipboard in the server-connected app | info (documented) | confirmed | Prudent | 4.4 |
| C4 | No hardened runtime in either macOS project | info | confirmed | Prudent, with signing | 9.2 |
| D1 | The runtime service account can read the migration job's secret, so the two-secret split is not held by IAM | medium-high | runbook confirmed; live binding not read | Prudent | 5.1 |
| D2 | No database connection requires or verifies TLS | medium | scripts and runbook confirmed; stored `DB_URL` not read | Prudent | 1.3 |
| D3 | `deploy/persistent.env` accepts any variable name, so one reviewed-as-data line can redirect secret-handling steps | low-medium | confirmed | Prudent | 1.4 |
| D4 | The DDL password is handed to an image pinned by tag; the native builder image is unpinned | low | confirmed | Prudent | 1.5 |
| D5 | The Maven and Gradle wrapper distributions are not checksum-verified | low | confirmed | Prudent | 1.5 |
| D6 | Repository settings: write token by default, Actions may approve PRs, no review requirement, no CODEOWNERS, no dependency updates | low | confirmed through `gh api` | owner, and Prudent | 5.3 |
| D7 | `JZEN_REF` is not proven to be a commit of jZen's `main` | low | hypothesis | Prudent | 1.10 |
| D8 | Dart dependencies are never audited; `pub get` and local `pnpm install` do not enforce the lockfile | low | confirmed | Prudent and jZen | 5.4, 6.15 |
| D9 | The scheduler trigger token is a stored shared secret on a command line | info (documented) | confirmed | jZen | 6.16 |
| D10 | A rotated `APP_DB_PASSWORD` takes the service down between `set` and the next deploy | info | confirmed | Prudent | 5.6 |
| D11 | The deploy builds from a laptop with no provenance and accepts an unpushed or non-`main` commit | info | confirmed | Prudent | 5.6 |
| D12 | The legacy Supabase `anon` and `service_role` keys were never confirmed disabled | info | open in the docs | owner | 5.7 |
| D13 | One instance, 200 concurrent requests, 256 Mi | info (recorded proof of concept) | confirmed | Prudent | 2.2, 5.6 |
| D14 | CI takes `protoc` by a version range | info | confirmed | Prudent | 1.5 |
| D15 | jZen builds a whole JSON response as a string and then a byte array | info | confirmed | jZen | 6.5 |

Also found, not a vulnerability: the local `../jZen` checkout is at `4c03c61`, seven commits ahead
of the pin `9aa2fba` (sources under `server/` and `client/` are identical; documents and two lines
of `server/pom.xml` differ). Unit 0.5.

## 4. Stages at a glance

| Stage | What | Blocked by |
|---|---|---|
| 0 | Decisions, issues, the pin, reproduction on the local stack, the owner's reads of hosted state | nothing |
| 1 | Small fixes in Prudent's own configuration, scripts and gates | section 2, 0.1 |
| 2 | Server availability: limits, caps, pagination | 0.1, 0.3 |
| 3 | Erasure and identity rules that are Prudent's | 0.1 |
| 4 | Prudent Local's own wiring | 0.1, 0.3 |
| 5 | Deploy, IAM, hosted settings, repository settings | 0.1, 0.4 |
| 6 | jZen issues and their fixes in jZen | 0.2 |
| 7 | Consuming the jZen fixes | the matching unit of 6 |
| 8 | Deploy to the persistent environment and verify | 1 to 5, and 7 where merged |
| 9 | What waits for a domain or for signing | #47, plan unit 12 |

Stages 1 to 5 do not depend on each other and may overlap in time. Inside a stage the **Order**
line decides. Stage 6 starts as soon as 0.2 is done and runs beside everything else.

If time is short, the order of value is: 1.1, 2.1 with 2.2, 4.1, 5.1, 1.3, 1.4, then the rest.

---

## Stage 0 — make the ground true

**Order:** section 2 first. Then 0.1, 0.2, 0.3 and 0.4 in parallel. 0.5 before 0.3 builds anything.

### 0.1 Tracking issues in `jlogicsoftware/prudent`

- **Findings:** all. **Branch:** `docs/sec-0-1-issue-numbers`. **Needs:** O1.
- **The epic exists:** jlogicsoftware/prudent#417, opened 2026-12-28 as `konter-dev`. It names
  the more sensitive units neutrally because O1 was not answered when it was opened; O1 now
  allows plain names, so this unit rewords them, ticks its boxes as units merge, and replaces its "not merged yet" sentence with the
  link to this file once the file is on `main`.
- **Change:** one issue per unit of stages 1 to 5, 7
  and 9, each linked from the epic and each with the finding id(s), the unit's "Done when" lines as checkboxes and a link to
  this file. Units that are owner actions (5.3, 5.7, parts of 5.1 and 5.2) say so in the title.
  An issue states the defect and the fix; it carries no step-by-step attack on the deployed
  service. Then write each issue number into its unit's heading in this file and into the
  epic's list.
- **Build:** `claude-sonnet-5-6`. **Review:** none (the owner reads the epic).
- **Done when:** every unit heading of stages 1 to 5, 7 and 9 carries an issue number; the epic
  lists them in stage order; `gh issue view` shows `konter-dev` as author of each.

### 0.2 Issues in `jZenDev/jZen`

- **Findings:** A1 to A4, S4, A10, L2 to L6, L8, L11, C2, D8, D9, D15.
  **Branch:** `docs/sec-0-2-jzen-issues`. **Needs:** O1, 0.5.
- **Change:** one issue per unit 6.1 to 6.16, as `konter-dev`, in English, each with: the files
  and lines of the Appendix B card **re-read at the pinned `JZEN_REF`**, the scenario, why it matters to
  Prudent, and the acceptance test of stage 6's table. One row per issue in the table of
  `docs/jzen/README.md`. The issue numbers go into the table of stage 6.
- **Build:** `claude-opus-5-6` (an upstream issue that misstates the path costs a round trip with
  another repository). **Review:** `claude-opus-5-6`, checking each issue's citations against the
  pinned checkout.
- **Done when:** sixteen issue numbers are in `docs/jzen/README.md` and in stage 6's table, and
  the review confirmed every cited line.

### 0.3 Reproduce on the local stack

- **Findings:** S1, S2, S3, A1, A2, A3, A8, L1, L4, D7. **Branch:** `docs/sec-0-3-appendix-a`.
  **Needs:** 0.5.
- **Rules:** the local Supabase stack and `task run:*` only; no tracked file changes except
  Appendix A; everything created (users, plans, files, containers, probe apps) is removed at the
  end and the report says what was removed.
- **Change:** measure or try each line below and write the result.
  - **S1, S2:** start the server with the deploy's memory limit (the native image `task
    test:native` builds, run with `--memory=256m`). Find the smallest plan title for which
    `GET /api/v1/occurrences/upcoming?days=366` kills the process, and the number of concurrent
    maximum-size bodies that does. Record the default body limit actually in force.
  - **S3:** time one `GET /api/v1/occurrences/upcoming?days=366` with 100 daily plans (duration,
    SQL statements, connection held).
  - **A2:** with `enable_confirmations = true` in a throwaway copy of `supabase/config.toml`,
    register one confirmed address twice and compare status and body; call `restore-password`
    twice for a known and for an unknown address.
  - **A1:** sign in against the native image of `task test:native` (a `%prod` process) and read
    the attributes of each `Set-Cookie`.
  - **A3:** with two local accounts, open the second account's link in the first account's
    signed-in web session and record what the app shows.
  - **A8:** read the SmallRye JWT documentation for the version the build resolves
    (`./mvnw dependency:tree` in `server/`) and state the unit of
    `smallrye.jwt.jwks.refresh-interval` and whether `cache-time-to-live` is a property.
  - **L1:** in a dev build of Prudent Local on macOS with folder sync over a local directory:
    set a PIN, use "Forgot PIN?", confirm, and record whether the ledger returns. On macOS the
    device-owner check may stand in the way; if it does, say so and mark it *could not be tried
    here* with what a Linux run needs.
  - **L4:** replace the device's own directory in the sync folder with a symlink to a scratch
    directory and record whether files are written through it.
  - **D7:** in a scratch clone of `jZenDev/jZen`, ask `git fetch origin <sha>` for a commit that
    exists only in a fork, as `actions/checkout` would.
- **Build:** `claude-opus-5-6`. **Review:** none; the owner reads the appendix.
- **Done when:** Appendix A has one entry per line above with *reproduced*, *not reproduced* or
  *could not be tried* and the numbers; the state column of section 3 is updated to match. A
  finding that does not reproduce has its units re-read by the owner before they start.

### 0.4 The owner's reads of hosted state

- **Findings:** D1, D2, A4, A5, D12. **Branch:** `docs/sec-0-4-hosted-settings` (the session
  writes down what the owner reports; it reads nothing hosted itself).
- **Owner actions**, with a login made for the task and revoked after it
  (`docs/persistent-environment.md`, "Operator logins last as long as the task"). Each answer is
  a yes/no, a name or a number, never a value of a secret.
  1. `gcloud secrets get-iam-policy` for `PRUDENT_SECRETS` and for `PRUDENT_SECRETS_MIGRATE`, and
     the project policy's members of `roles/secretmanager.secretAccessor`.
  2. For each bundle, whether its `DB_URL` contains `sslmode=` and which mode (a count and the
     mode's name, never the URL); whether the Supabase project has "Enforce SSL" on.
  3. The key names and values of the hosted Auth configuration for: minimum password length,
     required characters, leaked-password check, reauthentication on password change, mail
     autoconfirm, anonymous sign-ins, one-time code lifetime, access token lifetime, and every
     rate limit. **The exact key names are not known to this plan** (Appendix D): the owner lists
     the names the API returns, and 5.2 uses those.
  4. Whether the legacy `anon` and `service_role` API keys are disabled.
  5. `dig AAAA` of the service host.
- **Build:** `claude-sonnet-5-6`. **Review:** none.
- **Done when:** `docs/persistent-environment.md` has a section "Hosted settings as read on
  <date>" with the five answers, merged.

### 0.5 Put the jZen checkout on the pin

- **Needs:** O14.
- **Change:** in `../jZen`: `git checkout --detach` at the `JZEN_REF` of `.github/workflows/ci.yml`,
  then `(cd ../jZen/server && ./mvnw -B install -DskipTests)`. The untracked
  `.agents/skills/finish-pr/` there is the owner's and is left alone. This is the one step of the
  plan that changes the sibling checkout's state; it writes no file there.
- **Who:** the owner, or a session told to in those words.
- **Done when:** `task zen:info` reports that revision and a clean tree, and `task deploy:check-jzen`
  is green.

---

## Stage 1 — small fixes in Prudent

**Order.** Three chains, which may run beside each other; inside a chain, one unit merges before
the next starts, because they edit the same file:

- **Chain A** (`server/src/main/resources/application.properties`): 1.1, then 1.2, then 1.9.
- **Chain B** (`scripts/verify_local_release.py` and its test): 1.8, then 1.6, then 1.7.
- **Chain C** (`scripts/ensure_runtime_login.sh`, `.github/workflows/ci.yml`): 1.3, then 1.5,
  then 1.10.
- 1.6 also edits `ci.yml`: it starts after 1.5 has merged.
- 1.4 stands alone.

### 1.1 `Secure` on the session cookies

- **Findings:** A1. **Branch:** `fix/sec-1-1-secure-cookie`.
- **Fact read for this plan:** the CSRF cookie is issued only with a session
  (`AuthResource.java:384`), so no anonymous request shows a `Set-Cookie`, and `verify:deploy`
  (which signs nobody in) cannot assert it. The native smoke of `task test:native` registers a
  user over plain HTTP against a `%prod` process (`Taskfile.yml:1386`).
- **Change:**
  1. `application.properties`: `session.cookie.secure=true`, `%dev.session.cookie.secure=false`,
     `%test.session.cookie.secure=false`, with a comment saying why the base value is the safe
     one and that jZen's default is `false` (`SessionService.java:48`).
  2. The native smoke (`test:native:smoke` in `Taskfile.yml`): after its sign-in step, fail
     unless each of `zen_access_token`, `zen_refresh_token` and `XSRF-TOKEN` in the response's
     `Set-Cookie` headers carries `Secure` and `SameSite=Lax`, and the two token cookies
     `HttpOnly`. If the smoke signs nobody in today, add a sign-in of the user it registers. If a
     later smoke step relies on curl's cookie jar over `http://localhost`, pass the cookies
     explicitly (`-H 'Cookie: ...'` built from the captured headers) instead of weakening the
     setting.
  3. `task test:e2e` runs a `%dev` server and is unaffected; confirm it and say so.
- **Tests:** a `@QuarkusTest` with a test profile that sets `session.cookie.secure=true` and
  asserts the three cookies after a sign-in against the test GoTrue stub; the smoke assertion.
- **Suites:** `task test:server`, `task test:native`, `task test:e2e`,
  `python3 scripts/test_native_smoke.py`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** with the base property removed, `task test:native` fails on the new assertion;
  with it present, all four suites are green; the ADR names jZen issue 6.1.

### 1.2 Token verification settings

- **Findings:** A8, A9. **Branch:** `fix/sec-1-2-jwt-settings`. **Needs:** 0.3's A8 answer.
- **Change:** `application.properties` lines 61 to 65: set the JWKS refresh to one hour in the
  property's real unit; remove `smallrye.jwt.jwks.cache-time-to-live` if it is not a property of
  the resolved version, or replace it with the one that is. Add
  `mp.jwt.verify.audiences=authenticated` after reading the `aud` claim of an access token of the
  local stack (decode the payload of a local test user's token; a local token is not a secret of
  production, but print only the claim).
- **Tests:** a token with another audience is refused (401); the existing suites' tokens pass.
- **Suites:** `task test:server`, `task test:e2e`, `task test:native`.
- **ADR:** yes (who can sign in is decided by it). **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the comment on the properties cites the documentation page and version for the
  unit; the audience test fails without the property; the three suites are green.

### 1.3 TLS on every database connection

- **Findings:** D2. **Branch:** `fix/sec-1-3-db-tls`. **Needs:** O12.
- **Change:**
  1. `scripts/ensure_runtime_login.sh` (the connection string is built at line 42): refuse, by
     name and without printing the URL, a `DB_URL` whose query has no `sslmode` of `require`,
     `verify-ca` or `verify-full`. The one exception is a host of `localhost`, `127.0.0.1` or a
     Docker network alias the caller names in a new variable `DB_TLS_EXEMPT_HOST`, which only
     `task test:native`'s smoke sets (`Taskfile.yml:1243`, `:1335`); the persistent path never
     sets it, and 1.4's allowlist keeps it out of `deploy/persistent.env`.
  2. `scripts/secret_bundle.sh check`: fail, naming the key and the bundle, when `DB_URL` lacks
     such an `sslmode`. It reads the value inside the existing helper and prints only the name.
  3. Runbook text: `Taskfile.yml:1719` and `:1725` (the `set_key ... DB_URL` lines) and
     `docs/persistent-environment.md`: the URL shape with `?sslmode=verify-full`, and where the
     CA comes from. Per O12, add Supabase's CA certificate to the image in
     `server/src/main/docker/Dockerfile.native-micro` and name it with `sslrootcert`, or, if the
     owner chose `require`, state in the ADR what `require` does not give (no certificate or host
     check).
  4. The runbook's Supabase step: turn on "Enforce SSL".
- **Tests:** `scripts/test_secret_bundle.py` and a new `scripts/test_ensure_runtime_login.py`
  (a stub `docker` on `PATH`, as the other script tests do), each with: no `sslmode`,
  `sslmode=prefer`, `sslmode=disable`, each accepted value, the exempt host, an exempt host that
  does not match. Add the new test to `test:deploy-origin`.
- **Suites:** `task test:deploy-origin`, `task test:native`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-opus-5-6` (a wrong rule is either an outage at the next deploy or a check
  that passes while the connection is unverified). **Review:** `claude-opus-5-6`.
- **Done when:** both scripts refuse a URL without a strong `sslmode` and no error output
  contains the URL; `task test:native` is green with the exempt host; the runbook's two `DB_URL`
  lines show the new shape. **Owner step, stage 8:** set the new `DB_URL` in both bundles.

### 1.4 An allowlist for `deploy/persistent.env`

- **Findings:** D3. **Branch:** `fix/sec-1-4-env-allowlist`.
- **Change:** `scripts/with_env_file.sh` (the loop at lines 38 to 63) accepts only these twelve
  keys, from an explicit list in the script, and refuses any other name with the file and line
  number: `GCP_PROJECT`, `GCP_REGION`, `SERVICE_NAME`, `ARTIFACT_REPO`,
  `RUNTIME_SERVICE_ACCOUNT`, `WEB_API_URL`, `SUPABASE_URL`, `SUPABASE_KEY`, `AUTH_REDIRECT_URIS`,
  `SMTP_HOST`, `SMTP_PORT`, `SMTP_FROM`. The existing "looks like a secret" refusals stay ahead
  of the allowlist, so their messages do not change.
- **Tests:** `scripts/test_with_env_file.py`: each of `PSQL_IMAGE`, `PSQL_DOCKER_ARGS`,
  `JZEN_DIR`, `SUPABASE_API_URL`, `DOCKER_HOST`, `PYTHONPATH`, `CLOUDSDK_CORE_PROJECT`,
  `ALLOW_SCHEMA_ROLLBACK`, `WEB_API_URL_ALLOW_OTHER`, `DB_TLS_EXEMPT_HOST` refused; the committed
  file accepted; the script's list equal to the committed file's keys.
- **Suites:** `python3 scripts/test_with_env_file.py`, `task test:deploy-origin`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-opus-5-6`: the review greps every task and
  script that `deploy:persistent` runs for `${VAR:-` and other environment reads, and reports any
  variable that changes behaviour and is still accepted.
- **Done when:** the ten refused names are refused with the line number; the list test fails
  when a key is added to the file without the script.

### 1.5 Pins and checksums

- **Findings:** D4, D5, D14. **Branch:** `fix/sec-1-5-pins`.
- **Change:**
  1. `scripts/ensure_runtime_login.sh:47`: the default `PSQL_IMAGE` by digest
     (`postgres:17-alpine@sha256:...`), with a comment naming the tag and the date it was read.
  2. The native builder image by digest, as `-Dquarkus.native.builder-image=...@sha256:...` in
     `build:server:native`'s arguments (not in jZen's parent POM).
  3. `distributionSha256Sum` in `server/.mvn/wrapper/maven-wrapper.properties`, in
     `client/android/gradle/wrapper/gradle-wrapper.properties` and in
     `local/prudent_local_client/android/gradle/wrapper/gradle-wrapper.properties`, each the
     distributor's published checksum for the exact `distributionUrl` in that file.
  4. `ci.yml`: `arduino/setup-protoc` with an exact version in place of `29.x`.
- **Tests:** a new `scripts/test_pins.py`, added to `test:deploy-origin`: it fails when any of
  the three wrapper files lacks the checksum, when the `psql` default or the builder image has no
  `@sha256:`, or when the `setup-protoc` version contains `x`.
- **Suites:** `task test:deploy-origin`, `task test:mvnw-warm`, `task test:native`, CI (the
  Android jobs prove the Gradle checksums).
- **ADR:** no. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-haiku-5-5`. **Review:** `claude-sonnet-5-6`: it fetches each checksum from
  the publisher itself and compares, not against the diff.
- **Done when:** `scripts/test_pins.py` passes and fails on each planted violation; CI is green
  on every runner.

### 1.6 The server-connected Android app: no backup, no debug-signed release

- **Findings:** C1. **Branch:** `fix/sec-1-6-client-android-release`. **After:** 1.8, 1.5.
- **Change:** `client/android/app/src/main/AndroidManifest.xml` gets `android:allowBackup="false"`
  and the same backup and transfer attributes 1.8 settled for Local.
  `client/android/app/build.gradle.kts:44-48` (today `signingConfig =
  signingConfigs.getByName("debug")`) takes Local's rule from ADR-158, as
  `local/prudent_local_client/android/app/build.gradle.kts` has it: a keystore named from outside
  the repository, or an unsigned probe, never the debug key; `scripts/android_release_signing.py`
  is reused, not copied. `scripts/verify_local_release.py`'s Android rules take a list of runners
  and cover `client/android`; the task keeps its name and gains the alias
  `verify:android-release`. CI builds the unsigned probe for `client/` as it does for Local.
- **Tests:** planted violations for the second runner in
  `scripts/test_verify_local_release.py`.
- **Suites:** `python3 scripts/test_verify_local_release.py`,
  `python3 scripts/test_android_release_signing.py`, `task verify:local-release`,
  `task test:client:mobile`, CI Android jobs.
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** a release build of `client/` with no signing variables fails before `flutter
  build`; the gate fails on a planted debug key, a planted `allowBackup="true"` and a planted
  keystore in `client/android`.

### 1.7 `verify_local_release.py` reads every place a define can be set

- **Findings:** L11 (Prudent's half). **Branch:** `fix/sec-1-7-release-gate-scope`. **After:** 1.6.
- **Change:** the workflow check also reads `.github/workflows/*.yaml` and composite actions
  under `.github/actions/`, and `Taskfile.yml` and `scripts/` for `--dart-define=ZEN_SYNC` in a
  release or profile build command. The docstring's list of what gets past the gate is updated
  honestly.
- **Tests:** a planted `.yaml` workflow, a planted composite action, a planted Taskfile line, a
  planted script line.
- **Suites:** `python3 scripts/test_verify_local_release.py`, `task verify:local-release`.
- **ADR:** no. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** each planted case fails the gate and the committed tree passes.

### 1.8 Device-to-device transfer excluded for Prudent Local

- **Findings:** L9. **Branch:** `fix/sec-1-8-device-transfer`.
- **Fact read for this plan:** the gate today **forbids** the attribute
  (`scripts/verify_local_release.py:130-131`) and requires `allowBackup="false"` and
  `fullBackupContent="false"` (`:124`). Android's behaviour for target SDK 31 and later is from
  its documentation and was not tested (Appendix D): the session reads the current Android
  backup documentation first and cites it in the ADR.
- **Change:** a new
  `local/prudent_local_client/android/app/src/main/res/xml/data_extraction_rules.xml` that
  excludes every domain under both `<cloud-backup>` and `<device-transfer>`, referenced from the
  manifest; the gate's rule changes from "no `dataExtractionRules`" to "a `dataExtractionRules`
  file that excludes every domain in both sections and includes nothing", and still fails on
  `allowBackup` or `fullBackupContent` other than `false`.
- **Tests:** planted violations: the attribute absent; the file including a domain; the file
  missing either section; a `tools:replace` on the attribute. The merged-manifest check in CI
  still passes.
- **Suites:** `python3 scripts/test_verify_local_release.py`, `task verify:local-release`, CI
  Android job for Local.
- **ADR:** yes (it reverses a rule of the gate). **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the four planted cases fail and the committed tree passes. **Not verified by
  this unit:** a transfer between two real phones (plan unit 12).

### 1.9 No row detail in the database error log

- **Findings:** S6. **Branch:** `fix/sec-1-9-db-error-log`. **After:** 1.2.
- **Change:** `server/src/main/java/prudent/error/StatementKeyLogFilter.java` (lines 23 to 51
  drop only lines naming `import_fingerprint`) drops any Hibernate or Narayana line carrying
  Postgres's `Key (` or `Failing row contains` detail, whatever the constraint;
  `UnhandledExceptionMapper`'s one line stays the only record. Rename the class for what it now
  does and update its registration.
- **Tests:** the filter's test with the `(user_id, account_number)` message and a `Failing row
  contains` message; a `@QuarkusTest` that forces the account-number unique violation and
  asserts the captured log has the request id and SQLSTATE and no run of the number's digits.
- **Suites:** `task test:server`.
- **ADR:** no. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** both tests fail on the old filter and pass on the new.

### 1.10 `JZEN_REF` is a commit of jZen's `main`

- **Findings:** D7. **Branch:** `fix/sec-1-10-jzen-ref-ancestry`. **After:** 1.5.
  **Needs:** 0.3's D7 answer.
- **Change:** `ci.yml` (the pin is at line 84) and `audit.yml` (line 21): after the jZen
  checkout, `git -C <jzen> fetch origin main` and
  `git -C <jzen> merge-base --is-ancestor "$JZEN_REF" origin/main`, failing with a sentence that
  names the pin. `scripts/verify_jzen_pin.py` does the same when `origin/main` is known in the
  local checkout; when it is not, `deploy:check-jzen` fails and says to fetch (a deploy is never
  the moment to skip the check).
- **Tests:** `scripts/test_verify_jzen_pin.py` with a scratch repository: an ancestor passes, a
  side-branch commit fails, no `origin/main` fails with the fetch sentence.
- **Suites:** `python3 scripts/test_verify_jzen_pin.py`, `task deploy:check-jzen`, CI.
- **ADR:** yes. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the three cases behave as said; CI is green with the real pin.

---

## Stage 2 — server availability

**Order.** 2.1, then 2.2. After 2.1: 2.8 (shares the golden vectors and Local's core). After 2.2,
in parallel: 2.3, 2.5, and the chain 2.7 then 2.4 (both edit `ImportWorkflow.java`). 2.6 last: it
and 2.3 both change `proto/prudent/v1/` and `PrudentRepository`.

### 2.1 Length limits on every free-text field, in both ledgers

- **Findings:** S1, S2. **Branch:** `fix/sec-2-1-text-limits`. **Needs:** O2, O3.
- **Change, server:**
  1. A validator `TextLimits` beside `server/src/main/java/prudent/TextRules.java`, counting code
     points (`codePointCount`) as the existing 500 cap does (`ImportWorkflow.java:314`).
  2. Call it where each field is set: `account/AccountResource.java:284` (name);
     `category/CategoryResource.java:276-278` (title, description);
     `record/RecordWriter.java:97-112` (title, payee, note);
     `record/TransferResource.java:125-133` (title);
     `record/CorrectionResource.java:125-140` (title, note);
     `plan/PlanResource.java:229-235` (title, payee, note); `goal/GoalResource.java:278` (name).
     A refusal is 400 with a `failureCode` the client has a sentence for.
  3. Error messages stop echoing caller input: `Ids.parseInBody`, the date and currency messages
     (for example `PlanResource.java:219`, "'<value>' is not an ISO-4217 currency") name the
     field, not the value.
  4. One Flyway migration in Prudent's band adds `CHECK (char_length(col) <= n)` per column. It
     first counts longer rows per table and, per O3, raises with the counts if any exist.
- **Change, Prudent Local:** the same limits in
  `local/prudent_local_core/lib/src/text_rules.dart` (which already holds
  `maxNoteCodePoints = 500`), method for method; `GoldenVectorsTest` writes the boundary cases
  (limit, limit + 1, a limit's worth of astral characters) into
  `local/prudent_local_core/test/golden/text.json`; `Ledger` and `PlanLedger` call them where
  the server does; `MoveIn` holds exported values to them (`move_in.invalid_value`), which is why
  the server's migration must leave no longer row behind. A value that arrives **by sync** from a
  device with an older build is not refused (a merge cannot refuse); the ADR says so.
- **Change, client:** each `…ErrorText` function gets the new code (ADR-147); the forms set
  `maxLength` from one set of constants in `packages/prudent_ui`.
- **Tests:** per field, limit accepted and limit + 1 refused, on the server and in Local; a
  parity scenario in `local/prudent_local_core/parity/scenarios/` with a value at and above each
  limit; a server test that derives every string field of every request message in
  `proto/prudent/v1/` from the descriptors and fails when one has no limit (as
  `PrivacyCoverageTest` derives its coverage from the schema).
- **Suites:** `task test:server`, `task verify:golden`, `task test:local-core`,
  `task test:local-store`, `task test:e2e`, `task zen:test:client`, `task verify:contracts`,
  `task verify:analyze`, `task verify:controls`.
- **ADR:** yes, with a table of every text field, its limit and the test that holds it.
- **Reviewers:** `pr-reviewer`, `regression-guard`, `local-merge-reviewer`, `l10n-reviewer`.
- **Build:** `claude-opus-5-6`. **Review:** `claude-fable-5-2` (four tiers and a merge question).
- **Done when:** the descriptor-derived test passes and fails when a string field is added with
  no limit; the migration is proven on a database with a planted long row (it stops and names
  the count) and without one; every suite is green; the wording table is approved.

### 2.2 A small request-body limit

- **Findings:** S2, D13. **Branch:** `fix/sec-2-2-body-limit`. **Needs:** 0.3's S2 numbers.
- **Fact read for this plan:** the statement upload is not multipart. It is
  `POST /api/v1/import-sessions` with a `CreateImportSessionRequest` whose `bytes content = 2`
  holds the file (`proto/prudent/v1/imports.proto:172-177`); in JSON that is base64, so a 5 MB
  statement (`ImportWorkflow.MAX_CONTENT_BYTES`, line 60) is a body of about 6.7 MB. No
  `quarkus.http.limits.*` is set anywhere in Prudent or in jZen's resources.
- **Change:**
  1. `application.properties`: `quarkus.http.limits.max-body-size=7M`, the upload's ceiling, as
     the global cap.
  2. A Vert.x filter registered by observing `io.quarkus.vertx.http.runtime.filters.Filters`
     (no new extension), ahead of the REST layer: for `POST`, `PUT` and `PATCH` on every path but
     exactly `/api/v1/import-sessions`, answer 413 when `Content-Length` is above 64 KiB and 411
     when a body is sent with no `Content-Length`. Before fixing 64 KiB, measure the largest
     legitimate request (the import row decision with a 500-character note, a record with all
     fields at 2.1's limits) and state it in the ADR. Both answers are a `ZenError` in the shape
     jZen's error mapper produces (read it with the `jzen-reference` skill), with `X-Request-ID`.
  3. If Cloud Run or a client legitimately sends bodies without `Content-Length` (check the Dart
     `http` client on native and the browser's `fetch` for a JSON body: both state a length),
     say what was found; a 411 that breaks a real client is a MUST FIX.
- **Tests:** limit + 1 with `Content-Length` (413); a chunked body with none (411); the upload at
  5 MB accepted and above 7M refused; `ImportFailureMatrixTest`'s `statement.too_large` case
  still answers its rule code for content between 5 MB and the body cap.
- **Suites:** `task test:server`, `task test:native`, `task test:e2e`, `task zen:test:client`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-opus-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** the four tests pass; the native image answers the same (the filter is
  registered there: `task test:native`'s smoke gets one oversized request).

### 2.3 Occurrence and reminder reads are bounded

- **Findings:** S1, S3. **Branch:** `fix/sec-2-3-occurrence-bounds`. **Needs:** O4.
- **Change:**
  1. A cap on plans per user, refused at create in `PlanResource` with a `failureCode` and a
     sentence in `en`, `uk`, `pl`.
  2. `plan/OccurrenceGenerator.java:135-146` (`insertIfAbsent`, one `INSERT` per date) becomes
     one `INSERT ... SELECT unnest(:dates) ... ON CONFLICT DO NOTHING` per plan and window,
     keeping ADR-038's idempotence and window rules.
  3. `plan/OccurrenceResource.java:257-312` (`view`, used by `/upcoming` and `/overdue`) and
     `plan/ReminderResource.java:171-190` answer at most the O4 number of rows, in today's order,
     and a new boolean on the list response says when there are more. Contract-first
     (`sync-contracts` skill). The client shows a sentence when a list is cut. Prudent Local's
     `PlanLedger` answers the same field (always false is acceptable only if the ADR argues that
     one device cannot reach the cap; otherwise it cuts the same way).
  4. With a 200-code-point title and 500 rows the worst response is small; state the arithmetic
     in the ADR instead of changing the occurrence message.
- **Tests:** generation still idempotent (the existing generator tests); the plan above the cap
  refused; more due occurrences than the page answer the page and the flag; one `INSERT` per
  plan and window (statement count).
- **Suites:** `task test:server`, `task verify:contracts`, `task test:local-store`,
  `task test:e2e`, `task zen:test:client`, `task verify:analyze`.
- **ADR:** yes.
- **Reviewers:** `pr-reviewer`, `regression-guard`, `local-merge-reviewer`, `l10n-reviewer`;
  `visual-verify` or `device-verify` offered.
- **Build:** `claude-opus-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** the four tests pass; the parity scenarios `plans`, `occurrence_windows`,
  `occurrences`, `schedule_change`, `day_boundary` and `reminders` still agree with the server.

### 2.4 Import commits are rate-bounded

- **Findings:** S3. **Branch:** `fix/sec-2-4-import-daily-limit`. **After:** 2.7. **Needs:** O5.
- **Change:** a per-user ceiling on committed import rows per rolling 24 hours, computed from
  `committed_written` of the user's sessions committed in that window, checked inside the
  commit's transaction after the session and account locks (`LedgerImportCommitter`). A refusal
  is the rule code `commit.daily_limit` with a sentence in `en`, `uk`, `pl`; `ImportRule` in
  `local/prudent_local_core` gets the name only (Local has no such limit: one person, one
  device; the ADR says so). Note that committed sessions' rows are deleted when a session ends;
  confirm that the counts on the session row outlive that, and if sessions themselves are swept
  within 24 hours, keep the count where it survives.
- **Tests:** a case in `ImportCommitFailureTest`; `ImportRuleCatalogueTest` and the client's
  rule-message test pass with the new code.
- **Suites:** `task test:server`, `task zen:test:client`, `task verify:golden`,
  `task test:local-core`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `regression-guard`, `l10n-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-opus-5-6` (the counter's transaction).
- **Done when:** the commit that crosses the ceiling is refused whole and writes nothing; two
  concurrent commits cannot both pass under the ceiling.

### 2.5 Analytics aggregates in SQL

- **Findings:** S3. **Branch:** `fix/sec-2-5-analytics-sql`.
- **Change:** `AnalyticsResource.java` (the reads near lines 98 and 168 load entities and sum in
  Java) becomes two `GROUP BY` queries returning sums in minor units, with the semantics
  unchanged: expenses only; a transfer, a correction, income and a refund are not spend; one
  currency, never inferred; whole-month windows; the UTC anchor.
- **Tests:** the existing analytics tests and
  `tools/prudent_parity_server/test/analytics_large_test.dart` are the oracle: no figure moves.
- **Suites:** `task test:server`, `task test:e2e`.
- **ADR:** no. **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-opus-5-6` (refunds, transfers and
  corrections are where a rewritten sum goes wrong).
- **Done when:** every analytics test and the large parity run are green and no entity list is
  loaded for either read.

### 2.6 Record lists are paged

- **Findings:** S3. **Branch:** `fix/sec-2-6-record-paging`. **After:** 2.3. **Needs:** O6.
- **Fact read for this plan:** `record/RecordEntity.java:488-545` (`search`) builds a JPQL filter,
  orders by `date desc, id`, loads every matching row and applies the text search in Java
  because of ADR-106 (the fold is a JVM table Local mirrors; SQL `LIKE` and `lower()` cannot
  copy it). So the text match stays in Java.
- **Change:** contract-first. `GET /api/v1/records` and a category's records take `cursor` and
  `limit` (default 100, maximum 500) and answer a next cursor; the cursor is the `(date, id)` of
  the last row, opaque to the client. Without a search term the page is one SQL query with a
  keyset condition. With a search term the server walks the same ordered query in batches of 500
  and applies `TextRules.matchesAny` until the page is full or the rows end, so memory is
  bounded by the batch. `PrudentRepository`'s record reads take the cursor;
  `ServerPrudentRepository` and `LocalPrudentRepository` implement it; the record list screen
  loads the next page on scroll. The privacy export is not paged.
- **Tests:** pages are stable and complete under inserts between requests (no row twice, none
  missed among rows that existed at the first request); search across batch boundaries; the
  client's list test; a parity scenario with more than one page.
- **Suites:** `task test:server`, `task verify:contracts`, `task zen:test:client`,
  `task test:client:mobile`, `task test:local-store`, `task test:e2e`, `task verify:analyze`,
  `task verify:controls`.
- **ADR:** yes.
- **Reviewers:** `pr-reviewer`, `regression-guard`, `local-merge-reviewer`, `l10n-reviewer` if a
  string is added; `visual-verify` or `device-verify` offered.
- **Build:** `claude-opus-5-6`. **Review:** `claude-fable-5-2`.
- **Done when:** no route loads an unbounded list of records except the export; the tests above
  pass; the storage arithmetic for O6 is in the ADR.

### 2.7 Open-session count is atomic

- **Findings:** S3. **Branch:** `fix/sec-2-7-open-session-count`.
- **Change:** the "at most `prudent.import.max-open-sessions`" check in
  `imports/ImportWorkflow.java:100` runs under a per-user advisory transaction lock in a key
  space of its own (the pattern of `AccountEntity.java:240`), taken before the count.
- **Tests:** in the style of `AccountConcurrencyTest`: eleven parallel uploads, exactly ten
  sessions.
- **Suites:** `task test:server`.
- **ADR:** no. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-opus-5-6` (lock order against ADR-133 and
  ADR-134).
- **Done when:** the concurrency test passes twenty times in a row.

### 2.8 Out-of-range input answers 400

- **Findings:** S7. **Branch:** `fix/sec-2-8-range-checks`. **After:** 2.1.
- **Change:** one check each, answering 400 (or 404) with a `ZenError`:
  1. a date outside what Postgres stores, wherever `LocalDate.parse` feeds a column (records,
     transfers, corrections, plans, goals);
  2. `AnalyticsResource.java:87-91`: a year or month out of range;
  3. an empty body (a null request message) on every resource: one place, if the JAX-RS reader
     or a filter can refuse it for all;
  4. a single amount is bounded so that no reachable sum overflows a `long`
     (`RecordEntity.java:333-348`, `:547-561`; `Math.addExact` in `BudgetCalculator` and
     `FreeMoney`); the bound is argued in the ADR and mirrored in `prudent_local_core`'s money
     rules with golden vectors (`test/golden/money.json`);
  5. `plan/OccurrenceResource.java:203` and `:246`: a plan a concurrent delete removed is 404.
- **Tests:** one per case, asserting the status and that no 500 is logged.
- **Suites:** `task test:server`, `task verify:golden`, `task test:local-core`,
  `task test:local-store`, `task test:e2e`.
- **ADR:** yes (the amount bound is a rule both ledgers hold).
- **Reviewers:** `pr-reviewer`, `regression-guard`, `local-merge-reviewer`.
- **Build:** `claude-opus-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** each listed input answers 400 or 404 on the server and is refused the same way
  in Local; parity agrees.

---

## Stage 3 — erasure and identity rules that are Prudent's

### 3.1 A write cannot survive, or break, an erasure

- **Findings:** S5. **Branch:** `fix/sec-3-1-erasure-lock`. **Needs:** O13.
- **Facts read for this plan:**
  - `privacy/PrudentDataEraser.java:97-127` deletes in a fixed order (records, occurrences,
    plans, budgets, resets, goals' entries and goals under `GoalEntity.lockAllOwned`, import rows
    and sessions, accounts, categories, settings). Foreign keys to accounts and categories have
    no cascade and are checked at the statement, so a record or plan that a concurrent request
    commits after its table's delete makes the account or category delete **fail at once**,
    before the sign-in record is touched: the transaction rolls back, nothing is erased, and a
    retry works. That part of the original finding is not a half-done erasure.
  - What **can** survive: a row created concurrently in a table nothing later references in the
    same transaction: a new account, category, settings row, goal, budget, reset, import session
    or plan committed after its table's delete.
  - Prudent's tables have **no foreign key to `users`**, on purpose
    (`V20260817090000__prudent_init.sql:20`), so locking the `users` row blocks nothing.
  - The only per-user advisory lock today is ADR-134's
    (`account/AccountEntity.java:240`, `pg_advisory_xact_lock(:space, :user)`).
  - `privacy/SignInRecordEraser.java:62-91` runs last, flushes first, and already treats a 404
    from GoTrue as success, so an erasure re-run after a failed commit completes.
- **Change (the proposal of O13):**
  1. A new advisory key space `ERASURE`. `PrivacyResource.erase` (lines 97 to 113) and
     `OperatorErasureResource.erase` (lines 87 to 106) take it **exclusive** for the user as the
     transaction's first statement.
  2. The create paths that nothing else serialises take it **shared**
     (`pg_advisory_xact_lock_shared`) as their first statement, ahead of every other lock,
     ADR-134's included: account create, category create, the settings write, goal create,
     budget put, carry-over reset create, import session create, plan create. After taking it,
     each re-reads the `users` row and answers 401 when it is anonymised (the erasure committed
     while the request waited).
  3. Lock order is written into the ADR against ADR-133, ADR-134 and ADR-144: erasure lock, then
     the default-account lock, then account rows, then goals in id order.
  4. The commit that fails after GoTrue answered cannot be closed by a lock. The exception
     mapper logs one line with the user id and the fixed marker `erasure-commit-failed`, and
     `docs/persistent-environment.md` gets the operator's step: run
     `POST /api/v1/admin/privacy/users/{id}/erase`, which completes because of the 404 rule.
- **Tests:** per create path, a concurrency test in the style of `AccountConcurrencyTest`: the
  create racing an erasure either is refused (401) or is erased, never left; a test that derives
  every table with a `user_id` from the schema and fails when its create path is not on the list
  (as `PrivacyCoverageTest` does); a test with the GoTrue stub succeeding and the commit failing
  that asserts the marker line and that a second erasure completes.
- **Suites:** `task test:server`, `task test:e2e`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-opus-5-6`. **Review:** `claude-fable-5-2` (lock order across every write
  path is exactly what a same-tier review misses).
- **Done when:** the eight race tests pass twenty times in a row; no existing concurrency test
  (`AccountConcurrencyTest`, `DefaultAccountConcurrencyTest`, `CorrectionConcurrencyTest`,
  `GoalConcurrencyTest`) deadlocks or slows beyond noise; the schema-derived test fails when a
  table with `user_id` is added without a create path on the list.

### 3.2 An anonymised profile has no role

- **Findings:** A10 (Prudent's half). **Branch:** `fix/sec-3-2-anonymised-role`.
- **Fact read for this plan:** `privacy/PrudentIdentityAnonymiser.java:46-57` writes jZen's
  `User` entity directly (email, nickname, display name, avatar, verified flag) and leaves
  `role` (`User.java:63`, a `UserRole`).
- **Change:** set `user.role` to the ordinary user's value there. jZen's own retention
  anonymiser is 6.6's.
- **Tests:** `PrivacyDormancyErasureTest` and the self-erase and operator-erase tests assert the
  role after anonymisation, starting from an admin.
- **Suites:** `task test:server`.
- **ADR:** no. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the three tests fail without the line and pass with it.

---

## Stage 4 — Prudent Local's own wiring

**Order.** 4.1, then 4.2 (both edit `local/prudent_local_client/lib/core/local_session.dart`).
4.3 and 4.4 beside either.

### 4.1 "Forgot PIN?" does not bring the ledger back without proof

- **Findings:** L1. **Branch:** `fix/sec-4-1-forgot-pin`. **Needs:** O7, 0.3's L1 result.
- **Facts read for this plan:** `local/prudent_local_client/lib/core/local_boot.dart:54-57`
  passes `eraseDeviceCopy: session.eraseThisDevice` to `ZenPinLock.load`.
  `local_session.dart:354` (`eraseThisDevice`) erases the store and calls `_reopen` (line 407),
  which calls `_restartSync` (line 421) with the key still in secure storage under
  `prudent_local.sync_key` (line 43). `startAfresh` (line 392) is the method that deletes the
  key (line 394) before erasing.
- **Change:** `local_boot.dart` passes `ZenPinLock.load` an eraser that forgets the sync key and
  the folder reference, stops sync, and then erases the device's copy: `startAfresh`'s effect,
  under a name that says what it is for (for example `eraseAndUnpair`), so that
  `eraseThisDevice`, which the Privacy screen's "erase here" uses, keeps its meaning.
  `PickerCopies` and `LocalErasure.copyMayRemain` behave as today. The "Forgot PIN?"
  confirmation and the notice after it say that the device must be paired again; the wording of
  that confirmation is jZen's (`zen_ui_lock`), so if it cannot be given by the application, that
  is a jZen issue to file and a row in `docs/jzen/README.md`, and the unit ships the behaviour
  with the notice Prudent does own. `docs/privacy-policy-local.md` (the lines near 284) says
  what the PIN does and does not protect on a device with no device-owner check; the sentence is
  the owner's to approve.
- **Tests:** a widget test in `local/prudent_local_client/test/`: PIN set, folder sync
  configured over `ZenFolderCloud`, recover by erasing, then: no sync key in storage, no sync
  running, an empty store, and a further sync pass brings nothing. The existing erase-here test
  still restores from the folder. `integration_test/app_test.dart` gets the path on macOS.
- **Suites:** `(cd local/prudent_local_client && flutter test --dart-define=ZEN_ENV=local
  --dart-define=ZEN_PLATFORM=macos)`, the same with `android`, `task test:local-store`,
  `task verify:local-release`, `task verify:analyze`, `task verify:controls`.
- **ADR:** yes.
- **Reviewers:** `pr-reviewer`, `regression-guard`, `l10n-reviewer`; `device-verify` offered
  (macOS dev build).
- **Build:** `claude-opus-5-6`. **Review:** `claude-fable-5-2`: the review walks every other
  path that reopens the store or restarts sync (`_reopen`, `_restartSync` and their callers at
  lines 147, 275, 313) and asks of each whether it can restore data past the lock.
- **Done when:** the new widget test fails on `main` and passes on the branch; the erase-here
  test is unchanged and green. **Not verified by this unit:** Windows and Linux, where the
  finding lives (plan unit 12).

### 4.2 The sync key under the store key's Keychain class

- **Findings:** L7. **Branch:** `fix/sec-4-2-sync-key-storage`. **After:** 4.1.
- **Facts read for this plan:** the sync key is written through `ZenLockStorage`
  (`local_session.dart:303`, `:335`), whose Apple accessibility is `first_unlock_this_device`
  (`../jZen/client/zen_ui_lock/lib/src/state/zen_lock_storage.dart:36-43`); the store key uses
  `unlocked_this_device` and `AndroidOptions(resetOnError: false)`
  (`../jZen/client/zen_store_key/lib/src/zen_device_store_key.dart:95-105`).
- **Change:** the sync key and the folder reference move to a `FlutterSecureStorage` of Local's
  own with the store key's options on each platform, including the macOS dev-build keychain rule
  of jZen ADR-087 (read how `ZenDeviceStoreKey` selects the keychain and do the same). A one-time
  migration reads the old item, writes the new, verifies the read-back and only then deletes the
  old; a failed migration leaves the old item in place and reports a `SyncProblem`, never a
  silent re-pair. 4.1's eraser deletes both locations.
- **Tests:** migration old to new; migration interrupted after the write; a device with only the
  new item; a device with neither; 4.1's test still green.
- **Suites:** Local's `flutter test` (both platforms, as in 4.1),
  `integration_test/app_test.dart`, `client/test/macos_entitlements_test.dart`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-opus-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** the four migration tests pass; no code path reads the sync key from
  `ZenLockStorage` except the migration. **Not verified by this unit:** a locked iPhone (plan
  unit 12).

### 4.3 Reminders in Prudent Local on Android

- **Findings:** L10. **Branch:** `fix/sec-4-3-local-reminders-android`. **Needs:** O8.
- **Change:**
  1. `local/prudent_local_client/android/app/src/main/AndroidManifest.xml` declares the
     receivers and permissions `flutter_local_notifications` needs to fire a scheduled
     notification, as `client/android/app/src/main/AndroidManifest.xml` does (compare the two);
     each new component is named in the ADR with why it is needed, and `verify:local-release`
     still passes.
  2. Per O8, Prudent Local schedules a generic title with no plan name (`en`, `uk`, `pl`); the
     server-connected app keeps its text. The scheduler in
     `packages/prudent_ui/lib/notification/` takes the title from its caller so that the two
     apps differ only in their composition roots. `docs/privacy-policy-local.md` says what is
     handed to the operating system.
- **Tests:** the scheduler's tests with the Local wording; a manifest test that the receivers
  are declared and that nothing else is exported.
- **Suites:** Local's `flutter test` with `ZEN_PLATFORM=android`, `task zen:test:client`,
  `task verify:local-release`, CI.
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `l10n-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the manifest test passes; no plan title reaches the notification plugin in
  Local (a test asserts the scheduled payload). **Not verified by this unit:** a notification
  firing on a device (never seen, ADR-056).

### 4.4 The export on the clipboard

- **Findings:** C3. **Branch:** `fix/sec-4-4-export-clipboard`. **Needs:** O9.
- **Change (if O9 is "remove"):** the copy action in
  `packages/prudent_ui/lib/privacy/privacy_screen.dart` (near line 40), its strings in the three
  `.arb` files, its test, and the sentence in `docs/privacy-policy.md` that describes it. If O9
  is "keep", the unit is the ADR alone.
- **Suites:** `task zen:test:client`, `task verify:analyze`, `task verify:controls`.
- **ADR:** yes, either way. **Reviewers:** `pr-reviewer`, `l10n-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** no code path writes the export to the clipboard (a grep for `Clipboard` in
  `packages/prudent_ui/lib/privacy/` finds nothing), or the ADR records the acceptance.

---

## Stage 5 — deploy, IAM, hosted settings, repository settings

**Order.** 5.1 after 1.4 (it adds a key to the allowlist) and before 5.6 (both edit the deploy
tasks). 5.2 after 0.4. 5.6 after stage 2 and 0.3. 5.3, 5.4, 5.5 and 5.7 beside anything.

### 5.1 The two-secret split held by IAM

- **Findings:** D1. **Branch:** `fix/sec-5-1-secret-iam`. **Needs:** 0.4 answer 1.
- **Facts read for this plan:** the runbook's step 1f (`Taskfile.yml:1647-1653`) grants
  `roles/secretmanager.secretAccessor` **on the project** to `prudent-runtime`; the migration
  job (`Taskfile.yml:2060`) and the service (`:2112`) both run as `${RUNTIME_SERVICE_ACCOUNT}`;
  `docs/persistent-environment.md:79` says the project-level grant is accepted, a sentence
  written before the split.
- **Change:**
  1. Runbook and docs: two service accounts, `prudent-runtime` (service) and `prudent-migrate`
     (job); **no project-level** accessor; one binding per secret:
     `gcloud secrets add-iam-policy-binding PRUDENT_SECRETS --member=serviceAccount:prudent-runtime@PROJECT.iam.gserviceaccount.com --role=roles/secretmanager.secretAccessor`
     and the same for `PRUDENT_SECRETS_MIGRATE` with `prudent-migrate`.
  2. `Taskfile.yml`: the job deploys with `--service-account="${MIGRATE_SERVICE_ACCOUNT}"`.
     `MIGRATE_SERVICE_ACCOUNT` is a public value: add it to `deploy/persistent.env`, to 1.4's
     allowlist, to `scripts/public_config.sh`'s validation and to
     `scripts/test_with_env_file.py`.
  3. `verify:deploy` fails when: the service's account is in the migrate secret's policy; the
     job's account is in the service secret's policy; either account holds a project-level role
     granting `secretmanager.versions.access`; the service and the job run as the same account.
     It reads policies, never a value.
  4. `scripts/test_verify_secrets.py` still refuses `versions access` in any task.
- **Tests:** over a stub `gcloud`, one per failing case of item 3, in
  `scripts/test_deploy_origin_tasks.py` or a sibling added to `test:deploy-origin`.
- **Suites:** `task test:deploy-origin`, `python3 scripts/test_verify_secrets.py`,
  `python3 scripts/test_with_env_file.py`, `python3 scripts/test_public_config.py`.
- **ADR:** yes (it completes ADR-172). **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-opus-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** the four failing cases fail and a correct layout passes, against the stub.
  **Owner steps, in this order, in stage 8:** create `prudent-migrate`; add the two per-secret
  bindings; deploy; `task verify:deploy`; **only then** remove the project-level binding;
  `task verify:deploy` again. Removing the project binding first takes the service down at its
  next cold start.

### 5.2 A gate on the hosted Auth settings

- **Findings:** A4, A5. **Branch:** `fix/sec-5-2-hosted-auth-gate`. **Needs:** O10, 0.4 answers
  3 and 5.
- **Facts read for this plan:** `scripts/hosted_mail_templates.py` reads the project's Auth
  configuration and checks only `site_url`, `uri_allow_list`, the `smtp_*` fields and the
  `mailer_*` subjects and templates. The local stack's `supabase/config.toml` has
  `minimum_password_length = 6`, `password_requirements = ""`, `enable_confirmations = false`,
  `secure_password_change = false`, and `[auth.rate_limit]` with `sign_in_sign_ups = 30`,
  `token_refresh = 150`, `token_verifications = 30`. jZen's own limits are in
  `../jZen/server/zen-ratelimit/src/main/resources/META-INF/microprofile-config.properties`
  (lines 46 to 73).
- **Change:** a new `scripts/hosted_auth_settings.py` behind `task verify:auth-settings:hosted`
  (run through `scripts/with_env_file.sh deploy/persistent.env`, taking the operator's token
  from the shell as the mail-template task does). It fails unless each chosen value of O10
  holds, using the key names 0.4 recorded. The chosen values live in one tracked file with a
  comment each; `supabase/config.toml` is brought to the same values and a test compares the
  two. The per-address budgets are set from arithmetic the ADR shows: every Prudent user reaches
  GoTrue from Cloud Run's addresses, so the provider's per-address budget must be above what
  `zen-ratelimit` lets through in the same window for all users together, or one client can
  spend it for everyone.
- **Tests:** `scripts/test_hosted_auth_settings.py` over recorded configuration documents, one
  per failing field; the `config.toml` comparison.
- **Suites:** the script's test, `task verify:mail-templates`, `task test:e2e` (a short
  password is now refused locally, so fixtures may change: change the fixtures, not the limit).
- **ADR:** yes. **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-opus-5-6` (the local stack's settings feed every end-to-end test).
  **Review:** `claude-opus-5-6`.
- **Done when:** each failing field fails the gate against its recorded document; `task
  test:e2e` is green on the new `config.toml`. **Owner step:** set the values in the dashboard
  and run the gate.

### 5.3 Repository settings and ownership

- **Findings:** D6. **Branch:** `fix/sec-5-3-repo-ownership`. **Needs:** O11.
- **Owner actions in GitHub's settings** (a session does not change security settings): Actions'
  default token permission to read-only; "Allow GitHub Actions to create and approve pull
  requests" off; allowed actions limited to GitHub's and the ones the two workflows use, with
  SHA pinning required; on `main`, the review requirement of O11.
- **Change:** `.github/CODEOWNERS` naming the owner for `.github/`, `deploy/`, `scripts/`,
  `Taskfile.yml`, `server/src/main/resources/application.properties`,
  `server/src/main/resources/db/migration/`, `supabase/` and `.claude/`;
  `.github/dependabot.yml` for `github-actions`, `maven` (`server/`), `npm` (`admin/`) and `pub`
  (each Dart package), weekly and grouped.
- **Tests:** a new script test, in `test:deploy-origin`, that every workflow has a top-level
  `permissions:` block and every `uses:` is a 40-hex SHA.
- **Suites:** `task test:deploy-origin`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the test passes and fails on a planted tag-pinned action and a workflow with no
  `permissions:`; the owner reports the four settings changed
  (`gh api repos/jlogicsoftware/prudent/actions/permissions/workflow` shows `read`).

### 5.4 Dart dependencies are audited

- **Findings:** D8 (Prudent's half). **Branch:** `fix/sec-5-4-audit-dart`.
- **Change:** `task audit` (`Taskfile.yml:1037`) gets `audit:dart`: a new
  `scripts/audit_dart.py` reads every tracked `pubspec.lock` (`client/`, `packages/*`,
  `local/*`, `tools/*`) and queries OSV's `Pub` ecosystem in one batch, as
  `scripts/audit_maven.py` does for Maven, with the same `scripts/audit-suppressions.txt` and
  the same rule that a suppression is argued. `audit.yml` runs it.
- **Tests:** `scripts/test_audit_dart.py` over a recorded OSV answer: a vulnerable package
  fails; a suppressed one passes and prints its reason; a `path:` dependency is skipped by name.
- **Suites:** the script's test; `task audit` (needs the network).
- **ADR:** no. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the three cases behave as said and `task audit` is green or names real
  advisories, which are then reported to the owner, not suppressed.

### 5.5 One-time hashes in logs

- **Findings:** A7. **Branch:** `docs/sec-5-5-auth-link-logs`.
- **Change:** `docs/persistent-environment.md` gets the operator's steps: a Cloud Logging
  exclusion (or a one-day bucket) for request log entries whose path is `/auth/confirm` or
  `/auth/callback`, or `/` with a `token_hash` query; and the one-time code lifetime of 5.2.
  One sentence for `docs/privacy-policy.md` that a link's one-time code passes through the mail
  relay and the host's request log, shown to the owner before it is applied.
- **ADR:** yes (an accepted residual, recorded). **Reviewers:** `docs-and-tickets` only.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the runbook has the steps and the ADR is merged. **Owner step:** create the
  exclusion.

### 5.6 Runbook truths

- **Findings:** D10, D11, D13. **Branch:** `fix/sec-5-6-deploy-runbook`. **After:** 5.1, stage 2.
- **Change:**
  1. `docs/persistent-environment.md:257` (the `APP_DB_PASSWORD` rotation row): the `set` is
     **immediately followed by** the deploy that runs `ensure_runtime_login.sh`, with the
     reason: the bundle is mounted at `latest` with `min-instances=0`, so a cold start in
     between reads a password the role does not have yet. No code check is added: whether the
     login was ensured cannot be read without the value.
  2. `deploy:cloudrun` refuses a commit that is not an ancestor of `origin/main` after a fetch,
     unless `ALLOW_NON_MAIN_DEPLOY=1`, which only a disposable environment sets; 1.4's
     allowlist keeps it out of `deploy/persistent.env`.
  3. Capacity (`Taskfile.yml:2114-2115`, `--max-instances=1 --concurrency=200 --memory=256Mi`):
     re-argue with 0.3's numbers after stage 2, and either change the values or keep them with
     the arithmetic in the ADR.
  4. Provenance (a laptop build with no signature) is recorded as accepted for a proof of
     concept, with the condition that ends the acceptance (real finances, #47).
- **Tests:** `scripts/test_deploy_origin_tasks.py`: a non-`main` commit refused; the flag
  accepted; the flag refused in `deploy/persistent.env`.
- **Suites:** `task test:deploy-origin`, `python3 scripts/test_with_env_file.py`.
- **ADR:** yes. **Reviewers:** `pr-reviewer`.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** the three test cases pass and the four points are in the docs and the ADR.

### 5.7 The legacy Supabase keys

- **Findings:** D12. **Branch:** `docs/sec-5-7-legacy-keys`.
- **Owner action:** disable the legacy `anon` and `service_role` keys in the dashboard; then one
  sign-in and `task verify:deploy`.
- **Change:** the "Open action" paragraph at `docs/persistent-environment.md:149-152` becomes
  the dated record of what was done.
- **Build:** `claude-haiku-5-5`. **Review:** none beyond `docs-and-tickets`.
- **Done when:** the paragraph no longer says "open" and carries the date.

---

## Stage 6 — jZen: one issue each, fixed in jZen

Each row is an issue filed by 0.2. The fix is made in the jZen repository, in a clean session
whose working directory is that repository and under that repository's rules, with its review in
another clean session; this plan does not prescribe jZen's branch names or ADR numbers. It fixes
the **acceptance test Prudent holds jZen to** and the model the fix needs. The evidence for each
is the Appendix B card of the finding named.

| Unit | Finding | The fix | Acceptance test | Build / Review |
|---|---|---|---|---|
| 6.1 | A1 | `session.cookie.secure` defaults to `true`, or a production process refuses to boot with it false; the review document's "defaulted `true`" corrected | A production-profile boot without the property issues `Secure` cookies | `claude-sonnet-5-6` / `claude-sonnet-5-6` |
| 6.2 | A2 | The `email_taken` raised by `upsertOnLogin` is treated like the upstream one; one constant 202 body for a new, a pending and an existing address; `restore-password` answers 204 for every upstream 4xx and 429 | Byte-identical status and body for the three registration cases; two recovery calls each for a known and an unknown address are indistinguishable | `claude-opus-5-6` / `claude-fable-5-2` |
| 6.3 | A3 | The legacy fragment exchange and `POST /auth/session` are removed; a link is bound to the install that asked for it (a nonce stored at register and restore time and echoed through `next`); a link that resolves to another identity than the signed-in one asks first, naming the account | A link for account B opened in A's session leaves A signed in until the person confirms; a link without the install's nonce is refused; the fragment form is refused | `claude-fable-5-2` / `claude-fable-5-2` |
| 6.4 | A4 | IPv6 subjects counted by /64; a durable counter per hashed mail address on login, register and recover; a process-wide ceiling below the provider's per-address budget; the counters table cannot grow without bound under subject rotation | 1 000 addresses of one /64 share one bucket; 11 logins for one mail address from 11 addresses are limited; the table stays bounded | `claude-opus-5-6` / `claude-fable-5-2` |
| 6.5 | D15 | The proto JSON writer streams | A 50 MB list response is written with bounded heap | `claude-sonnet-5-6` / `claude-opus-5-6` |
| 6.6 | S4, A10 | A revoked-session check (the `session_id` claim) per request, fed by sign-out, password change and erasure; an identity whose `users` row is anonymised or absent is refused; the retention anonymiser resets the role | A token copied before sign-out is refused after it; a token of an erased user is refused; a re-registered anonymised admin is an ordinary user | `claude-fable-5-2` / `claude-fable-5-2` |
| 6.7 | L2 | A boot-monotonic clock that counts sleep for the re-lock and the lockout; a clock that went backwards, or a reboot, means "locked" and "still shut" | Setting the time back does not avoid the re-lock; setting it forward does not shorten the lockout | `claude-opus-5-6` / `claude-opus-5-6` |
| 6.8 | L3 | `ZenSecureLockStorage` passes `AndroidOptions(resetOnError: false)` | A failing read of the PIN hash leaves the store key in place | `claude-sonnet-5-6` / `claude-opus-5-6` |
| 6.9 | L4 | `ZenDirectoryAccess` refuses a path with a link below the chosen folder | A symlinked device directory is reported and neither written into nor deleted through | `claude-opus-5-6` / `claude-opus-5-6` |
| 6.10 | L5 | The device records in its own store that the key was replaced the first time it sees the marker; an erase marker under a replaced key is ignored; the rekeying device re-asserts the marker | With `rekeyed.zen` deleted by a third party, a device that saw it once neither merges records under the old key nor obeys `erased.zen` under it | `claude-fable-5-2` / `claude-fable-5-2` |
| 6.11 | L6 | Sync skips and reports a file above a bound before reading it | A 2 GB file named like a record is not read; the status names an oversized file | `claude-sonnet-5-6` / `claude-sonnet-5-6` |
| 6.12 | L8 | The add-device screen asks for the PIN or the owner check before showing the pairing code, when a PIN is set | The code is not on screen until the check passes | `claude-sonnet-5-6` / `claude-sonnet-5-6` |
| 6.13 | L11 | The refusal of `ZEN_SYNC` covers a `--profile` build | A profile build with the define refuses to start sync | `claude-sonnet-5-6` / `claude-sonnet-5-6` |
| 6.14 | C2 | The native cookie jar honours Domain, Path and Secure | A cookie is not sent to another host or over plain HTTP | `claude-sonnet-5-6` / `claude-opus-5-6` |
| 6.15 | D8 | `zen:deps:*` uses `--enforce-lockfile` and `--frozen-lockfile` outside CI too | A drifted lockfile fails `task deps` on a laptop | `claude-haiku-5-5` / `claude-sonnet-5-6` |
| 6.16 | D9 | The job trigger accepts a Google-signed OIDC token for a named service account as an alternative to the shared secret | A scheduler job with OIDC and no header triggers; a token for another audience or account is refused | `claude-opus-5-6` / `claude-opus-5-6` |

---

## Stage 7 — consuming the jZen fixes

One Prudent unit per jZen merge, or per batch that merges together. **Every unit of this stage
does all of the following**, beside what its own lines say: move `JZEN_REF` in
`.github/workflows/ci.yml:84` and `audit.yml:21` to the merged commit (1.10 proves it is on
jZen's `main`); update the row in `docs/jzen/README.md`; add the regression test **in Prudent**
that fails on the old pin; write the ADR for the pin move, as earlier moves have one. Suites for
every unit: `task verify:contracts`, `task test:server`, `task zen:test:client`,
`task test:client:mobile`, `task test:local-store`, Local's `flutter test`, `task test:e2e`,
`task test:native`, and CI on all runners. Units of this stage merge one at a time (they all edit
the pin).

### 7.1 Enumeration

- **Findings:** A2. **After:** 6.2. **Branch:** `fix/sec-7-1-enumeration`.
- **Change:** nothing but the stage's common steps.
- **Tests:** an end-to-end case (`task test:e2e`, the real local GoTrue with confirmations on)
  asserting identical answers for the three registration cases and for recovery of a known and
  an unknown address.
- **Reviewers:** `pr-reviewer`. **Build:** `claude-sonnet-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** the end-to-end case fails on the old pin and passes on the new.

### 7.2 Auth links

- **Findings:** A3. **After:** 6.3. **Branch:** `fix/sec-7-2-auth-links`.
- **Change:** `client/lib/auth/auth_deep_links.dart`, `auth_deep_links_native.dart` and
  `client/lib/app_root.dart` adopt the new API (the nonce, the confirmation); the confirmation's
  Polish wording is Prudent's and goes through `l10n-reviewer` and the owner; the mail templates
  in `supabase/templates/` carry whatever the binding needs, and `task verify:mail-templates` is
  updated (the hosted twin and `task deploy:mail-templates` are stage 8's).
- **Tests:** widget tests in `client/test/`: a link for another account while signed in; a link
  without the nonce; the ordinary registration and recovery paths
  (`password_recovery_app_test.dart` already drives recovery).
- **Reviewers:** `pr-reviewer`, `regression-guard`, `l10n-reviewer`; `device-verify` offered.
- **Build:** `claude-opus-5-6`. **Review:** `claude-fable-5-2`.
- **Done when:** the three widget tests pass; `task verify:mail-templates` is green. **Not
  verified by this unit:** the mail link on a real iPhone (seen once before the change,
  ADR-180; the seeing is owed again and the ADR says so).

### 7.3 Rate limits

- **Findings:** A4. **After:** 6.4. **Branch:** `fix/sec-7-3-rate-limits`.
- **Change:** the new counters' configuration in `application.properties`, if they have keys;
  5.2's arithmetic redone against the new ceiling, in the ADR.
- **Tests:** a server test that a second mail address is not limited by the first's attempts
  and that one address is.
- **Reviewers:** `pr-reviewer`. **Build:** `claude-sonnet-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** both assertions hold and fail on the old pin.

### 7.4 Sessions end

- **Findings:** S4, A10. **After:** 6.6. **Branch:** `fix/sec-7-4-session-revocation`.
- **Change:** `PrivacyResource.erase` and `OperatorErasureResource.erase` call the new
  revocation; the comment at `PrivacyResource.java:40-43` that acknowledges the hour is removed;
  3.1's re-read of the `users` row is replaced by jZen's refusal if they are the same check;
  `docs/privacy-policy.md` is read for any sentence the change makes untrue.
- **Tests:** a second session's token is refused immediately after erasure and creates nothing;
  a token copied before sign-out is refused after it.
- **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-opus-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** both tests fail on the old pin and pass on the new; 3.1's race tests are green.

### 7.5 Prudent Local picks up the store and lock fixes

- **Findings:** L2 to L6, L8. **After:** 6.7 to 6.12, in as few pin moves as their merges allow.
  **Branch:** `fix/sec-7-5-local-store-lock`.
- **Change:** `PlStoreLocalizations` and the lock's Polish delegate get any new string
  (owner-approved); `SyncProblem` gets a kind for an oversized file and for a refused linked
  directory if jZen reports them with new `ZenSyncStartCode` values, each worded in `en`, `uk`,
  `pl`; `docs/privacy-policy-local.md` is updated where it describes removing a device.
- **Tests:** Local's widget tests for each new kind; `task test:local-store` unchanged.
- **Reviewers:** `pr-reviewer`, `local-merge-reviewer`, `l10n-reviewer`; `device-verify` offered.
- **Build:** `claude-opus-5-6`. **Review:** `claude-fable-5-2`.
- **Done when:** every new jZen code has a worded kind (a test enumerates the codes, as the
  existing sync-status test does) and the suites are green.

### 7.6 The rest

- **Findings:** A1, D15, L11, C2, D8, D9. **After:** 6.1, 6.5, 6.13 to 6.16.
  **Branch:** `fix/sec-7-6-remaining-jzen`.
- **Change:** 1.1's explicit property stays and its comment names the new default; the privacy
  export streams if 6.5 allows it; after 6.16, `deploy:cloudrun`'s scheduler step
  (`Taskfile.yml:1855-1858`) and `docs/persistent-environment.md` (near line 258) move to OIDC,
  `ZEN_JOBS_TRIGGER_TOKEN` leaves `PRUDENT_SECRETS` and `scripts/secret_bundle.sh check`'s key
  list, and `verify:deploy` fails if the scheduler job still carries the header.
- **Tests:** `scripts/test_secret_bundle.py` and the deploy-task tests for the changed key list.
- **Reviewers:** `pr-reviewer`, `regression-guard`.
- **Build:** `claude-opus-5-6` (the bundle's key list is what `verify:deploy` and
  `verify:secrets` stand on). **Review:** `claude-opus-5-6`.
- **Done when:** the gates pass with the new key list and fail with the old header present.
  **Owner step:** delete the old header from the scheduler job.

---

## Stage 8 — deploy and verify

The owner's, from the main checkout, with `../jZen` at the pin (`task deploy:check-jzen`), after
the units of stages 1 to 5 have merged; repeated after each stage-7 unit that changes the server
or the mail.

1. Set the new `DB_URL` in both bundles (1.3); create `prudent-migrate` and the per-secret
   bindings and add `MIGRATE_SERVICE_ACCOUNT` (5.1); set the hosted Auth values (5.2); turn on
   "Enforce SSL".
2. `task deploy:persistent`.
3. `task verify:deploy`, `task verify:secrets`,
   `scripts/with_env_file.sh deploy/persistent.env task verify:mail-templates:hosted`, and the
   same for `verify:auth-settings:hosted`.
4. Remove the project-level `secretAccessor` binding (5.1); `task verify:deploy` again.
5. By hand, once, with a throwaway account that is erased afterwards: sign in and read the
   three cookies' attributes in the browser; register an existing address and a new one;
   request recovery twice; create a plan with a title above the limit; send a body above the
   limit.
6. `docs/persistent-environment.md` section 3 gets the dated record, with what was **not** seen.
7. A documents-only PR (`docs/sec-8-close-plan`, `claude-sonnet-5-6`, with `docs-and-tickets`)
   moves this file to `docs/implemented-plans/` when every unit is merged or recorded as
   accepted, and updates `CLAUDE.md`'s "Current state".

---

## Stage 9 — waits for something outside this plan

### 9.1 App Links and Universal Links instead of `prudent://`

- **Findings:** A6. **Blocked by:** a domain Prudent owns (jlogicsoftware/prudent#47) and
  signing identities. **Branch:** `fix/sec-9-1-app-links`.
- **Change when unblocked:** `auth.applinks.*` configured so jZen serves
  `/.well-known/assetlinks.json` and `apple-app-site-association` (`WellKnownResource.java`);
  the Android intent filter with `autoVerify`; the associated-domains entitlement on iOS and
  macOS; `AUTH_REDIRECT_URIS` loses the custom scheme; `verify:deploy` asserts both files. 6.3's
  nonce already makes an intercepted hash useless to another install, which is why this waits.
- **ADR:** yes (it supersedes ADR-013's acceptance).
- **Reviewers:** `pr-reviewer`, `device-verify`.
- **Build:** `claude-opus-5-6`. **Review:** `claude-opus-5-6`.
- **Done when:** a recovery link opens the app on an iPhone and an Android device with no
  chooser, and the custom scheme is in no manifest, plist or configuration value.

### 9.2 Hardened runtime on macOS

- **Findings:** C4. **Blocked by:** real signing (unit 12 of
  `docs/implemented-plans/PRUDENT-LOCAL-PLAN.md`). **Branch:** `fix/sec-9-2-hardened-runtime`.
- **Change when unblocked:** `ENABLE_HARDENED_RUNTIME = YES` in both macOS projects' release
  configurations, with only the entitlements the apps use;
  `client/test/macos_entitlements_test.dart` holds it for both runners.
- **Build:** `claude-sonnet-5-6`. **Review:** `claude-sonnet-5-6`.
- **Done when:** the test fails without the setting, and a signed release build starts.

---

## 5. What this plan does not do

- It does not test the deployed service for anything but the hand checks of stage 8.
- It does not add backups, a second instance or a paid database tier: those are ADR-068 and
  ADR-069's recorded limits of a proof of concept, and they end with #47.
- It does not change Prudent Local's threat model (ADR-100): the PIN stays a gate on the screen
  and not a key. Stages 4 and 6 fix where the gate does less than the model says.
- It does not make a finding marked "hypothesis" true by fixing it. 0.3 decides.

---

## Appendix A — what was reproduced

*Empty. Unit 0.3 writes it.*

---

## Appendix B — the evidence for each finding

Paths without a prefix are in Prudent; `jZen:` means under `../jZen`. Short forms:
`zen-identity/…/auth/` is `jZen:server/zen-identity/src/main/java/zen/identity/auth/`; find a
class not under `auth/` with `grep -rl "class <Name>" ../jZen/server`. A card marked **re-read**
was read a second time, by the session that wrote this plan, at the lines given; the others rest
on one reader.

### Server

**S1 — one user can exhaust the instance. Re-read.**
`server/src/main/java/prudent/plan/PlanResource.java:229-235` stores `title`, `payee` and `note`
with no length check (the only check is `isBlank` at line 186); the columns are `TEXT`
(`V20260928090000__prudent_plans.sql:16`). `plan/OccurrenceMapper.java:41` puts the plan's title
on every occurrence message. `plan/OccurrenceResource.java:257-312` returns every occurrence of
every plan with no cap (`LOOKBACK_DAYS = 366`, line 71; `days` up to the maximum).
`jZen:server/zen-transport/…/ProtoJsonMessageBodyWriter.java:54` builds the response as a string
and then a byte array. The service is deployed with `--max-instances=1 --memory=256Mi
--concurrency=200` (`Taskfile.yml:2114-2115`). Scenario: a registered user creates a daily plan
starting a year ago with a 1 MB title, then reads `/api/v1/occurrences/upcoming?days=366`: about
733 occurrences, each carrying the title, held twice. `/overdue` and `/reminders` amplify the
same way. Not executed; the title size needed is an estimate.

**S2 — no length limits, no body limit. Re-read.** Unbounded text:
`account/AccountResource.java:284`; `category/CategoryResource.java:276-278`;
`record/RecordWriter.java:97-112`; `record/TransferResource.java:125-133`;
`record/CorrectionResource.java:125-140`; `plan/PlanResource.java:229-235`;
`goal/GoalResource.java:278`. Capped at 500 already: the envelope note
(`GoalAllocationResource.java:172`), the carry-reset note
(`BudgetCarryOverResetResource.java:120`), the import row note (`ImportWorkflow.java:314`). No
`quarkus.http.limits.*` anywhere, so Quarkus's default (believed 10 MB) applies; error messages
echo input (`Ids.parseInBody`, `PlanResource.java:219`). Scenario: about twenty concurrent
10 MB JSON bodies stay inside the 120-per-minute global bucket and are each parsed whole by
`ProtoJsonMessageBodyReader`.

**S3 — no quotas, unbounded reads.** `plan/OccurrenceResource.java:268-275` and
`plan/ReminderResource.java:171-190` run `ensureWindow` for every plan the user has, in one
transaction; `plan/OccurrenceGenerator.java:135-146` inserts one row per statement; nothing caps
plans. `record/RecordEntity.java:196` and `:488-545` and `AnalyticsResource.java:98`, `:168` load
every matching row as entities; analytics sums in Java. `imports/ImportWorkflow.java:100` caps
open sessions at 10 but nothing caps commits; each writes up to 5 000 records. Scenario A: 1 000
daily plans, then one read does about 733 000 single-row inserts on one of the pool's 10
connections (`application.properties:99`); ten parallel reads pin the pool; switching a plan's
frequency to once and back re-arms it. Scenario B: upload, preview, defaults, commit in a loop
with varied synthetic statements, over 100 000 records a minute.

**S4 — a token outlives sign-out and erasure.** Verification is local JWKS only
(`application.properties:61-73`); the access cookie lives one hour (`SessionService.java:42`);
`IdentityService.logout` (lines 364 to 415) revokes the refresh side only.
`privacy/PrivacyResource.java:97-113` and `privacy/OperatorErasureResource.java:87-106`
anonymise the `users` row but keep it, so `RoleAugmentor.java:80-97` still loads it and
`CurrentUser.java:41-53` still answers. A second device with a live token can create rows under
the erased id; self-erase then fails its address check (the address is anonymised). Whether
jZen's retention job later removes such rows was not read.

**S5 — erasure and concurrent writes. Re-read, and narrowed.** See 3.1's "Facts". The surviving
cases are a row created concurrently in a table whose delete has already run and that nothing
later in the transaction references, and a commit that fails after GoTrue deleted the sign-in
record (then the data remains and the person cannot sign in; the operator route completes it,
because `SignInRecordEraser.java:78-83` treats 404 as done).

**S6 — row detail in the log.** `error/StatementKeyLogFilter.java:23-51` drops only lines naming
`import_fingerprint`. Two concurrent writes of one account number by one user
(`account/AccountResource.java:313-325`) reach the unique index, and Postgres's
`Key (user_id, account_number)=(…)` is logged by `org.hibernate.orm.jdbc.error`.

**S7 — 500 where 400 belongs.** `LocalDate.parse` accepts years Postgres cannot store;
`sum(amount_minor)` beyond a `long` (`record/RecordEntity.java:333-348`, `:547-561`);
`Math.addExact` in `BudgetCalculator` and `FreeMoney`; `AnalyticsResource.java:87-91` with a
year above 999 999 999; an empty POST body gives a null request and a null dereference in most
resources; `plan/OccurrenceResource.java:203`, `:246` dereference a plan a concurrent delete can
remove. All answer the generic `internal_error`.

### Authentication and the HTTP edge

**A1 — cookies without `Secure`. Re-read.** `zen-identity/…/auth/SessionService.java:48`:
`@ConfigProperty(name = "session.cookie.secure", defaultValue = "false")`, used for the access,
refresh and CSRF cookies (lines 52 to 95). No occurrence of `session.cookie.secure` or
`SESSION_COOKIE_SECURE` in Prudent's `server/src/main`, `Taskfile.yml` or `deploy/`. jZen's demo
app sets it (`jZen:apps/zen_demo/zen_demo_server/src/main/resources/application.properties:163-165`);
`jZen:docs/plans/implemented/SECURITY-ARCHITECTURE-REVIEW.md:425` says it is "defaulted `true`".
On `*.run.app` the `.app` TLD is HSTS-preloaded, which hides it; on a custom domain the first
plain-HTTP request carries the 7-day refresh cookie.

**A2 — enumeration. Re-read for the jZen half.** `IdentityService.register` (lines 119 to 159):
the catch that neutralises `email_taken` covers only a GoTrue error. With mail confirmation on,
GoTrue is believed to answer an existing confirmed address with 200 and a fake user; that
payload reaches `userStore.upsertOnLogin` (line 153), outside the try; `UserStore.java:123-166`
finds no row for the fake id, inserts, hits the unique index on the address
(`V20260804113000__identity_email_unique.sql`) and throws `emailConflict()` (lines 198 to 201):
HTTP 409 for an existing address, 202 for a new one. Also: the neutralised branch returns a
session with a null user, so `AuthResource.java:137-141` answers an empty identity, unlike a
real pending registration. Recovery: `IdentityService.restorePassword` (lines 168 to 175) passes
GoTrue's 429 through (line 519), and GoTrue is believed to rate-limit mail only for addresses
that exist, so two calls answer 204/429 for a known address and 204/204 for an unknown one.

**A3 — a link replaces the session.**
`jZen:client/zen_ui_identity/lib/src/state/identity_session_store.dart:55-64`, `:112-142` (at
start the link is consumed before any session probe) and `:206-246` (in a running app the state
becomes whatever identity the link yields); `jZen:client/zen_identity/lib/src/auth_link.dart:94-135`
(the legacy `#access_token=…&refresh_token=…` fragment is still accepted);
`zen-identity/…/auth/AuthResource.java:157-184` (`POST /auth/session`), exempt from CSRF
(`CsrfRules.java:52-59`) with no same-origin requirement (`requiresSameOrigin`, lines 91 to 95,
covers only `/auth/confirm`). Prudent wires every OS-delivered URL to it:
`client/lib/auth/auth_deep_links.dart:31-36`, `auth_deep_links_native.dart:17-28`, and the
Android manifest's browsable `prudent://auth-callback`. Scenario: the attacker sends a link to
their own account's token or unspent hash on Prudent's genuine origin, or as `prudent://`; the
victim's app posts it itself and is switched to the attacker's empty account with no prompt.
It cannot read the victim's data or set the victim's password.

**A4 — rate-limit keying.** `ClientAddress.java:72-90`, `:120-139` (no /64 aggregation);
`RateLimitFilter.java:79-88` (the subject is the address; nothing per account); limits in
`jZen:server/zen-ratelimit/src/main/resources/META-INF/microprofile-config.properties:46-73`;
`%prod` trusts one proxy hop (`application.properties:340-342`); `SupabaseAuthClient.java:46-61`
reaches GoTrue from Cloud Run with only the API key, so GoTrue sees one source for all users.
Each new subject also writes a row to `zen_rate_limit_counters` (kept 48 hours). Hypotheses:
that the service is reachable over IPv6, and the hosted limits.

**A5 — the provider is reachable directly.** `deploy/persistent.env` holds `SUPABASE_URL` and
the publishable `SUPABASE_KEY` (public by design, ADR-085). The local baseline is weak (see
5.2's "Facts"). jZen's "current password required" rule (`IdentityService.setPassword`, lines
298 to 340) is bypassed by a direct `PUT /auth/v1/user` with a live access token unless the
hosted project requires reauthentication.

**A6 — the custom scheme.** `AUTH_REDIRECT_URIS` carries `prudent://auth-callback`
(`application.properties:77-92`); `AuthConfirmResource.java:72-77` puts the hash in that URL;
`CsrfFilter.java:147-156` accepts a POST with no `Origin`; `auth.applinks.*` is not configured.
Another app that registers the scheme receives a recovery hash and has 15 minutes
(`RecoveryGrants.java:34`) to set a new password.

**A7 — hashes in logs.** Links are `GET {site}/auth/confirm?token_hash=…`
(`supabase/templates/confirmation.html`, `recovery.html`); the web return is
`GET /auth/callback?token_hash=…` then `/?token_hash=…` (`AuthCallbackResource.java:37-52`). The
GET does not spend the hash (`AuthConfirmResource.java:16-22`).

**A8, A9 — token settings. Re-read.** `application.properties:64` is
`smallrye.jwt.jwks.cache-time-to-live=10800`, line 65 `smallrye.jwt.jwks.refresh-interval=3600`;
the second is believed to be in minutes. `mp.jwt.verify.audiences` is unset.

**A10 — the role survives.** `privacy/PrudentIdentityAnonymiser.java:46-57` (re-read) and jZen's
`UserRetentionService.java:257` do not touch `role`; `UserStore.upsertOnLogin` re-claims an
address on the next sign-in.

### Prudent Local and the clients

**L1 — "Forgot PIN?". Re-read.** See 4.1's "Facts". Also
`jZen:client/zen_ui_lock/lib/src/state/zen_pin_lock.dart:206-228` (`recoverByErasing`) and
`zen_owner_check.dart:38-45` (Linux and Windows always answer "no owner check"). The device's
own previous directory `<keyId>/<oldDeviceId>/` is still in the local folder, so no other device
is needed for the data to return.

**L2 — the wall clock. Re-read.**
`jZen:client/zen_ui_lock/lib/src/widgets/zen_lock_gate.dart:87-93`: the gate locks only when
`DateTime.now().difference(hiddenAt) >= relockAfter`. `zen_pin_lock.dart:105`, `:125`, `:265`:
the lockout deadline is compared with `DateTime.now().millisecondsSinceEpoch`.

**L3 — `resetOnError`. Re-read for the jZen side.**
`jZen:client/zen_ui_lock/lib/src/state/zen_lock_storage.dart:36-43` sets no Android options;
`jZen:client/zen_store_key/lib/src/zen_device_store_key.dart:97-105` sets `resetOnError: false`
and explains why. The plugin's default is `true`
(`flutter_secure_storage` 10.3.4, `lib/options/android_options.dart:80`); on any exception it
deletes all entries of the shared preferences file (`FlutterSecureStoragePlugin.java:238-247`),
which both instances share (`:86-100`).

**L4 — symlinks.**
`jZen:client/zen_store_shared_folder/lib/src/zen_directory_access.dart:36-58` (`list` opens the
directory through a link; `followLinks: false` covers entries only), `:70-85` (write into
`target.parent`), `:87-102` (recursive delete);
`zen_shared_folder_sync.dart`, `_cleanAfterErasure` and `_send`.

**L5 — a replaced key is not latched.** `zen_shared_folder_sync.dart`: `_syncOnce` re-reads
`<oldKeyId>/rekeyed.zen` on each pass; `_keyWasReplaced`; `_fetch` obeys any `erased.zen` that
opens with the key. jZen ADR-085 tells the person to stop sharing the folder with the removed
device.

**L6 — no size bound.** `zen_shared_folder_sync.dart`, `_fetch`: `await _access.read(path)` for
any `<64hex>.zen`; `zen_directory_access.dart:60-67` uses `readAsBytes`.

**L7 — the sync key's Keychain class.** See 4.2's "Facts".

**L8 — the pairing code.**
`jZen:client/zen_ui_store/lib/src/screens/zen_add_device_screen.dart` (`_show`);
`zen_pairing.dart` (the code is the key).

**L9 — device transfer.**
`local/prudent_local_client/android/app/src/main/AndroidManifest.xml:6-7`; the gate at
`scripts/verify_local_release.py:124-133`.

**L10 — reminders on Android.** `flutter_local_notifications` keeps scheduled notifications in
plain app preferences; Local's Android manifest declares none of the plugin's receivers.

**L11 — the gate's scope.** `scripts/verify_local_release.py` reads `.github/workflows/*.yml`
only; jZen's `ZenSyncPlan` refuses on `dart.vm.product`, which a `--profile` build does not set.

**C1 — the server-connected Android app. Re-read.**
`client/android/app/build.gradle.kts:44-48`: release uses `signingConfigs.getByName("debug")`.
`client/android/app/src/main/AndroidManifest.xml` has no `allowBackup`.

**C2 — cookie scope.** `jZen:client/zen_transport/lib/src/http/session_client_io.dart:139-141`.

**C3 — clipboard.** `packages/prudent_ui/lib/privacy/privacy_screen.dart:40`.

**C4 — hardened runtime.** No `ENABLE_HARDENED_RUNTIME` in `client/macos` or
`local/prudent_local_client/macos`.

### Deploy, CI and supply chain

**D1 — IAM. Re-read.** See 5.1's "Facts". Scenario: code execution in the serving container, or
a request forgery reaching the metadata server, yields the service account's token, which may
read `PRUDENT_SECRETS_MIGRATE`: the DDL role that owns the tables and bypasses row-level
security.

**D2 — TLS. Re-read.** `scripts/ensure_runtime_login.sh:42` builds
`postgresql://user@host:port/db` with no `sslmode`, and sends
`ALTER ROLE zen_runtime WITH LOGIN PASSWORD …` over it (line 49); `Taskfile.yml:1719`, `:1725`
prescribe `jdbc:postgresql://<pooler db_host>:5432/postgres`; `application.properties:109`,
`:145` pass `${DB_URL}` through. No `sslmode` anywhere in either repository. Both clients
default to `prefer`.

**D3 — the env file. Re-read.** `scripts/with_env_file.sh:38-63` exports any upper-case name
not already set, refusing only names that look like secrets. Honoured downstream:
`PSQL_IMAGE` and `PSQL_DOCKER_ARGS` (`ensure_runtime_login.sh:46-47`; the container receives
both database passwords), `JZEN_DIR` (`secret_bundle.sh:95`), `SUPABASE_API_URL`
(`hosted_mail_templates.py:209`; it receives the operator's token), and `DOCKER_HOST`,
`PYTHONPATH`, `CLOUDSDK_*`, `ALLOW_SCHEMA_ROLLBACK`, `WEB_API_URL_ALLOW_OTHER`.

**D4 — image pins. Re-read.** `ensure_runtime_login.sh:47`: `postgres:17-alpine` by tag. The
runtime base image is digest-pinned (`server/src/main/docker/Dockerfile.native-micro:16`);
nothing sets `quarkus.native.builder-image`.

**D5 — wrappers. Re-read.** No `distributionSha256Sum` in the three wrapper property files.

**D6 — repository settings.** Read through `gh api`: `default_workflow_permissions: write`,
`can_approve_pull_request_reviews: true`, `allowed_actions: all`,
`sha_pinning_required: false`; `main` has required checks and `enforce_admins`, no required
reviews; no `CODEOWNERS`, no dependabot configuration.

**D7 — the pin's ancestry.** `ci.yml:84`, `audit.yml:21`; `scripts/verify_jzen_pin.py` checks
the format and that the checkout's HEAD equals the pin, not that the pin is on `main`.

**D8 — Dart audit.** `Taskfile.yml:1037-1071`: `task audit` covers Maven and pnpm only;
`jZen:Taskfile.app.yml:371` runs `flutter pub get` without `--enforce-lockfile`, and `:390`
freezes pnpm only when `CI` is set.

**D9 — the trigger token.** `Taskfile.yml:1855-1858`; `docs/persistent-environment.md:258`,
`:267`.

**D10 — rotation.** Bundles are mounted at `latest` with `min-instances=0`
(`Taskfile.yml:2014`, `:2114`); `docs/persistent-environment.md:257`.

**D11 — provenance.** `deploy:cloudrun` refuses a dirty tree, not an unpushed or non-`main`
commit.

**D12 — legacy keys.** `docs/persistent-environment.md:149-152`.

**D13 — capacity.** `Taskfile.yml:2114-2115`.

**D14 — `protoc`.** `arduino/setup-protoc` with `version: "29.x"` in `ci.yml`.

**D15 — the JSON writer.** `jZen:server/zen-transport/…/ProtoJsonMessageBodyWriter.java:54`.

---

## Appendix C — what the review found sound

Nobody needs to re-check these; a unit that changes one of them must keep it true.

- **Object-level access:** every finder a route uses includes the caller's id; ids in bodies
  (account, category, goal, transfer accounts, import destination, budget and reset category)
  are resolved with the caller's id and re-checked at import commit. `CurrentUser.id()` reads
  only the security principal; no route takes a user id from the caller except the admin
  erasure.
- **No mass assignment:** no request message carries an id, a user id, a timestamp, a
  fingerprint, a plan link or a state.
- **No injection:** every value is bound; search is a Java substring match; no `order by` from
  input.
- **Roles** come from `users.role` on every request (`RoleAugmentor`, `UserRoleLoader`), never
  from a token claim; no self-service route writes it.
- **The Data API is closed:** all 13 Prudent tables enable row-level security with a policy only
  for `zen_runtime`; jZen revokes everything from `anon` and `authenticated`, and
  `MigrateOnlyRunner` fails the deploy if a grant returns. The runtime role is `NOLOGIN` in
  migrations, owns nothing and cannot reach `auth`.
- **Token checks:** ES256 pinned, issuer and expiry checked, the token read from the cookie only.
- **CSRF:** double-submit compared in constant time on every non-safe `/api/` method of an
  authenticated caller; cookies are host-only, `SameSite=Lax`, the token cookies `HttpOnly`.
- **Redirects:** an exact-match allowlist, checked twice; no link is built from the request's
  host.
- **Headers:** CSP with `script-src 'self' 'wasm-unsafe-eval'`, `frame-ancestors 'none'`,
  `nosniff`, HSTS over https, `no-store` on authenticated responses and on the export.
- **CORS:** explicit origins; boot refuses credentials with a wildcard.
- **The native image** has no OpenAPI, Swagger, metrics or dev UI.
- **The job trigger:** constant-time compare, closed when unset.
- **Secrets in the deploy path:** never on a command line or in a file; no `set -x`,
  `curl | sh` or disabled TLS verification; `public_config.sh` validates every public value.
- **Import:** session ownership and a row lock on every sub-route; commit serialised and
  idempotent; refusals carry rule codes and row numbers only; the parser is linear.
- **Goal arithmetic under concurrency:** no path found to push an envelope below zero or to
  allocate above free money.
- **Workflows:** `pull_request`, `push` to `main`, `schedule`, `workflow_dispatch` only;
  top-level `permissions: contents: read`; every action pinned by SHA; no repository secret used.
- **The repository:** no tracked secret file, none ever added in history (by file name);
  `deploy/persistent.env` holds twelve public values.
- **Web client:** tokens only in `HttpOnly` cookies; no inline or third-party script; no HTML
  rendering of user text.
- **Native clients:** only the refresh token is persisted, in the OS keystore; nothing sensitive
  in `shared_preferences` or logs.
- **Prudent Local at rest and in the folder:** AES-256-GCM per file with authenticated names;
  file names in the folder hidden behind HMAC; names read from the folder accepted only by
  strict patterns; the PIN hash is PBKDF2-HMAC-SHA256 with 100 000 rounds and a persisted
  failure counter; `FLAG_SECURE` set; iOS Data Protection `complete` set before every open;
  move-in and statement files size-capped before reading.
- **Admin panel:** cookie session only, no HTML sink, the role enforced by the server.

---

## Appendix D — written from memory, not checked

A session that relies on one of these checks it first and corrects this file if it is wrong.

1. **Supabase Auth configuration key names** (0.4, 5.2). The plan names the settings by what
   they do; the Management API's exact keys were not read. 0.4 records the real names.
2. **GoTrue's behaviour** behind A2 and A4: the fake-user answer for an existing address, mail
   rate limits applying only to existing addresses, per-source limits. 0.3 tests A2.
3. **The unit of `smallrye.jwt.jwks.refresh-interval`** and whether `cache-time-to-live` is a
   property (A8). 0.3 reads the documentation.
4. **Quarkus's default body limit** of 10 MB (S2) and that the `Filters` observer runs ahead of
   the REST layer in the native image (2.2). 0.3 records the first; 2.2 proves the second.
5. **Android's backup and transfer rules** for target SDK 31 and later (L9, 1.8).
6. **Cloud Run** passing the client's IPv6 address in `X-Forwarded-For` and being reachable
   over IPv6 (A4). 0.4 answer 5.
7. **That a fork-only commit can be fetched by SHA** from the parent repository (D7). 0.3 tries.
8. **`Directory.list` following a link at its own path** (L4). 0.3 tries.
9. **Line numbers** not marked re-read in Appendix B come from one reader each.
