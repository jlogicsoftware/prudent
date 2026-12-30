# Prudent — privacy policy

Prudent is a minimalist personal-finance application. This page says what it keeps about you,
where, for how long, and how to get a copy of it or have it deleted. It is written to be true of the
code in this repository; the tests named at the end are what keep it true.

**This page is the server-connected app's.** Prudent Local, which has no server and no account, has
a statement of its own: [`privacy-policy-local.md`](privacy-policy-local.md) (ADR-128).

**Who "the operator" is.** Prudent is software, and each deployment of it is run by someone — the
person or organisation whose server your app talks to. That is the party responsible for your data
and the one to contact about it. This repository does not name one, because it describes the
software and not any deployment of it (ADR-021).

## What Prudent keeps

On the server, for each person:

| What | Why |
|---|---|
| The email address you sign in with, and — if ever set — a display name and a nickname | To identify you, to send the account emails (confirmation and password recovery, sent by the identity provider through the mail relay) and, if your account goes unused, the two warnings described under "How long it is kept" |
| Your language | To show the app, and write account emails and those warnings, in it |
| When you last signed in, and when each warning was sent | To run the schedule under "How long it is kept" |
| Your accounts and their currencies, categories, records (title, payee, note, amount, date, and, for a record that came from a bank statement import, a fingerprint of the statement row: a code computed from the row's date, amount and text. It is not anonymous, because someone who can read the stored value and guesses a row's content can confirm the guess; it is held only on your own records, is not shown to you and not in "Copy my data", and is deleted with the record and by "Delete my data"), transfers and balance corrections | The application: this is what it is for |
| Optionally, the bank account number you enter for an account. It is stored as typed apart from spacing, capitals and a leading "PL" on a 26-digit number (plaintext, not a fingerprint), on the account itself, visible only to you, included in "Copy my data", and deleted with the account and by "Delete my data". An archived account keeps it, and it stays unavailable to your other accounts until you clear or change it | To check that a bank statement is being imported into the account it belongs to, and to recognise a transfer between your own accounts |
| Your plans and their occurrences, reminder settings and whether you have read a reminder | Planned and recurring transactions |
| Your budgets, carry-over resets and goals, and the history of money set aside for goals | Budgets and goals |
| Your settings (main currency) | Display |
| A one-way hash of the network (IP) address a sign-up, sign-in, password or session request came from, with a count of such requests. It is not anonymous: the address can be recovered from it by trying every one. It is kept for about two days, is not in "Copy my data", and "Delete my data" does not remove it; it expires on its own. While the server runs it also holds the address itself in memory, to limit bursts of requests, and the hosting provider's request logs record the address of each request, for about 30 days on the persistent proof of concept | To slow down password guessing and abuse |
| While you review a bank statement import: the rows read from it (dates, amounts, descriptions, counterparties), the category and the free-text note you give a row, the default categories you choose for the session, a fingerprint of the statement's own account number (when the format has one), and a fingerprint of each row (a code computed from its content, not anonymous, used to recognise a row you have already imported), and a short record of the session. The uploaded file itself is never kept. The rows (with your categories and notes), the default categories and the fingerprints are deleted when you confirm or discard the import, or when it expires 24 hours after the upload (so your notes and categories on rows are held for at most that long) (an expired import is deleted when you next open it, or by a cleanup that runs about every hour, so deletion can follow expiry by up to about an hour). The short session record (its state, how many rows it held, how many records its commit wrote and how many rows it found already imported, the format, the chosen account, timestamps; no row content) is kept until your data is erased | Showing you what would be imported before anything is written |

On your device: your sign-in session, the reminder notifications the app has scheduled (their text
carries no amount), one flag recording that the notification permission was already asked for, and
one word recording whether you have started or hidden the "Getting started" guide. When you
sign out, or someone else signs in while you are still signed in, the app cancels the reminders it
had scheduled on that device. If your session ran out while the app was closed, they stay until
someone signs in.

**What Prudent does not do.** The app has no analytics, no advertising and no tracking, and talks to
one server and nothing else. Your data is not sold, shared, or sent to anyone other than the
infrastructure that runs it (below). **Email is the one exception to "no tracking":** a mail relay may
replace the links in an email with its own addresses and record that you opened the message or clicked
a link.

## Where it is processed

The operator's deployment: a server and a Postgres database, Supabase for sign-in, and a mail relay
that sends every account email: sign-up confirmation, password recovery and the two unused-account
warnings. The relay sees your sign-in address and the text of those emails, including the one-time link
in a confirmation or recovery email, and keeps whatever record of sent mail its own terms say. On the
persistent proof of concept the relay is Brevo: each link goes through Brevo's address before you reach
Prudent, so Brevo learns when you click, and it may record that you opened the message. Those are the
only processors.

## How long it is kept

**Until you delete it — or until you have not signed in for about a year and have been warned twice.**

