# The persistent environment — a proof of concept, and what is different about it

**Status (2026-10-27): created on `*.run.app`, signed in from a browser and from a native iPhone build.** The owner's decisions are
recorded in ADR-068; what the first provisioning and sign-in found is ADR-069. This document is what
to do with them and what to watch for; where it still reads as a plan, section 9 says what has since
been done. It keeps **what is proven, what is only documented by
the provider, and what nobody has tried** apart.

Its deploy values (project, region, service name, registry repository, runtime account, origin, the
Supabase URL and publishable key, the native return address, the mail relay's host, port and sender) are
committed in `deploy/persistent.env` and read by `task deploy:persistent` (ADR-131); **no credential is, now
or ever**: the nine secrets live in Secret Manager, as the keys of two secrets (`PRUDENT_SECRETS` for the service, `PRUDENT_SECRETS_MIGRATE` for the migration job; ADR-154, ADR-172), and the loader refuses a secret-looking name or an
`sb_secret_` value. Where this document below says `PROJECT`, `REGION` or `SERVICE_NAME` it is writing a
placeholder for a runbook step, and the real values are in that file. A throwaway environment still
takes its values from the shell (ADR-021).

The deploy path is not repeated here. `task deploy:cloudrun --summary` is the runbook (steps 1a-4)
and ADR-065, ADR-066 and ADR-067 record what three real, disposable runs taught. This document
covers only the **deltas**: and where it and the runbook disagree, the runbook is right.

## 1. What this environment is

A **proof of concept the owner uses from a phone's browser**. It holds test data. That is the
condition that makes the decisions in ADR-068 acceptable, and it is stated here so nobody has to
rediscover it:

> **Do not enter real finances.** The database has no automatic backup, the project can pause, and one
> deletion loses everything (section 4). Before real money goes in, the backup mechanism (#47) has to
> exist and a restore has to have been done once.

| | Decision (ADR-068) | What it costs |
|---|---|---|
| Supabase plan | **Free**; no backups, risk accepted | Section 4; a dump by hand before a migration, section 6 |
| Region | One European region near the owner, the same continent for GCP and Supabase, chosen once | In `deploy/persistent.env` (ADR-131); changing it later changes the origin (section 5) |
| Owners | **One** Owner; no second Owner, no lien required | A lost or locked account is a lost environment |
| Address | A subdomain of a domain the owner already holds (DNS at Cloudflare) is **tried**; the deterministic `*.run.app` host is the fallback | Section 5 |
| Project id | The bare name is almost certainly taken; the id carries an owner-specific suffix | The id is permanent; it is in `deploy/persistent.env` (ADR-131) |
| Sign-in mail | Custom SMTP through the mail relay, since 2026-12-07 | Section 3; the relay rewrites the links (ADR-176); password recovery finishes from an iPhone (ADR-180) |
| Recovery copies | None, except a dump taken before a migration, while it exists | Section 6 |
| Native iPhone build | Built and installed by hand (ADR-078, `docs/native-iphone-build.md`) | Re-signing and a redeploy that needs a new build, section 10 |

## 2. Systems, and who holds each

One person holds everything, which is the POC's choice rather than a recommendation.

| System | What is held there | Held by |
|---|---|---|
| The Google account that owns the GCP project | Everything in GCP; `roles/owner` | The owner |
| The billing account | The bill; a closed or unpaid account suspends Cloud Run | The owner's organisation's account, chosen at creation |
| The Supabase organisation | The database, GoTrue (sign-in), the project's keys | The owner; the sign-in mail goes through the mail relay since 2026-12-07 (section 3), not Supabase's default sender |
| The Supabase personal access token | Management-API calls (pooler `db_host`, project deletion) | Whoever provisions: minted per session, revoked afterwards, never stored in Secret Manager or Git |
| The mail relay account (Brevo, ADR-176) | The SMTP login or logins that Supabase and the service use, the delivery log, the block list. The sending subdomain and its daily quota are shared with another product of the owner's | The owner |
| The DNS of the sending subdomain | The relay's SPF and DKIM records and the DMARC record (section 3). There is no record for the service itself: the domain plan of section 5 was not tried (ADR-069) | The owner |
| GitHub | This repository and its CI. A deploy also needs jZen at the pinned revision (section 8) | The owner |
| The owner's Apple ID, and the signing certificate in the Mac's login keychain | What signs the iPhone build (`docs/native-iphone-build.md`); neither is in Git | The owner |
| The deployer's machine | `gcloud` login (only while an operator task runs, below), Docker, the working copy | Whoever deploys; nothing is kept only there, except the signing certificate's private key (the row above) |

On 2026-12-25 the owner stated that the Google, Supabase, Brevo and GitHub accounts each have a second factor and stored
recovery codes. That is their statement; nothing here checks it, and where the codes are kept is not recorded. The Apple ID
and the account that holds the sending subdomain's DNS were not asked about; where that DNS is hosted is not recorded.

**If a second Owner is ever added:** the project has no Google organisation, so granting
`roles/owner` to another consumer account with `gcloud projects add-iam-policy-binding` may be
refused or require an emailed invitation; that was not tried. Try it on a disposable project before
relying on it.

**A reduced-privilege deploy account** (not needed while the owner deploys as Owner — and these roles
are *derived by reading what the tasks call, not proven*): Cloud Run Admin, Service Account User on
the runtime service account, Artifact Registry Writer, Cloud Scheduler Admin, Service Usage Admin for
the one-time API enablement, Secret Manager Admin for the one-time creation and for `secret_bundle.sh set`
(which adds a version and destroys the older ones), **Secret Accessor on the two secrets the tasks read,
`PRUDENT_SECRETS` and `PRUDENT_SECRETS_MIGRATE`** (`deploy:cloudrun` reads them for its preflight and the runtime login; ADR-154, ADR-172), a role
that lists secrets and their versions (`verify:secrets`, names and states only), a role that reads a Cloud
Run service (`verify:deploy` describes it to check its public values), and a role with
`resourcemanager.projects.get` (the pre-build check runs `gcloud projects describe`). To find out
which is wrong, re-run `task deploy:cloudrun` under that account.

The **runtime** service account holds `roles/secretmanager.secretAccessor` and nothing else (runbook
step 1f). It is granted on the project, so it can read every secret in it; that is acceptable only
because the project holds nothing but this application's secrets. Keep it that way.

### Operator logins last as long as the task (#389)

No login that reaches this environment stays on the deployer's machine between tasks. Coding agents run
shell commands there under the same user, so a stored login is one they could use. Local development
needs none: it runs against the local Supabase stack. Every command in this document that reaches Google
Cloud or the Supabase project is run inside such a window, by the owner.

**Google Cloud.** Sign in before the task, revoke when it is finished, a failed one included:

```sh
gcloud auth login
# the task, then its checks: task deploy:persistent, task verify:secrets, a secret_bundle.sh set, ...
gcloud auth revoke <ACCOUNT>
```

`gcloud auth list` shows the accounts. Name the one: `--all` also signs out accounts that other projects
use, and revoking an account signs it out for every project on this machine. If application default
credentials were ever created here, `gcloud auth application-default revoke` removes them too.

**Supabase.** Do not keep a `supabase login`; run `supabase logout` if one was made. A task that needs the
Management API takes a personal access token minted for that session, typed so that it stays out of the
shell history:

```sh
read -rs SUPABASE_ACCESS_TOKEN && export SUPABASE_ACCESS_TOKEN
# the task, then:
unset SUPABASE_ACCESS_TOKEN
```

Then revoke the token in the dashboard (Account, Access Tokens).

**GitHub** keeps its `gh` login: CI reads no secret but `GITHUB_TOKEN`, the repository holds no Actions
secrets (checked 2026-12-25), and no workflow deploys. Adding a production secret to CI would change that.

This is a habit, not a boundary. While the window is open, anything running as this user can use the login,
and the secret guard stops printing a secret, not deploying with one.

## 3. Secrets and sign-in

Nine secrets and nine public values. **The nine secrets are the keys of TWO Secret Manager secrets, split by who reads them (ADR-154, ADR-172)**:
Java properties files that the deploy mounts at `/work/config/application.properties`, which Quarkus reads on its own.

| Secret | Mounted on | Keys |
|---|---|---|
| `PRUDENT_SECRETS` | the service | `DB_URL`, `APP_DB_USERNAME`, `APP_DB_PASSWORD`, `ZEN_JOBS_TRIGGER_TOKEN`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SUPABASE_SECRET_KEY` |
| `PRUDENT_SECRETS_MIGRATE` | the migration job | `DB_URL`, `DB_USERNAME`, `DB_PASSWORD` |

`DB_USERNAME` and `DB_PASSWORD` are the DDL role's, which bypasses row-level security; the service connects as `zen_runtime` (`APP_DB_*`) and has no use for them, so
its file does not hold them (#156). The job's file holds none of the service's keys, above all not `APP_DB_*` (with them the job's datasource would open as the role
that cannot do DDL). `DB_URL` is in both and `scripts/secret_bundle.sh check` fails if the two differ. The job still needs a value for `SMTP_USERNAME` and `SMTP_PASSWORD`
to pass configuration validation (ADR-073): it is given `scripts/secret_bundle.sh placeholder`, which is no credential, as a plain variable. Secret Manager bills per
active secret *version*, so nine secrets were nine billed versions and two files are two (it was 88% of the shared billing account's November 2026 cost; the second
file costs about PLN 0.2 a month). How each key is set is runbook step 2, and `deploy:cloudrun` reads both files before it builds anything and fails naming any key it lacks or any key in the wrong file.
**The persistent environment was moved to the two secrets on 2026-12-07** (ADR-173; the record of the sequence is below). Where anything below says
"a new secret version", it means a new value of that key in the bundle that holds it. The nine public values are `SUPABASE_KEY` (below), the five
(`SUPABASE_URL`, `SITE_URL`, `CORS_ORIGINS`, `AUTH_REDIRECT_URI`, `AUTH_REDIRECT_URIS`) and the three mail values (`SMTP_HOST`,
`SMTP_PORT`, `SMTP_FROM`, ADR-073). None is in Secret Manager (#166, ADR-070, ADR-085). They are plain environment variables on the
migration job and the service. `SITE_URL`, `CORS_ORIGINS` and `AUTH_REDIRECT_URI` are derived from `WEB_API_URL`, so they cannot
disagree with the origin the bundle calls; the rest come from `deploy/persistent.env` (for a throwaway environment, from the
shell). What follows is only what the runbook does not say.

**`SUPABASE_KEY` is the publishable key and `SUPABASE_SECRET_KEY` a secret key (ADR-075)**, Supabase's current API keys
(Project Settings → API keys), never the legacy anon/service_role JWTs. A serving process refuses to start unless `SUPABASE_KEY` begins
`sb_publishable_` and `SUPABASE_SECRET_KEY` begins `sb_secret_`. This environment has both: the publishable key is in
`deploy/persistent.env` (ADR-131), and `SUPABASE_SECRET_KEY` is a key of `PRUDENT_SECRETS`, with which the deployed service deleted
a sign-in record on 2026-12-07 (ADR-173).

**Open action: the legacy JWT keys.** ADR-085 records that this environment's old `SUPABASE_KEY` secret held a key of the wrong
kind. Which kind is not recorded, but the runbook of that day asked for the service-role JWT. That secret is deleted (ADR-173),
which does not retire the key; disabling the legacy JWT keys in the Supabase dashboard does (both of them). Nothing records that
this was done, and on 2026-12-25 the owner had not checked.

`SUPABASE_SECRET_KEY` is a key of the service's file only (the job deletes no sign-in record), and
`verify:deploy` fails when the service or the migration job holds it, or any other of the nine, as a variable (the job's `SMTP_USERNAME` and
`SMTP_PASSWORD` excepted, which must be the placeholder), whether a plain value or a Secret Manager
reference, or when the service does not mount `PRUDENT_SECRETS` and only that, or the job `PRUDENT_SECRETS_MIGRATE` and only that, as `/work/config/application.properties`.

**Moving this environment from nine secrets to the two bundles (once; ADR-154, ADR-171, ADR-172, #343, #156). DONE 2026-12-07 (ADR-173).**
**Do not run it again on this environment:** the nine are gone. It is kept as the record, and for another environment made before the change. It is
run by the person who owns the project, never by a session, because it deploys to and deletes from a real project. Run it from the main checkout on a clean `main` (`task` does not load from a
worktree, ADR-065), with `gcloud` signed in as an account that may administer secrets. Stop on the first
failure; every step before (e) is reversible, and (e) is not.

```sh
for v in GCP_PROJECT GCP_REGION SERVICE_NAME; do export "$v=$(sed -n "s/^$v=//p" deploy/persistent.env)"; done

# (a) What is there now. Expect the nine per-key secrets and neither PRUDENT_SECRETS nor PRUDENT_SECRETS_MIGRATE. Record the output.
gcloud secrets list --project="$GCP_PROJECT"

# (b) Build the two secrets from the nine. Reads them, deletes nothing, refuses if either exists. Each takes the
#     keys of its own list (secret_bundle.sh keys service|migrate), so DB_URL is read into both and the DDL
#     pair into the job's only. A source value that ends in a newline is refused by name: recreate that secret with `printf '%s'`.
sh scripts/secret_bundle.sh bundle service
sh scripts/secret_bundle.sh bundle migrate
sh scripts/secret_bundle.sh check       # want: both bundles hold their keys and none of the other's, DB_URL the same; a gap names the key, never a value

# (b2) Once, and only on the JOB: unbind the mail login. The job now takes SMTP_USERNAME and SMTP_PASSWORD
#     as plain placeholders, and Cloud Run refuses to retype a variable from secret to literal in one call
#     ("Cannot update environment variable [SMTP_USERNAME] to string literal because it has already been set
#     with a different type"). The service needs nothing: the deploy sets none of the nine as a variable on it.
#     Seen here on 2026-12-07: the first deploy of the move failed on this, after the image was pushed and
#     pinned and before the migration ran; this command then succeeded.
gcloud run jobs update "$SERVICE_NAME-migrate" --region="$GCP_REGION" --project="$GCP_PROJECT" \
  --remove-secrets=SMTP_USERNAME,SMTP_PASSWORD

# (c) ONE deploy: the migration job (the canary for the mount), the runtime login, the service, then
#     verify:deploy. --set-secrets replaces the whole list in one call, so there is no revision without
#     credentials. ~11 minutes (the native build).
task deploy:persistent

# (d) Before deleting anything, prove it as the deploy cannot. verify:deploy has already failed the run if
#     the service or the job holds a secret as a variable (the job's mail placeholder excepted) or does not mount its own bundle; these show it, and
#     the last four are what the issue's acceptance list names and no task makes for you:
gcloud run services describe "$SERVICE_NAME" --project="$GCP_PROJECT" --region="$GCP_REGION" | grep -E 'secretName|secretKeyRef'
gcloud run jobs describe "$SERVICE_NAME-migrate" --project="$GCP_PROJECT" --region="$GCP_REGION" | grep -E 'secretName|secretKeyRef'
#     want `secretName: PRUDENT_SECRETS` from the first, `secretName: PRUDENT_SECRETS_MIGRATE` from the second and NO secretKeyRef from either;
#     the SERVICE holds no DDL credential, in its environment or its file (the issue's last acceptance item; the first command's output must show no DB_USERNAME or DB_PASSWORD,
#     and `sh scripts/secret_bundle.sh check` has already refused them in PRUDENT_SECRETS);
#     /api/v1/health/ready answers 200 on the service's origin;
#     an admin call that uses SUPABASE_SECRET_KEY succeeds (the operator erasure of a throwaway user, ADR-074);
#     the next scheduler tick returns 2xx:  gcloud scheduler jobs run prudent-jobs-tick --location="$GCP_REGION" --project="$GCP_PROJECT"

# (d2) While the originals still exist: every value of both files against the secret it came from. Prints names only.
#     The owner's step, not an agent's: it reads every value (.claude/hooks/secret_guard.py).
for p in $(for b in service migrate; do for k in $(sh scripts/secret_bundle.sh keys $b); do echo "$b:$k"; done; done); do
  b=${p%%:*}; k=${p#*:}
  old=$(gcloud secrets versions access latest --secret="$k" --project="$GCP_PROJECT") && new=$(sh scripts/secret_bundle.sh get "$b" "$k") || { echo "FAIL  $b $k"; continue; }
  [ "$old" = "$new" ] && echo "same  $b $k" || echo "DIFF  $b $k"
done; unset old new      # want: ten lines, all `same`

# (e) IRREVERSIBLE, and only after (d) is green and (d2) says `same` throughout. No task does it. A revision from before (c) still binds
#     the nine, so after this a rollback onto one fails at boot: roll forward.
for s in DB_URL DB_USERNAME DB_PASSWORD APP_DB_USERNAME APP_DB_PASSWORD \
         ZEN_JOBS_TRIGGER_TOKEN SMTP_USERNAME SMTP_PASSWORD SUPABASE_SECRET_KEY; do
  gcloud secrets delete "$s" --project="$GCP_PROJECT" --quiet
done

# (f) The first acceptance criterion, as a command: exactly PRUDENT_SECRETS and PRUDENT_SECRETS_MIGRATE, one active version each.
task verify:secrets
```

If (c) fails, nothing is lost: the migration job runs first, so a mount that does not work stops the deploy
before the service is touched, and the running revision still serves on the nine secrets, which are still
there. If the job cannot find `DB_*`, the file is not where Quarkus reads it, which is the one thing the
offline tests cannot show (ADR-154, "Not proven"). The invoice criterion (about seven fewer version-months)
can be read only from a later bill (jZenDev/jZen#320).

**What happened on 2026-12-07 (ADR-173).** At `5a9d123`. Two attempts stopped before the one that passed: stale generated localizations in
`build:web` (since fixed in the task), and the job's mail login (b2). `verify:deploy` was then green; the scheduler tick answered 200; the
`SUPABASE_SECRET_KEY` check was made with the in-app "Delete my data" of a throwaway user created in the dashboard, not the operator erasure;
(d2) said `same` ten times; the nine were deleted and `verify:secrets` passed. No message was sent, so the relay login was unproven then (proven since, ADR-187).

**What happened on 2026-12-08 (ADR-179).** At `bfdd068`. The deploy succeeded and `verify:deploy` was red on one thing: the service and the
migration job each held a second, unmounted volume of their own bundle, which gcloud keeps on a redeploy. The next deploy, with
`--clear-volume-mounts`, should leave one.

**What happened on 2026-12-09 (ADR-187).** At `cee5226`, from a fresh pair of clones. `verify:deploy` was green, with one volume on the service
and one on the job.

**What happened on 2026-12-26.** At `685ba8e` with jZen `9aa2fba`, run by the owner with `task deploy:persistent` from fresh clones, finished
at about 17:09 UTC. `verify:deploy` ended "Deployment verified" with every check ok, health in JSON and protobuf, database readiness, the
`/auth/confirm` landing page, the scheduler job, the plain values and each secret bundle mounted alone among them. The deploy cleanup finished
with no failures (registry 33 versions to 30). The first deploy with the `Prudent` sender name and its startup check (ADR-193; the new
revision started) and with dialogs and pages closing on sign-out and at the password-reset gate (#414, #415). **Not verified:** the sender
name on a real mail; #414 and #415 on a device or a browser. The `gcloud` login was revoked afterwards.

Every rotation below is `printf '%s' "$VALUE" | GCP_PROJECT=PROJECT sh scripts/secret_bundle.sh set service|migrate KEY` (jZen's script, on the bundle named; jZen's
`zen:secrets:set` cannot write the job's, because the `zen:` include fixes `ZEN_SECRETS_NAME` to `PRUDENT_SECRETS`), then a deploy: the file is read when an instance starts, so a new value reaches the running
service at the next deploy or instance start and not before. **`set` adds the new version and then destroys every older one**, because a
version left enabled keeps billing; a destroyed version cannot be read again, so a value you may want back is kept outside Secret Manager
first. A value with a newline or a `${` in it is refused by key name.

| Key | Rotation | Status |
|---|---|---|
| `DB_PASSWORD` (migrate) | Reset in Supabase, **then** `set migrate`, then a deploy | Never exercised |
| `APP_DB_PASSWORD` (service) | `set service` plus `task deploy:cloudrun`; the deploy applies it to the role (ADR-066) | Proven on a throwaway Postgres, **not** against a live service |
| `ZEN_JOBS_TRIGGER_TOKEN` (service) | `set service`, deploy, **then** update the scheduler header: `gcloud scheduler jobs update http prudent-jobs-tick --update-headers="X-Zen-Job-Token=$(GCP_PROJECT=PROJECT sh scripts/secret_bundle.sh get service ZEN_JOBS_TRIGGER_TOKEN)"` | Flag exists in gcloud 587; never run. The owner's step, not an agent's: the command reads the token |
| `SMTP_USERNAME`, `SMTP_PASSWORD` (service) | `set service`, then a deploy; the relay's own console issues the new login first | Never exercised |
| `SUPABASE_KEY` | Not a secret since ADR-085: a plain variable, public by design. Changing it is a new value in `deploy/persistent.env` (for a throwaway environment, in the shell) and a deploy | Unknown |
| `SUPABASE_SECRET_KEY` (service) | A new secret key in the dashboard (Project Settings → API keys → Secret keys), `set service`, a deploy, **then** delete the old key there | Never exercised |
| `DB_URL` (both), `DB_USERNAME` (migrate), `APP_DB_USERNAME` (service) | Derived from `REF` and the pooler host; recreate rather than rotate. `DB_URL` is set in **both** bundles, and `check` fails if they differ | — |

**The Secret Manager copy of the database password is the only copy**, unless the owner keeps one.
For a POC Supabase can reset it, so losing it costs a reset, not the data.

**Known hygiene gaps, reported not fixed:** `gcloud scheduler jobs describe` shows the header, token included (an agent is refused
it unless `--format` names another field, `.claude/hooks/secret_guard.py`). The scheduler header carries the trigger token on the
`gcloud` command line (ADR-065), and so does `supabase projects create --db-password`; both are
visible in the process list while they run. On a personal machine that is small. (The running service used to be handed the DDL role's `DB_USERNAME` and `DB_PASSWORD`; since ADR-172 its file does not hold them, `verify:deploy` fails if it
does, and since 2026-12-07 the deployed service runs without them.)

**Sign-in.** Registering is how a user gets in, and Supabase sends the confirmation mail. Its
default sender delivers **only to members of the Supabase organisation, 2 messages an hour**, and is
not meant for production (Supabase's documentation); this project used it until 2026-12-07 and now
uses custom SMTP (below). Before registering, set the **Site URL** and the **Redirect URLs** to
`SITE_URL`, `AUTH_REDIRECT_URI` and `AUTH_REDIRECT_URIS`, in the dashboard or with `PATCH` on the
project's `config/auth` Management API endpoint (`site_url` and a comma-separated `uri_allow_list`):
a missing entry fails silently (GoTrue falls back to the Site URL and the mail opens the wrong
application). Done this way on 2026-10-22; the owner then registered from a phone, received the
mail and confirmed the link from a desktop (ADR-069). The native return address
`prudent://auth-callback` is in the list and **was followed on 2026-10-27** from a native iPhone
build: the link opened in the browser, which offered to open Prudent, and the app signed the new
user in at once (ADR-078, `docs/native-iphone-build.md`).

**The sender (ADR-079, ADR-176, #186).** The default sender and template produced a mail that was almost empty and looked like phishing. Since
2026-12-07 the project sends through a relay, and it has to: a Free project on the default sender can no longer change its templates (since
3 June 2026, <https://supabase.com/changelog/46599-changes-to-email-template-customisation-on-free-tier>). To repeat it:

1. At the relay, authenticate a sending subdomain you control: add the SPF and DKIM records the relay gives and a DMARC record starting at
   `p=none`. A subdomain keeps the root domain's mail records untouched.
2. In the Supabase dashboard, under Authentication, enable custom SMTP: the relay's host and submission port (`SMTP_HOST`, `SMTP_PORT`), its SMTP
   login and key, the sender address (`SMTP_FROM`) and the sender name `Prudent`. Check the e-mail rate limit set there. The login and key are typed
   into Supabase only; nothing in this repository holds them.
3. Apply the templates (below).

**Re-running what step 2 set (ADR-181).** With `SUPABASE_ACCESS_TOKEN` and `SUPABASE_PROJECT_REF` exported in the shell:

```sh
sh scripts/with_env_file.sh deploy/persistent.env task verify:mail-templates:hosted
```

Besides the templates, it fails, naming the field and not its value, when the project holds no custom SMTP host, login name or
sender address, when the sender name is not `Prudent`, or when its host, port or address is not the one the service is deployed with (two relays instead of one). It never reads the password,
and it cannot say whether the relay accepts the login or delivers: only a message can.

The service's relay is `SMTP_HOST`, `SMTP_PORT` and `SMTP_FROM`. The task itself reads no file, because it serves any environment; the loader hands it the three from `deploy/persistent.env`, and
`WEB_API_URL`, which the project's Site URL must then equal. **Without any one of the three the task fails and names the variable** (ADR-182), before it asks the project anything. A variable already
set in the shell wins over the file, so unset one left over from another environment. `deploy:mail-templates` needs the same variables and refuses the same way, with nothing written.
Read the output before pasting it anywhere: the sender's lines print no value, but a Site URL problem prints the origins and an API failure prints the project reference.

**The relay in use rewrites every link** to its own tracking redirect (`*.sendibt3.com` or `*.sendibt2.com`, both seen on 2026-12-26) before the person reaches Prudent's page, and adds a
`List-Unsubscribe` header. The owner accepted that (ADR-176). The same relay is configured for the dormancy warning below.

**Prudent's own sign-up and recovery mail (ADR-084, #187).** `supabase/templates/confirmation.html` and
`recovery.html` hold English, Ukrainian and Polish in one body each (GoTrue sends one template per type and the
calls carry no language), with the subject naming all three; they carry only `{{ .SiteURL }}`, `{{ .TokenHash }}`,
`{{ .RedirectTo | urlquery }}` and `{{ .Email }}`, so no host (the link is the project's Site URL plus `/auth/confirm`, ADR-170) and no ledger data is in them. A hosted project does not read
`supabase/config.toml`, so they reach it only through the Management API (or by pasting them into
Authentication → Email Templates). With `SUPABASE_ACCESS_TOKEN` (a personal access token, minted for the
session and revoked afterwards) and `SUPABASE_PROJECT_REF` of the environment exported in the shell:

```sh
# offline: placeholders, the exact link, hosts, languages, subjects; also in CI
task verify:mail-templates
# GET config/auth; fails, naming each field, when the project differs
sh scripts/with_env_file.sh deploy/persistent.env task verify:mail-templates:hosted
# refuses unless the Site URL serves /auth/confirm; then PATCH the four fields and compare
sh scripts/with_env_file.sh deploy/persistent.env task deploy:mail-templates
```

**The order, and why the apply step enforces it (ADR-170, #188).** The templates link to `{{ .SiteURL }}/auth/confirm`. Until the
application at the project's Site URL serves that route, `GET /auth/confirm` is a 404 and every mail sent with the new templates is a
dead link (`bugeater-quarkus#496` hit this). So, in this order:

1. Set the project's **Site URL** to the service origin (`WEB_API_URL`: scheme and host, no path, no trailing slash) and keep
   `prudent://auth-callback` in its Redirect URLs (jZen ADR-019), with the same `PATCH` on `config/auth` (`site_url`,
   `uri_allow_list`) as above. A wrong Site URL breaks every new link.
2. Deploy the service (`task deploy:persistent`, owner-run) and run `task verify:deploy`; it now fails when `GET /auth/confirm` is not jZen's
   landing page, when a browser's confirmation is refused (ADR-188) or when the service's `AUTH_REDIRECT_URIS` lacks the native address.
3. Only then `task deploy:mail-templates`, through the loader as in the block above. It reads the project, probes `/auth/confirm` at the project's own Site URL and **sends no write** while the
   probe, the Site URL (a bare https origin, equal to `WEB_API_URL` when that is exported) or the Redirect URLs are wrong. The refusal says "Nothing was written".

What this cannot do: it sees the service at the moment of the write, not a rollback afterwards (run `task verify:deploy` after any deploy), and it cannot know a
Site URL is the origin you meant unless `WEB_API_URL` is exported. Rolling the templates back is the same task with the previous files, or the dashboard.

The fields are `mailer_subjects_confirmation`, `mailer_templates_confirmation_content`,
`mailer_subjects_recovery` and `mailer_templates_recovery_content` of `PATCH`/`GET
/v1/projects/{ref}/config/auth`, read from Supabase's published OpenAPI document on 2026-10-30. **When a
template changes in the repository this is not finished until `deploy:mail-templates` has run and the check is
green.** The Site URL and Redirect URLs of this section are set by the same endpoint and are not touched by it.
Only the two types above are templated; e-mail change, magic link and reauthentication keep Supabase's default
because nothing in Prudent can send them, and the password-changed and e-mail-changed notifications are not
enabled (ADR-084 held them back until the sender was settled; it has been since 2026-12-07, and nobody has decided to enable them), all in ADR-084. Locally, `task run:supabase` shows the recovery
template in its inbox but not the confirmation one, because `enable_confirmations` is off there.
**What was and was not tried:** `task deploy:mail-templates` ran on 2026-12-07 and both templates and subjects were read back as the repository's. A
registration and a recovery from an iPhone were delivered to the Inbox, opened Prudent's page and signed the person in
(ADR-176). A registration confirmed from a browser was refused with 403 (ADR-188; after its deploy on 2026-12-25 the owner reported that the link from a mail worked in a browser). Saving the new password after a recovery was refused then (jZenDev/jZen#357) and has worked on the iPhone since 2026-12-08 (ADR-177, ADR-180). On 2026-12-26 the sources of one sign-up and one recovery mail, as Gmail received them, were read
for #228: the sender `Prudent`, the subject naming Prudent in three languages, the reason and a button in each of `en`, `uk` and `pl`, one link written out as text, the repository's wording, `dkim=pass`, `spf=pass` and `dmarc=pass`;
the link's text is the service's own address while its target, like the buttons', is the relay's redirect, and the owner confirmed the three texts as correct. The mail client's view and the folder were not recorded. No Outlook or Apple Mail client was tried, nor dark mode. Locally,
a `task run:supabase` inbox shows the recovery link as `http://localhost:8085/auth/confirm?…`, the local Site URL.
After the three steps above, send a real registration and a real recovery to an address you control, and check that **no address in the mail, the
browser or the prompt names `supabase.co`**, the page is Prudent's own, Continue opens the app and the person is signed in; record the date, the client
and the device here.

**The mail relay (ADR-073).** The persistent environment has one now: its `SMTP_USERNAME` and `SMTP_PASSWORD`
secrets were created on 2026-11-01 (since 2026-12-07 they are keys of `PRUDENT_SECRETS`) and every revision since carries the three mail values. Before that it had none, and `deploy:cloudrun`
now refuses to run without one: `SMTP_HOST` and `SMTP_FROM` exported, `SMTP_PORT` optional (587),
and the secrets `SMTP_USERNAME` and `SMTP_PASSWORD` created (runbook step 2). It exists for one
message, the warning a dormant account must be sent before it can be erased (`docs/privacy-policy.md`,
"How long it is kept"), so until it is in place nothing in this environment ever expires. Any SMTP
relay with a submission port and STARTTLS will do; this repository names none, and the choice is the
owner's. Since 2026-12-07 the sending subdomain is authenticated (SPF and DKIM at the relay; `dkim=pass` and `dmarc=pass` at Gmail, ADR-176), and the service's `SMTP_HOST` and `SMTP_FROM`
are the relay and sender Supabase uses (`task verify:mail-templates:hosted` compares them). **On 2026-12-25 the deployed service sent one first warning through the relay and it was read at Gmail** (ADR-187): `dkim=pass`, `dmarc=pass`,
so the service's own login works. The final warning has not been sent on this environment. `task verify:deploy` checks the service holds the five variables, mounts `PRUDENT_SECRETS` and
holds none of the nine as a variable (nor the DDL pair in that file); it does not send a message. Supabase Auth's own mail uses the same relay (above); it rewrites links,
and the warning's link is rewritten too; it ends at the service's origin. The warning's `From` carried no display name when it was read (ADR-193 adds `Prudent`; deployed here 2026-12-26, not yet read on a real mail), and the relay adds a
one-click `List-Unsubscribe` to it; what the relay does with later mail to an address that used it has not been checked (ADR-187).

**ADR-188 has been deployed since 2026-12-25** (ADR-192): `verify:deploy` passed, its probe of a browser's confirmation included.
That probe posts a made-up hash; the same day the owner reported that a real link from a mail worked in a browser (which browser and
device were not named). Until that deploy, `verify:deploy` and the two mail-template tasks failed here with 403.

**The owner's live steps for #186 (ADR-181).** Part B was run on 2026-12-25; part A (Outlook) was waived by the owner and has not been run
(ADR-187 records where the run left these steps). They are kept to repeat the check. Placeholders are in `<angle brackets>` or are the shell variables of
`deploy/persistent.env`; no value is written here (ADR-021). Use one **fresh Outlook.com mailbox** for both parts: it is the Outlook check, and it is the throwaway
account the warning goes to.

*A. Outlook, sign-up mail.*
1. In the web app at the service origin, register `<THROWAWAY ADDRESS>` (the new Outlook mailbox) with a throwaway password. Open Outlook on the web.
2. Look at: is the message in the **Inbox** and not Junk; is there any warning banner; the sender name (`Prudent`); the subject (three languages).
3. Open the message source (the message's `…` menu → View → View message source) and read `Authentication-Results`: `dkim=pass` and `dmarc=pass` for the sending subdomain. Hover the button
   and read the host: it is expected to be the relay's tracking redirect (ADR-176).
4. Confirm the address through the link and sign in once. The amended criterion (ADR-181) needs the link to land on Prudent's own origin: record the origin the browser shows after the redirect, and that it is the service's.
   Also record the date, the client (Outlook on the web), the folder, any banner, and the two results.

*B. One dormancy warning, sent by the deployed service through the relay.* The retention cycle warns **every** account that is due (`zen.identity.retention.batch-size`, 500), not one,
so the first query is the safety check. Run the SQL as the database's DDL login (Supabase's SQL editor, or `psql` with a connection you hold; do not paste the password anywhere).
1. Load the environment's values into this shell, which steps 5 and 6 need too: `set -a; . deploy/persistent.env; set +a`. Then run `task verify:mail-templates:hosted` (with `SUPABASE_ACCESS_TOKEN`
   and `SUPABASE_PROJECT_REF` already exported). Expect `ok`. If it fails, stop and read what it names; a variable that was not loaded is named too.
2. Nobody else is due. Expect `0`:
   ```sql
   select count(*) from users
   where is_premium = false and deletion_warning_sent_at is null
     and email not like 'anon!_%' escape '!' and last_login_at < now() - interval '330 days';
   ```
3. Age the throwaway only (expect `UPDATE 1`), then repeat the query above (expect exactly `1`):
   ```sql
   update users set last_login_at = now() - interval '331 days' where email = '<THROWAWAY ADDRESS>';
   ```
4. The job runs daily and the tick runs it only when a day has passed since its last run. Read it, and if it ran within a day make it due:
   ```sql
   select last_run_at, last_status from zen_jobs where id = 'user-retention';
   update zen_jobs set last_run_at = null where id = 'user-retention';
   ```
   The same run also sends the final warning to anyone whose first warning is old enough and anonymises anyone past the final one, so it must find nobody but the throwaway. On this
   environment no earlier warning mark should exist; confirm it before the tick (expect `0`, and if it is not, stop and read who they are before firing anything):
   ```sql
   select count(*) from users where deletion_warning_sent_at is not null;
   ```
5. Fire the tick (the same command as runbook step (d) above), then wait a minute:
   ```sh
   gcloud scheduler jobs run prudent-jobs-tick --location="$GCP_REGION" --project="$GCP_PROJECT"
   ```
6. Read three things, and only the three together say it worked:
   - The service log: `gcloud logging read 'resource.type="cloud_run_revision" AND (textPayload:"Dormancy FIRST warning" OR jsonPayload.message:"Dormancy FIRST warning")' --project="$GCP_PROJECT" --limit=5 --freshness=1h`
     (the query is unverified: Cloud Run may carry the line as text or inside `jsonPayload.message`, so both are searched). It expects `Dormancy FIRST warning delivered to account <id>`. `... was not delivered; it stays where it is` is the failure (the framework's own line beside it names the relay's refusal,
     and an SMTP refusal can quote the address, ADR-073). If the query returns nothing, open Logs Explorer for the service over the last hour and search `Dormancy`; the database mark and the
     mailbox below do not depend on the log and are the other two checks.
   - The database: `select deletion_warning_sent_at from users where email = '<THROWAWAY ADDRESS>';` is set. That stamp exists only when the relay accepted the message (ADR-073).
   - The mailbox: the warning is in the Outlook Inbox, in the account's language, with the days left and a link. Record the sender, `dkim`/`dmarc`, and the host the link names.
7. **Clean up completely.** Sign in once as the throwaway (that clears the countdown), then Settings → Privacy and data → Delete my data; it deletes the Supabase sign-in record too.
   Check the address is gone from Authentication → Users in the dashboard and from `users`. If a step fails twice, stop and ask; do not retry blindly.
8. Record the date, the result of each of the six reads and the cleanup, here and in an ADR, and say what was not seen. If the warning was not delivered, that is a finding for the relay's credentials in
   `PRUDENT_SECRETS` (`secret_bundle.sh set service SMTP_PASSWORD`, section 3), not a reason to loosen any check.

**Rebinding a service that still holds the five public values as secrets (#166).** It is needed
once, by an environment made before the change, and never by a new one. Cloud Run will not retype a
variable from secret to literal in one call, and this was rehearsed on a scratch service rather than
trusted: the `deploy:cloudrun` flag shape, and one `--remove-secrets` combined with
`--update-env-vars`, both fail with `Cannot update environment variable [SITE_URL] to string literal
because it has already been set with a different type`; removing the secret references in one call and
adding the literals in the next works. (BugEater's notes say the combined call works; jZen's later
correction, and the rehearsal, say it does not.) So the order is: take the values from the secrets,
remove the references from the job and the service, then run `deploy:cloudrun`, which adds the
literals. **There is a window** between the second command and the end of the deploy, about eleven
minutes (the native build is most of it), in which the service is up and misconfigured. jZen's note
says the revision does not start; here it did, so that is not a protection to count on. That is
acceptable for this environment's test data. For a service with real users, `--no-traffic` on the
removal would keep the old revision serving; it was not tried. In a shell with the environment's `GCP_PROJECT`, `GCP_REGION` and `SERVICE_NAME`:

```sh
# The first two lines read Secret Manager: the owner's step, not an agent's (.claude/hooks/secret_guard.py).
SUPABASE_URL=$(gcloud secrets versions access latest --secret=SUPABASE_URL --project="$GCP_PROJECT")
AUTH_REDIRECT_URIS=$(gcloud secrets versions access latest --secret=AUTH_REDIRECT_URIS --project="$GCP_PROJECT")
export SUPABASE_URL AUTH_REDIRECT_URIS
PUBLIC=SUPABASE_URL,SITE_URL,CORS_ORIGINS,AUTH_REDIRECT_URI,AUTH_REDIRECT_URIS

# The job never runs its container on an update, so this just succeeds.
gcloud run jobs update "$SERVICE_NAME-migrate" --region="$GCP_REGION" --project="$GCP_PROJECT" --remove-secrets=$PUBLIC
# The revision this creates lacks the five values and STILL STARTS: on 2026-10-23 it took all the
# traffic and /health answered 200. The service runs without them until the deploy below finishes.
gcloud run services update "$SERVICE_NAME" --region="$GCP_REGION" --project="$GCP_PROJECT" --remove-secrets=$PUBLIC

task deploy:cloudrun          # with the environment's other variables; adds the five as literals
```

Then `task verify:deploy` (it fails if any of the five is still a secret reference, or if the
service's `SITE_URL` is not the origin the bundle calls), a sign-in, and only then the five secrets
are deleted (`gcloud secrets delete NAME --project="$GCP_PROJECT"`): the secrets are the only record
of the values until the service holds them. Check `gcloud secrets list` before and after.

## 4. Free plan: what it means in practice

- **No backups**, except a dump the owner takes before a migration, while it exists (section 6). Free has none (Supabase's documentation tells you to export with `db dump`), and
  deleting a project deletes whatever backups exist. Accepted. This is why the table above says not
  to enter real finances.
- **It can pause.** Supabase pauses an idle Free project. The scheduler's hourly call reaches the
  service, which may touch the database and so may keep the project awake — **that was not
  measured**; do not rely on it. A paused project answers errors from the service until it is
  resumed in the dashboard. To notice: `supabase projects list` shows the status.
- **The slot.** The account already holds a Free project that is active and one that is paused (the
  limit is two *active*). The persistent project takes the second active slot, so the paused one must
  stay paused while it runs, or it will be refused or break the persistent one.
- **One mistake loses all of it.** `supabase projects delete` and runbook step 4 are the same
  command pointed at different things. Step 4 now says so. A project lien is a cheap guard
  (section 7) and is **not required** for the POC.

## 4a. What a deploy removes, and when (ADR-087)

Every deploy leaves three registry versions (a tagged index, the untagged image Cloud Run runs, an
attestation), a Cloud Run revision, and a local image with build cache. Nothing else removes them, so
`deploy:cloudrun` does, in two places:

- **Right after the push**, before the migration job or the service is pointed at the image, the image
  is *pinned* (`task deploy:pin`): its digest is tagged `zen-pin-<digest>`, which the cleanup never
  deletes. A failed pin stops the deploy.
- **Last**, once the service is accepted, `task deploy:cleanup` removes, in this order: Cloud Run
  revisions older than 14 days, beyond the newest 5, that are not serving; registry versions older than
  30 days that are untagged or tagged with a commit, beyond the newest 30 per package (the last ten
  deploys), and not pinned; then local Docker dangling layers, build cache older than a week and this
  project's tagged images beyond the newest two. No registry cleanup policy is armed: the run deletes the
  versions itself and lists the registry before and after.

Whatever a revision or job still runs stays, however old. An image something runs *from outside*
this project and region (another project, a machine) is not visible to the cleanup and needs a hold:
`task zen:deploy:pin AR_REPO=... PIN_IMAGE=... PIN_HOLD=<name>`.

If the cleanup fails the service is already live: it exits non-zero and says the deploy itself
succeeded. Fix the cause and run `task deploy:cleanup` alone. `CLEANUP_DRY_RUN=1 task deploy:cleanup`
prints the plan and changes nothing; read it before the first real run on an environment. The numbers
are fixed in the Taskfile (ADR-087) and cannot be changed from the shell. The runbook's teardown
(`deploy:cloudrun --summary`, step 4) is a different thing: it is for throwaway environments and
deletes the whole project, and it is not used here.

**Run on this environment (2026-11-13, #165):** a `CLEANUP_DRY_RUN=1` read, the real run and a dry-run
rerun, with the registry and revisions listed before and after. Revisions went from 8 to 5 (the three
oldest, past 14 days and beyond the newest 5); the serving revision kept all traffic. The environment
predated the pin, so the first run pinned what its consumers need: 6 consumers (5 revisions and the
migration job) on 5 digests, the job's tag pinned on its index. The registry held 21 versions before
and after: all were younger than 30 days and fewer than the 30 kept, so nothing was due. The first registry
deletion here was by the deploy of 2026-12-07 (33 versions listed before, 30 after; the mechanism had been proven on
jZen's own environment, jZenDev/jZen#173). The rerun selected
nothing and pinned nothing.

## 5. The address: a subdomain, tried; `*.run.app`, as the fallback

**Taken: `*.run.app`.** The owner chose no domain for now (ADR-069), so the subdomain below was not
tried and nothing in this section has been exercised. It stays as the plan for a later move, which
is a new origin, a rebuild and a new ADR.

The deterministic `*.run.app` host is proven and needs nothing. A subdomain of a domain the owner
already holds is **not proven**, so this section is a plan to try and a fallback to return to.

What Google's documentation says (read 2026-10-22; Cloud Run "Mapping custom domains"):

- Cloud Run **domain mappings are Preview** — "not production-ready" and "not recommended for
  production services". Acceptable for a POC, and the reason this is a try.
- The chosen region must be one that supports them. The page lists a European one that matches the
  decision; **confirm the live region list before creating the project**, since a region change
  later changes the origin.
- The base domain must be **verified for the Google account** (`gcloud domains verify DOMAIN`, then
  completed in Search Console, which asks for a DNS record at the registrar/DNS host). That is the
  owner's interactive step; it cannot be scripted from here.
- Cloud Run generates the DNS records the subdomain needs; read them with
  `gcloud beta run domain-mappings describe --domain HOST` (`resourceRecords`). Google does not name a
  CNAME target in that page, so do not assume one.
- The certificate "usually takes about 15 minutes but can take up to 24 hours".
- A third-party CDN "might inadvertently intercept validation requests", and the page names a
  Cloudflare setting ("Always use https" off).

**On Cloudflare:** a record set to **DNS only** (grey cloud) returns the real answer and Cloudflare
does not route the HTTP traffic (Cloudflare's documentation). Use DNS only, for two reasons. Google
validates the mapping through DNS and warns about intercepting proxies. And jZen's rule is that
nothing sits between the client and Cloud Run — a proxy would change the forwarded-address count the
rate limiter trusts (`zen.ratelimit.forwarded-hops`, jZen ADR-053). **That DNS-only is what makes this
work was not tried.**

**The order that needs one native build** (the bundle is compiled against the origin, so the origin
must be fixed before the build):

1. Create the project and secrets with `SITE_URL`, `AUTH_REDIRECT_URI` and `CORS_ORIGINS` set to
   `https://HOST` (not the `run.app` form).
2. `WEB_API_URL=https://HOST` and `WEB_API_URL_ALLOW_OTHER=1`, then `task deploy:check-origin-config`
   (the `SITE_URL` equality still applies and has no override) and `task deploy:cloudrun`.
3. **Expect that first deploy to end "DEPLOY NOT ACCEPTED".** The service is up, but `HOST` does not
   resolve to it yet, so the origin probe fails. That is the designed failure, not a bug.
4. Create the mapping (`gcloud beta run domain-mappings create --service SERVICE_NAME --domain HOST
   --region REGION`), verify the base domain if not done, add the records Cloud Run prints at
   Cloudflare as **DNS only**, wait for the certificate.
5. `SERVICE_URL=https://HOST task verify:deploy` — the cheap re-probe the failure message offers.
   Green means the origin works with no rebuild.
6. Set the Supabase Site URL and Redirect URLs (section 3).

**If it does not work** within a reasonable wait (the certificate can take hours), do not debug
Cloudflare for an evening: the fallback is the proven path with `WEB_API_URL` the deterministic host,
which needs `SITE_URL` etc. changed and **a rebuild**. Decide by the end of the day; a POC is not
worth a week on DNS.

## 6. Failure and recovery — what is true, what is not

| Event | Recovery | Status |
|---|---|---|
| A bad revision | Redeploy a known-good commit (`task deploy:cloudrun` refuses a dirty tree), or `gcloud run services update-traffic --to-revisions=REVISION=100`. A rollback onto an older image can find the schema ahead of it: the migration job refuses (exit 2). Moving traffic runs no job and no check, and leaves the schema as it is | Refusal proven (`test:native`, and with real old builds below); traffic move not run. A revision from before 2026-12-07 binds the deleted secrets and cannot start (ADR-173) |
| A migration that changed data wrongly | "A bad migration" below: a corrected migration, or the dump taken before it | Rehearsed locally on 2026-12-29 with synthetic data; never on Supabase |
| Service scaled to zero is slow | Expected (`--min-instances=0`). `check_origin_serves.sh` retries | Cold start not measured by Prudent |
| A secret lost or wrong | Section 3 | Mostly un-exercised |
| GCP project deleted | Restorable for 30 days (`gcloud projects undelete PROJECT`); the project number, and so the deterministic host, return with it | Holding window observed as `DELETE_REQUESTED` (ADR-065); undelete not run |
| The origin has to change | New `WEB_API_URL`, new `SITE_URL`/`AUTH_REDIRECT_URI`/`CORS_ORIGINS`, Supabase Site URL and Redirect URLs, **a rebuilt bundle** | `deploy:check-origin-config` and `deploy:accept-origin` catch a wrong host; a live migration of an origin was never done |
| Supabase project paused or deleted | Resume (paused); not recoverable (deleted) | Section 4 |

### A bad migration

**Migrations only go forward.** There are no down migrations, and an applied one is never edited: Flyway refuses a database whose
recorded checksum differs. What an older image does on a newer schema:

- The migration job of an older build **refuses with exit 2** and changes nothing.
- `ALLOW_SCHEMA_ROLLBACK=true` skips that check. It **undoes nothing**: the schema and the data stay as the newer build left them, and
  nothing then checks that the older code can use them. It still runs the older build's `migrate`, so a repeatable that has changed since
  is applied again in its older form.
- `update-traffic` to an older revision runs no job, so nothing checks. A revision from before 2026-12-07 cannot start (ADR-173).

So there are two ways back: **write another migration** that repairs the data, when what was lost can be worked out from what is left; or
**restore a dump taken before the migration**, which loses everything written after the dump. This environment takes no dump by itself (ADR-068); without one, only the first way exists.
Automated backups, their retention and a verified restore are jlogicsoftware/prudent#47, not this section.

**Before a migration that rewrites or drops data**, right before the deploy, the owner takes a dump. The password is the DDL role's; reading
it is the owner's step, not an agent's. The file holds every person's finances in the clear, so `DUMP_DIR` is a folder outside
the repository that no backup and no cloud sync copies, closed to others with `chmod 700`. `pg_dump` must not be older than the server (Supabase runs PostgreSQL 17).

Export `PGHOST`, `PGPORT`, `PGUSER` and `PGDATABASE`, from `DB_URL` (session-mode pooler or direct) and `DB_USERNAME`, and
`PGSSLMODE=require`. For the password run `read -rs PGPASSWORD` alone, type it at the empty prompt, then `export PGPASSWORD`: that way it is in no shell history.

```bash
DUMP=before.dump docker run --rm -e DUMP -e PGHOST -e PGPORT -e PGUSER -e PGDATABASE -e PGPASSWORD -e PGSSLMODE -v "$DUMP_DIR:/dump" postgres:17-alpine sh -c '
  umask 077
  if test -e "/dump/$DUMP"; then echo "$DUMP exists already: choose another name"; exit 1; fi
  pg_dump --schema=public --format=custom --file="/dump/$DUMP.part" &&
  pg_restore -f /dev/null "/dump/$DUMP.part" && mv "/dump/$DUMP.part" "/dump/$DUMP" && echo "$DUMP reads to its end"'
```

No last line, no dump: a file cut short can still list its tables, and only reading it to the end shows the damage. **A dump is never taken over an
earlier one**, which may be the only good copy: before a second migration, a corrective one included, give `DUMP` another name. Save the balances with it:

```sql
SELECT a.id, b.currency,
       b.amount_minor + coalesce((SELECT sum(r.amount_minor) FROM prudent_record r
                                  WHERE r.account_id = a.id AND r.currency = b.currency), 0) AS balance_minor
FROM prudent_account a JOIN prudent_account_balance b ON b.account_id = a.id
ORDER BY a.id, b.position;
```

Run it again after the deploy or the restore. The two outputs are equal **only if nobody wrote in between**; a record added meanwhile
changes them too. For a comparison that means something, stop writes (step 1 below) before the dump, and measure before letting them back.
A deploy cannot be accepted while the service is stopped, so return it just before one (step 7), and let nobody use the app until the
balances after it are measured.

**To restore:**

1. **Stop writes**, the hourly job first. **Not tried:** these come from Google's documentation, and an older `gcloud` may refuse
   `--scaling=0`. Go on only when the origin no longer answers.

   ```
   gcloud scheduler jobs pause prudent-jobs-tick --location="$GCP_REGION" --project="$GCP_PROJECT"
   gcloud run services update "$SERVICE_NAME" --scaling=0 --region="$GCP_REGION" --project="$GCP_PROJECT"
   ```

2. **Dump the damaged database too**, with the first command, begun with `DUMP=damaged.dump`. Then save the ids of the people
   whose data has been erased; step 8 needs them, and step 5 removes them:

   ```sql
   SELECT id FROM users WHERE email LIKE 'anon\_%@deleted.invalid' ORDER BY id;
   ```

3. **In a new Supabase project only:** run the migration job of the current build on it first. The deploy of section 8 does, and it needs
   a service that answers: return it as in step 7, deploy, then **repeat step 1**, or the service writes while step 5 empties the database. The job creates the
   `zen_runtime` role the dump refers to, and takes the Data API's rights away from tables created later. Without that, the
   restored tables were open to `anon` and `authenticated` (210 grants in the rehearsal), and the next migration job stopped with exit 3.
4. Look for event triggers on functions of `public`. Supabase's own are in `extensions`, but a project can have others:

   ```sql
   SELECT e.evtname, p.proname FROM pg_event_trigger e JOIN pg_proc p ON p.oid = e.evtfoid
   WHERE p.pronamespace = 'public'::regnamespace;
   ```

   The script below keeps such a function, because dropping it would drop the trigger, which the dump does not hold. For each one returned, add
   `|` and the function's name to the `grep` pattern of step 5, or the restore stops because the function exists.

   Save this as `$DUMP_DIR/empty.sql`. It removes what is in `public` and keeps the schema itself, whose rights belong to Supabase.
   `pg_restore --clean` is **not** enough: it leaves the tables the newer schema added, and the next migration then fails with
   `relation "prudent_import_session" already exists`.

   ```sql
   DO $$
   DECLARE item record;
   BEGIN
     FOR item IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
       EXECUTE format('DROP TABLE public.%I CASCADE', item.tablename);
     END LOOP;
     FOR item IN SELECT p.oid::regprocedure AS signature FROM pg_proc p
                 WHERE p.pronamespace = 'public'::regnamespace AND NOT EXISTS (
                   SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e') AND NOT EXISTS (
                   SELECT 1 FROM pg_event_trigger e WHERE e.evtfoid = p.oid) LOOP
       EXECUTE format('DROP FUNCTION %s CASCADE', item.signature);
     END LOOP;
   END $$;
   ```

5. **Empty and restore, in one transaction.** The dump is first read to its end into a script; if that fails, the database is not
   touched. If anything after it fails, the database stays as it was. Once it says `restored`, `damaged.dump` is the only copy of what was there. The schema's own entries are left out, because the `postgres` role may not write them.

   `DUMP` is the good dump, the one from before the damage:

   ```bash
   DUMP=before.dump docker run --rm -e DUMP -e PGHOST -e PGPORT -e PGUSER -e PGDATABASE -e PGPASSWORD -e PGSSLMODE -v "$DUMP_DIR:/dump" postgres:17-alpine sh -c '
     pg_restore -l "/dump/$DUMP" | grep -vE "DEFAULT ACL|SCHEMA" > /tmp/list &&
     pg_restore -f /tmp/restore.sql -L /tmp/list "/dump/$DUMP" &&
     psql -q -o /dev/null -v ON_ERROR_STOP=1 --single-transaction -f /dump/empty.sql -f /tmp/restore.sql \
       -c "REVOKE ALL ON TABLE public.flyway_schema_history FROM zen_runtime" && echo "restored"'
   ```

   The `REVOKE` is needed: a table created by the restore gets the default rights of `zen_runtime`, and with them the service's login could
   rewrite the migration history. jZen's `R__identity_application_role.sql` takes that away, but a repeatable does not run again on the next upgrade.
6. **Check the rights.** The restore also brings back `users.role`: take away again any admin role revoked after the dump. This must return no row:

   ```sql
   SELECT r.rolname, c.relname
   FROM pg_class c CROSS JOIN pg_roles r
   WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p', 'v', 'm')
     AND (r.rolname IN ('anon', 'authenticated') OR (r.rolname = 'zen_runtime' AND c.relname = 'flyway_schema_history'))
     AND has_table_privilege(r.oid, c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE');
   ```

7. Compare the balances with the saved ones. Then deploy a build **without** the bad migration: its job brings the restored
   schema up again. The build that ran before the bad one also fits the restored schema. The deploy's own checks need a service that
   answers, so return it just before with `gcloud run services update "$SERVICE_NAME" --scaling=auto …` (not tried either); until the new
   revision takes over, the old one answers, so nobody should use the app yet. Then `task verify:deploy`, the rights and the balances once
   more, and one account opened in the app.
8. **Repeat the erasures.** The restore brings back everyone who erased their data after the dump, and they cannot do it again: their sign-in
   record is gone. For each id of step 2, call the operator's erasure ("A person asks for erasure and cannot sign in" below; the id comes from the list, not from the
   dashboard). Repeating it for a person already erased is harmless. Without the list, the service's log names them: `erased at its owner's request`, `erased at an
   operator's request`, `Erased Prudent data for`. A 404 means the restore did not bring that
   person back, because they registered after the dump, and nothing is owed. Then no id of the list may be left in `users` with an address that is not
   `anon_…@deleted.invalid`. Do this before anyone else is let in.
9. `gcloud scheduler jobs resume prudent-jobs-tick --location="$GCP_REGION" --project="$GCP_PROJECT"`.

**Delete the dumps, both of them.** `before.dump` (and any other taken before a migration) goes when the deploy is accepted, or, after a restore, together with `damaged.dump` and the
list of ids once step 8 is done. A `.part` file left by a failed dump goes too. Until then each holds the data of everyone in it, **including anyone who asks for erasure meanwhile**: their
erasure is complete only when the files are gone. `unset PGPASSWORD` in the shell that had it.

**What the dump does not hold: the sign-in accounts.** They are in Supabase's `auth` schema. In the same project they are still there. In a new
project they are not, and a person who registers again gets a new id, which none of the restored rows belongs to. Moving them was not
tried; until it is, this restores a project's data only into the same project.

**Rehearsed on 2026-12-29**, on one machine, in throwaway containers of Supabase's own Postgres image (17.6), as its `postgres`
role, with the synthetic data of `server/src/test/resources/migration`. A server built with the migration files of 2026-10-09 (the schema this
environment began with) created the schema; then, with the commands above:

- the dump, and the upgrade by today's build (11 migrations); the refusal with exit 2 by the build of `1934e51`, and its override, which applied nothing,
  or one repeatable when that one's recorded checksum had been altered;
- the restore over the upgraded, deliberately damaged database and into a new one, each then upgraded again. Balances, rows and every right on
  tables, sequences and functions were those of before the dump, and after the second upgrade the rights were those of the first;
- four dumps cut short, the last by a single byte, and a restore made to fail after the emptying: each refused, with rows and rights untouched;
- an event trigger on a function in `public`: kept by the restore, which refused, with nothing changed, until the function's name was in the pattern;
- a second dump under the same name: refused, with the first file unchanged;
- a person anonymised after the dump: step 2 listed them, and the restore did bring them back.

The builds ran on the JVM, not as the native image. The containers had no TLS, so the commands ran with `PGSSLMODE=disable`; with `require` they refused to connect.
**Not rehearsed:** anything on Supabase or on the deployed service, a dump through the pooler, real data, steps 1, 8 and 9 (stopping the
service, the repeated erasure, the scheduler), the runtime login after a restore, and an application serving the restored database.

**Which databases can be upgraded, and what their balances mean.** `PocDataMigrationTest` takes synthetic data from the first schema and from
that of 2026-10-22 through every later migration, one at a time, and compares every old value and every balance;
a third starting point, the schema of 2026-12-29 with imported records, guards the migrations still to be written;
`PocDataReadTest` lets the application upgrade the second one and reads it through the API. **No copy of the real database was tested.**
A stored `prudent_account_balance.amount_minor` was the balance itself for one day: from `f7cf71b` (2026-08-17) to `4743cb4` (2026-08-18, ADR-014), since when it is
the opening amount and the balance is that plus the records. No migration converted it. This environment's database dates from
2026-10-22, so it never held the old meaning; only a developer's local database could. Such a database cannot be upgraded unnoticed: a comment in the
first migration was edited on 2026-08-30 (`f66da76`), and Flyway refuses one created before that for its checksum. Do not run `flyway repair` to get past it. (ADR-195)

### What a recovery needs

Nothing is set aside for a recovery: there is no database backup and no recovery copy (ADR-068), except a dump taken before a migration, while it exists (above). Before any row above can be
carried out, the person doing it needs:

- **The accounts of section 2** and their second factors. There is no second holder, and ADR-068 accepts that a lost or locked
  account is a lost environment.
- **This repository, and jZen at `JZEN_REF`** (section 8). `deploy/persistent.env` holds the project, region, names, origin,
  Supabase URL and publishable key, native return address, and the relay's host, port and sender.
- **The tools:** those the runbook names (`task deploy:cloudrun --summary`) and the build toolchain (`README.md`, "Toolchain";
  `task deps`), logins made for the task (section 2), and for the phone a Mac with Xcode (`docs/native-iphone-build.md`).

**No secret value has to have been kept.** Each can be issued again at its source and written as section 3 describes:
`SUPABASE_SECRET_KEY` in the Supabase dashboard; `SMTP_USERNAME` and `SMTP_PASSWORD` in the relay's console (Supabase's SMTP
settings hold a login too, and whether it is the same one is not recorded, so update them before an old login is deleted); `DB_PASSWORD` by a reset in Supabase; `APP_DB_PASSWORD` and `ZEN_JOBS_TRIGGER_TOKEN` as
new random values, the second also in the scheduler's header; `DB_URL`, `DB_USERNAME` and `APP_DB_USERNAME` derived from the
project reference and the pooler host (runbook step 2). None of these has been rotated on this service.

**The two larger losses, neither ever rehearsed:**

- **The GCP project, past the 30 days.** Section 8 in a new project, against the same Supabase project: create no Supabase
  project, reset its database password, and issue every secret again as above, since both bundles went with the project. The new
  project number gives a new origin, so `deploy/persistent.env`, the Supabase Site URL and Redirect URLs, and the iPhone build all
  change (section 5).
- **The Supabase project.** The data and the sign-in accounts are gone. A new project needs section 8 steps 3 and 6, the relay
  and templates of section 3, new `DB_*`, `APP_DB_USERNAME` and `SUPABASE_SECRET_KEY` values, the new URL and publishable key in
  `deploy/persistent.env`, and a deploy. The service's origin does not change.

In both, commit the edited `deploy/persistent.env` before deploying: `deploy:cloudrun` refuses a dirty tree.

**A person asks for their data to be erased.** Settings → Privacy and data → Delete my data removes their
Prudent data and, since ADR-075, their Supabase user too, in one step: the server deletes the sign-in
record with `SUPABASE_SECRET_KEY`, and if Supabase refuses, the person is told nothing was erased
and can try again (the service log has `Sign-in record of <id> not deleted` and Supabase's status). There
is nothing for you to do. There are no backups on this environment (section 4), so nothing else retains
the data, **unless a dump taken before a migration still exists** (section 6): then delete it as soon as the deploy is accepted. `docs/privacy-policy.md` is what the person has been told. **A person who dies out through
dormancy** (ADR-073) keeps their Supabase user: delete it in the dashboard (Authentication → Users) when
the service log reports the account anonymised.

**A person asks for erasure and cannot sign in.** The in-app route needs their session, so the operator
erases their Prudent data with `POST /api/v1/admin/privacy/users/{userId}/erase` (#172), which answers
only to a signed-in user whose `users.role` is `admin` — 401 with no session, 403 for any other role,
404 for an id nothing is held under, 400 for your own id. There is no key or token for it; it is an
ordinary session. Once, for your own account, grant the role in the database as the DDL user
(`update users set role = 'admin' where email = '…'`; the role is read on every request, so it takes
effect at once and `role = 'user'` revokes it). Then sign in to the service's origin in a browser, take
the person's **User UID** from the Supabase dashboard (Authentication → Users; it is the id Prudent
stores) and run in that tab's console:

```js
const csrf = document.cookie.match(/XSRF-TOKEN=([^;]+)/)[1];
const r = await fetch('/api/v1/admin/privacy/users/<USER UID>/erase', {
  method: 'POST', credentials: 'include', headers: {'X-CSRF-Token': csrf},
});
r.status; // 204 erased; the service log has "erased at an operator's request" and the row counts
```

A 503 means Supabase did not delete the sign-in record and nothing was erased; repeat it. The Supabase
user is deleted by the same call, so there is no dashboard step. It runs the same `PrudentDataEraser`,
anonymisation and sign-in deletion as the in-app route in one transaction (`OperatorErasureTest` proves every `user_id` table is empty afterwards
and nobody else's rows move). **Not run against the deployed service**; the console snippet is the
assumed shape of a session call, not something that has been executed there.

### Diagnosing a failure (ADR-072)

- **Is it up?** `GET /api/v1/health` answers 200 if the process is. `GET /api/v1/health/ready` answers 200 only if the service can also
  reach its database, and 503 (`ZenError`, code `unavailable`) otherwise. `task verify:deploy` checks both.
- **Why did a request fail?** Every response carries `X-Request-ID` (`curl -i`, or the browser's network panel). A server failure writes
  one log line, `request=<id> method=… handler=… status=… failure=<exception classes> sqlstate=… at=<line in Prudent's code>`. Search the
  service's logs for `request=<id>`, e.g. `gcloud logging read 'resource.type="cloud_run_revision" AND textPayload:"request=<id>"'
  --project=PROJECT`. The line holds no exception message, path, query string or user, so it is safe to paste into an issue.
- **What is not there:** the id is not shown in the app, and nothing is sent to an error-tracking service.

## 7. Protecting it from the throwaway teardown (optional for the POC)

Runbook step 4 (`gcloud projects delete`, `supabase projects delete`) is for an environment made to
be thrown away, and now says so. Prudent has no `destroy` task, so the risk is a person pasting
commands. If the owner wants a guard anyway:

- **A project lien** — `gcloud alpha resource-manager liens create --project=PROJECT
  --restrictions=resourcemanager.projects.delete --reason="..." --origin="prudent-persistent"`. The
  command is alpha-only: **install the component first** (`gcloud components install alpha`) or it
  stops on an interactive prompt. Google documents that a lien blocks deletion of the project; it
  does not say in so many words that `gcloud projects delete` is refused, and it protects against an
  accident, not against the Owner removing it. Test it once on a disposable project before trusting
  it. It does nothing for Supabase.
- **A label at creation** — `gcloud projects create ... --labels=prudent-environment=persistent`
  (`--labels` is on `projects create`; `projects update` has no labels flag in gcloud 587), so
  `gcloud projects describe` shows what it is before anyone runs step 4. It protects nothing.
- **A budget alert** — `gcloud billing budgets create` needs the Cloud Billing Budget API enabled
  first (`gcloud services enable billingbudgets.googleapis.com`), a `--budget-amount` with a currency,
  and a scope (`--filter-projects=projects/PROJECT_NUMBER`, whose exact form was not verified). Not
  tried.

## 8. Provisioning, as deltas to the runbook

`task deploy:cloudrun --summary` is the authority for steps 1a-3. Run from the **main checkout** (`task`
does not load from a git worktree, ADR-065). Stop on the first failure.

**Before a deploy, look at `../jZen`** (ADR-175). The build takes jZen from that sibling checkout, so the deploy
refuses unless it is clean and at the `JZEN_REF` of `.github/workflows/ci.yml`. To see the answer first:

```bash
task deploy:check-jzen
```

It names both revisions and how to fix a mismatch. There is no override: to ship another jZen revision, set
`JZEN_REF` to it and commit. If `../jZen` is in use by other work, leave it and deploy from a fresh pair of clones
(`task deploy:cloudrun --summary`, "WHICH jZen IS SHIPPED", which also says what the check does not cover).

1. **Before anything:** the decisions are in ADR-068; the Supabase token is minted for this session;
   `~/.docker/config.json` is copied aside.
2. **Runbook 1a-1f**, with the project id carrying the owner's suffix, the display name saying it is
   persistent (letters, digits, spaces and a few symbols only: GCP refuses parentheses), and the label above. A new project answers `PERMISSION_DENIED` on the registry for a
   few minutes: wait, repeat.
3. **Generate the database password into Secret Manager first**, as `DB_PASSWORD` of `PRUDENT_SECRETS_MIGRATE`, then create the
   Supabase project in `SUPABASE_REGION`, take the pooler `db_host` from the Management API, set the remaining keys of both
   secrets (runbook step 2; `DB_URL` goes in both) and run `scripts/secret_bundle.sh check`. The public values are not secrets: export `SUPABASE_URL`,
   `SUPABASE_KEY` and `AUTH_REDIRECT_URIS` for the deploy (and the mail values, section 3), and `WEB_API_URL` is the origin you will build against
   (section 5), from which `SITE_URL`, `CORS_ORIGINS` and `AUTH_REDIRECT_URI` are derived.
4. **Build and deploy** (section 5, steps 2-5, or the plain `run.app` route).
5. **Scheduler** (runbook step 3), then `task verify:deploy`.
6. **Supabase Site URL and Redirect URLs** (section 3), then **register one user from the phone's
   browser** with an address you control, follow the mail, sign in, create and read back a
   record. Record what happened in an ADR.
7. **Clean up the machine only:** restore `~/.docker/config.json` if it changed; revoke the Supabase
   token; unset the exported variables. The environment stays.

## 9. Proven, documented, never done

**Proven**, by three real disposable runs (ADR-065, ADR-066, ADR-067): the deploy end to end; the
runtime login; the origin checks; `verify:deploy`; a Scheduler trigger answered with HTTP 200; the
corrected teardown. **And, on the persistent environment (ADR-069):** the same deploy a second time
and a redeploy over a running service; the Supabase Site URL and Redirect URLs set through the
Management API; a registration, the confirmation mail and a sign-in from a phone browser and a
desktop browser, after which the screens load. **And (ADR-070):** the rebind of the five public values from secrets to plain
variables on a running service and job, the deletion of the five secrets (12 before, 7 after), and
the sign-in from a phone afterwards. **And (ADR-078):** a native iPhone build compiled against the
deployed origin, installed on a real phone, with a registration, the confirmation mail, the return into
the app through `prudent://auth-callback`, a balance, an account created and an expense recorded, once, by hand. **And (ADR-087, #165):**
the deploy cleanup's dry run, real run and rerun: three old revisions deleted, five images pinned. **And (ADR-173, 2026-12-07):**
the move from nine secrets to the two bundles, Cloud Run mounting each file where Quarkus reads it, the job migrating as the DDL role and the
service serving without it, a forced scheduler tick answered 200, the in-app erasure deleting a sign-in record on the deployed service, and the
cleanup deleting registry versions. **And (ADR-176, 2026-12-07):** sign-in mail through the relay with Prudent's templates, DKIM and DMARC passing at
Gmail, and a registration finished from an iPhone (a browser's confirmation was refused, ADR-188). Password recovery was run and **failed** at saving the new password.
**And (ADR-180, 2026-12-08):** password recovery finished from the iPhone, the new password signing in.
**And (ADR-187):** a deploy from a fresh pair of clones that `verify:deploy` passed (2026-12-09), and one first dormancy warning
sent by the service through the relay (2026-12-25).
**And (ADR-192, 2026-12-25):** the deploy of ADR-188, which `verify:deploy` passed, its browser probe included, and, by the owner's
report, a link from a mail that worked in a browser.
**And (2026-12-26):** a deploy at `685ba8e` that `verify:deploy` passed, on which the service started with ADR-193's sender check (section 3).

**Documented by the provider, not tried here:** domain mappings and their region list; the
verification flow; Cloudflare's DNS-only meaning; liens; Supabase's backup policy and default mail
sender; `--version-destroy-ttl`.

**Never done:** the final dormancy warning and the anonymisation by the deployed service; the operator erasure on the deployed service; a notification fired on a device; the expiry and re-signing of a development build
(`docs/native-iphone-build.md`); reading back, on a second device, a record written on the first; whether the hourly Scheduler call keeps the Free
Supabase project awake; a custom domain; a rotation on a live service; a dump or a restore of this database (rehearsed locally only, section 6); a lien;
an undelete; a deployer without Owner.

## 10. Still open

- **The native iPhone build is a procedure, not a task** (ADR-078, `docs/native-iphone-build.md`). It
  has been run by hand; nothing builds, signs or installs one, nothing checks that the build contains
  the deployed origin, and a build is tied to the origin it was compiled for, so moving the origin
  (section 5) means a new build as well as a new bundle. Its signing lapses on a schedule that was not
  observed.
- **The sign-up and recovery mail** (ADR-176, ADR-181, ADR-187, #186): no Outlook mailbox tried (waived by the owner);
  a link confirmed in a browser was refused with 403 until ADR-188 was deployed on 2026-12-25, and the owner reported the same day that the link from a mail worked in a browser;
  its links pass through the relay's tracking redirect, which `docs/privacy-policy.md` says, and the owner amended the issue's criterion accordingly on 2026-12-09: the rewriting is declared and the link still lands on Prudent's origin (ADR-181).
- **Backups (#47)** are not provided by this environment and are not closed by it.

The native JSON serializer requires reflection for generated protobuf messages and enums.
Run `task verify:reflection` before building the server; it checks registration against the
contract. The web build removes Flutter’s reference to its unshipped loader source map so the
browser does not request `flutter.js.map`.