The schedule is counted from your last sign-in. The windows are the framework's own, which Prudent
does not change:

| When | What happens |
|---|---|
| **330 days** after your last sign-in | A first warning email to the address you sign in with: your data will be deleted in 30 days unless you sign in |
| **23 days** after the first warning | A final warning: 7 days left |
| **7 days** after the final warning | The account is anonymised and **everything Prudent holds for it is deleted** — the same thing "Delete my data" does (below) |

**Signing in at any point before the last step cancels all of it** and starts the count again. The
check runs once a day, so each step can come up to a day after its date.

Two things about the warnings, so that nobody is surprised by either:

- **They are sent in your language** (English, Ukrainian or Polish) and carry your sign-in address,
  the number of days left and a link to the app. Nothing from your accounts, records, budgets or
  goals is in them, and the operator's logs name you by an internal id and never by address.
- **A warning counts only when the operator's mail relay accepted it.** If it could not be sent —
  the relay is down, your address is refused — the account does not move to the next step and its
  data is kept until a warning can be sent. So an account whose address no longer receives mail is
  not deleted by this route. The relay accepting a message is the most Prudent can know: it does not
  see a message later bounce, be filtered as spam or go unread. "Warned" here means "sent", not
  "read".

This route does not remove your sign-in with the identity provider; see "What deletion does not
remove".

## Your copy

**Settings → Privacy and data → Copy my data** puts everything above, except what is said of your network address, on your clipboard as readable
JSON — paste it into any text editor. It is complete, not what the screens happen to show: archived
categories and goals, skipped occurrences and revoked carry-over resets are in it. Money is in
minor units (`1234` is 12.34), exactly as the API spells it. Balances, budget summaries, goal progress
and analytics are not in it because they are calculated from the rest on every read.

The same document is `GET /api/v1/privacy/export` for anyone who would rather call the API; it is
never cached.

**Settings → Privacy and data → Save to a file** writes the same document to a file you choose
(iOS, Android, macOS, Windows, Linux and the web, where the browser decides where it goes). So far
saving to a file has been tried on a Mac only, with a test version of the app and made-up data. It
has not yet been tried on a real phone, on a Windows or Linux computer, or in the app in a web
browser. In a web browser the app says the file was handed to your browser's downloads. The browser
does not tell the app whether it kept the file, so look in your downloads before you save again, or
you may collect several unencrypted copies. **The file is not encrypted:** it holds all
of your finances in plain text, so keep it somewhere private and delete it when you have used it. The
document also carries, for each record a statement import wrote, that record's import key — a
fingerprint (a digest) and a number that let Prudent recognise the same statement row again after you
move your data elsewhere. It is never the statement's text. The clipboard copy is shared with other
apps and, on some devices, with your other devices.

**Temporary copies on a phone.** To hand the app a statement you pick, an iPhone, iPad or Android
device writes an unencrypted copy of it in the app's own storage, and saving to a file on an iPhone
or iPad writes the document there for the save sheet. The copy of a statement is deleted once it has
been read, refused or failed to read, the copy made for a save when the sheet closes, and anything
left over at the next launch (including what an earlier version of the app left). A deletion can
fail; it is then tried again at the next pick or launch. A statement or a
saved file of your own is never deleted. Picking and saving have been seen only with a test app and
made-up files on an iPhone simulator and an Android emulator, the removal at launch also with this app
on the emulator, and none of it on a real device (ADR-138).

## Deleting it

**Settings → Privacy and data → Delete my data.** You are asked to type your email address, then:

- every account, category, record, plan, budget, goal and the history around them is deleted, in
  one step that either completes or changes nothing;
- your profile row is kept but anonymised — the address becomes an unroutable placeholder and the
  name is cleared — the same state the dormancy erasure leaves;
- your sign-in with the identity provider is deleted: Supabase holds your email address and password
  hash in its own table, and the server deletes that record in the same step, so the same address and
  password no longer open an account. If Supabase does not confirm the deletion, **nothing at all is
  deleted** and you are told so; try again later;
- the reminder notifications on that device are cancelled and you are signed out.

It cannot be undone. Copy your data first if you want to keep it.

### What deletion does not remove — read this

- **Your sign-in, if your data was deleted for dormancy.** The schedule under "How long it is kept"
  deletes your Prudent data and anonymises your profile, but does not yet delete the Supabase record.
  The operator deletes it by hand. Until they do, signing in with it starts an empty account.
- **What Supabase itself keeps after deleting a user** — its own logs and backups — is set by
  Supabase, not by Prudent.
- **Backups.** A deployment that takes database backups keeps your data in the ones taken before you
  deleted it, until they expire. The persistent proof-of-concept environment has none today
  (ADR-068); the operator defines retention when it does (#47), and that period is how long an
  erased person's data can still exist in one.
- **A copy you made.** What you copied to your clipboard or saved to a file (unencrypted) is yours to handle.

### If you cannot sign in

The in-app route needs a session, so a person who cannot sign in asks the operator instead. On a
request the operator erases that person's Prudent data by their user id, without their session: the
same deletion, in one transaction, as the in-app route: the profile is anonymised the same way and the
sign-in record at Supabase is deleted with it. Only an administrator of the service can do it — anyone
else, signed in or not, is refused. The operator finds your user id from the address you give, in the
sign-in record. If you do not ask, the data is deleted on the schedule under "How long it is kept" — if the warnings can reach the address
on the account.

## For the operator

- Dormancy erasure runs only if **both** halves are in place: the Cloud Scheduler entry that drives
  the daily job, and a working mail relay (`SMTP_HOST`, `SMTP_FROM`, `SMTP_USERNAME`,
  `SMTP_PASSWORD`). Without the relay nothing is ever warned, so nothing ever expires, and nothing
  else says so. `task verify:deploy` fails when either is missing from the running service. It does
  **not** prove that the relay authenticates or that a message reaches an inbox: the first real
  warning is the first proof. Verify the sender domain with the relay (SPF and DKIM), or the warnings
  are accepted and then filtered.
- The relay is a processor of the addresses it sends to; keep it in the list you give people who ask.
- An account the identity table marks as premium is never touched by the cycle. Prudent never sets
  that flag.
- Both erasure routes delete the person's Supabase user with `SUPABASE_SECRET_KEY`, a secret
  given to the serving container alone; a service without it does not start, and `task verify:deploy`
  fails when it is unbound. A 503 from either route means Supabase did not delete the record and
  nothing was erased. Dormancy erasure does **not** delete it yet: delete that user in the Supabase
  dashboard (Authentication → Users).
- For a person who cannot sign in, erase their Prudent data yourself:
  `POST /api/v1/admin/privacy/users/{userId}/erase` as a signed-in user whose `users.role` is
  `admin` (`docs/persistent-environment.md` shows the call). It refuses everyone else (401 without a
  session, 403 for any other role), answers 404 for an id Prudent holds nothing under, and refuses
  your own id. It logs the opaque id and the row counts, nothing else. Repeating it is harmless, also
  when the Supabase user is already gone.
- This policy and the code move together: a table added with a `user_id` fails the privacy test
  suite until it is both exported and erased (see below).

## What proves this

`server/src/test/java/prudent/privacy/`:

- `PrivacyCoverageTest` finds every table with a `user_id` column **from the database's own schema**
  and requires each to be seeded, to appear in the export, and to be empty after an erasure — and
  requires another user's rows in those tables to be untouched. A table added tomorrow fails it until
  the exporter and the eraser know about it.
- `PrivacyExportTest` — readable JSON in both transports, rows in every lifecycle state, nothing of
  another user's, no caching.
- `PrivacyErasureTest` — the typed-address confirmation, that a refusal deletes nothing, that other
  users are untouched, and that the anonymised profile is one the framework itself recognises.
- `OperatorErasureTest` — the operator route: only an admin may call it (anonymous 401, an ordinary
  user 403, nothing deleted), every table with a `user_id` is empty for the person afterwards and the
  operator's and everyone else's rows are untouched, the profile is one the framework recognises as
  anonymised, the operator cannot erase themselves, an unknown id is 404, and the log line names the
  ids and counts and no address or name.
- `SignInRecordErasureTest` — both routes send Supabase the deletion of the person's sign-in record
  with the secret key; a record already gone is success; any other answer (a wrong key,
  Supabase down) is a 503 with every row and the profile left as they were, and a retry then succeeds;
  a refused confirmation, an unknown id and the operator's own id never reach Supabase; the key never
  reaches a log line. `SignInRecordUnreachableTest` does the same for a Supabase that cannot be reached,
  and `SupabaseKeysTest` shows a serving production process refuses to start without the right kind of key.
- `PrudentRetentionCleanupTest` — Prudent's cascade when the framework anonymises an account, driven
  through the framework's own anonymisation.
- `PrivacyDormancyErasureTest` — the schedule above, end to end: a dormant account is sent the first
  warning, then the final one, then anonymised, and afterwards no table with a `user_id` holds a row
  for it while another user's rows are untouched; signing in cancels it; the warning is in the
  account's language and carries nothing from the ledger; and the windows this page states are the
  ones the framework is configured with.
- `PrivacyDormancyUnreachableMailerTest` — with a relay that always fails, no warning is stamped,
  no account advances however often the job runs, nothing is erased, and the failure is logged
  against the account's id and never its address.

`client/test/privacy_actions_test.dart` and `privacy_screen_test.dart` cover the app's side.
`client/integration_test/e2e_test.dart` (`task test:e2e`, against a real local Supabase) registers a
person, erases them and requires that the same address and password are then refused at sign-in.

*Changes to this policy are changes to this file; its history is in Git.*
