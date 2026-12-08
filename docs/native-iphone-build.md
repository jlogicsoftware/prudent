# A native iPhone build against the persistent environment

**Status: done by the owner on one iPhone, on 2026-10-27, 2026-12-07 and 2026-12-08, against the persistent proof of concept
(`docs/persistent-environment.md`, ADR-078, ADR-176, ADR-180, jlogicsoftware/prudent#155).** This is the procedure that
worked, what it showed, and — as plainly — what it did not. It holds **no environment fact** (ADR-021):
`SERVICE_URL`, `GCP_PROJECT`, `GCP_REGION`, `SERVICE_NAME`, `DEVICE_ID` and `TEAM_ID` below are
placeholders. The persistent environment's own values are in `deploy/persistent.env` (ADR-131); the device
and the team are in Xcode and on the phone.

## What a native build is here

The client's configuration is compile-time (`ZEN_ENV`, `ZEN_PLATFORM`, `ZEN_API_URL`,
`ZEN_AUTH_REDIRECT_URI`). A build for a phone therefore **contains the server's origin**: there is no
setting to change afterwards, and a build made against the wrong origin is rebuilt, not reconfigured.
No `task` target builds, signs or installs one; the steps below call `flutter` and `xcrun` directly,
which the repository's rule allows (`task` triggers native tools, it never replaces them) but means
there is nothing to keep the steps honest. They are written down here for that reason.

The sign-in mail's link returns to the installed app through `prudent://auth-callback`. That scheme is
declared in `client/ios/Runner/Info.plist` (`CFBundleURLTypes`) and read by `app_links`; Supabase must
list it among its Redirect URLs (`docs/persistent-environment.md`, section 3), or the link opens the
wrong page and nothing says so.

## Before the first build

- **Xcode, with the Apple ID signed in** (Xcode → Settings → Accounts) and the team set on the Runner
  target (`DEVELOPMENT_TEAM` is already in `client/ios/Runner.xcodeproj`, with automatic signing and the
  bundle id `com.jlogicsoftware.prudent`). An Apple Development certificate must be in the login
  keychain: `security find-identity -v -p codesigning`.
- **The phone** is paired with the Mac and visible to `flutter devices` (a wireless pairing was enough),
  and **Developer Mode** is on (Settings → Privacy & Security; it restarts the phone).
- **The service answers.** For the persistent environment `SERVICE_URL` is `WEB_API_URL` in
  `deploy/persistent.env`; for any other, `gcloud run services describe SERVICE_NAME --project=GCP_PROJECT
  --region=GCP_REGION --format='value(status.url)'` gives it. `curl "$SERVICE_URL/api/v1/health"` should
  answer 200.

## Build, install, launch

From the repository root, for the persistent environment:

```sh
SERVICE_URL=$(sed -n 's/^WEB_API_URL=//p' deploy/persistent.env)

cd client
flutter build ios --release \
  --dart-define=ZEN_ENV=prd --dart-define=ZEN_PLATFORM=ios \
  --dart-define=ZEN_API_URL="$SERVICE_URL" \
  --dart-define=ZEN_AUTH_REDIRECT_URI=prudent://auth-callback

flutter install -d DEVICE_ID --release
xcrun devicectl device process launch --device DEVICE_ID com.jlogicsoftware.prudent
```

`flutter devices` lists `DEVICE_ID`. The Xcode build took about 45 seconds on the run that worked.
`flutter install` uninstalls the old version before installing the new one (its output says so); whether a
sign-in survives that has not been observed.

- **`--release`, not debug.** A debug build of a Flutter app cannot be started from the home screen on a
  recent iOS; release (or profile) can. This is Flutter's documented behaviour, and it is why the steps
  never use `flutter run` without it.
- **The origin is in the build.** `task build:web` searches the web bundle for the host and fails if it is
  missing; nothing does that for the iOS build, so the only evidence is that the app reached the server. If sign-in fails
  with a network error, rebuild before suspecting the server.
- **The first launch is refused** with "invalid code signature, inadequate entitlements or its profile
  has not been explicitly trusted" until the developer profile is trusted on the phone: Settings →
  General → VPN & Device Management → the Apple Development entry → Trust. That is the expected first-run
  step for a build signed with your own certificate, not a defect.

## What went wrong on the way, and what it meant

| What was seen | Cause | Fix |
|---|---|---|
| `Error: could not code sign the application` with `Unable to log in with account … The login details … were rejected` (or, on 2026-12-07, `No Accounts: Add a new account in Accounts settings`) and `No profiles for 'com.jlogicsoftware.prudent' were found` | Xcode's Apple ID session had expired; with it gone, automatic signing cannot create the provisioning profile, although the certificate is still in the keychain | Sign in again in Xcode → Settings → Accounts. It is interactive and cannot be scripted or retried |
| `Flutter` writes `client/ios/Podfile` (or `client/macos/Podfile`) back, or `task verify:swiftpm` fails | A plugin that was added or updated has no Swift package, so Flutter fell back to CocoaPods for it. The runners carry no CocoaPods integration (ADR-083), so that is a second build description arriving unannounced | Find the plugin (`flutter build ios` names it) and use a version or an alternative that ships a Swift package; do not commit the Podfile. `pod install` is never part of building Prudent |
| `git status` shows `client/ios/Runner.xcodeproj/project.pbxproj` and `Runner.xcscheme` modified after the build | The toolchain (Xcode 27.1) rewrote the project file: `objectVersion` 54 to 60 and a reordered package reference | **Not part of this work, and not committed.** Decide on it separately; `git checkout -- client/ios` discards it |

## What this showed (2026-10-27, one iPhone, iOS 26.6)

Observed by the owner on the installed build, against the persistent environment:

- **Registration and the mail return.** A new user registered; the confirmation mail arrived; the link
  first opened in the browser, which offered to open Prudent, and the app opened normally and **signed the
  user in immediately**. `prudent://auth-callback` therefore works end to end on a device, which was the
  open question in `docs/persistent-environment.md`.
- **Signing in with an existing user** worked, before that.
- **The signed-in screens load.** The overview showed a balance; Settings opened; the language was
  changed, with all three offered (`en`, `uk`, `pl`); a new account was created and one expense recorded
  on it, and it appeared in the balance. That is an authenticated read and write of Prudent messages on a
  native binary against the deployed service, once, by hand.

## What it did not show

- **The mail was not good** on that day: almost empty, from Supabase's built-in sender, its link naming the Supabase project's host (ADR-079).
  What replaced it is below.
- **No notification has been seen to fire.** A plan's reminder could not be switched on in the UI then;
  the plan form does it since ADR-152, and that form has not been tried on an iPhone.
- **Both transports, as an automated check, are still unproven** (#159). The above was a person using the
  app; it is not `verify:deploy` reading a Prudent message as a signed-in user.
- **The deployed service was older than `main`** on 2026-10-27: it predated the privacy export and
  erasure, the readiness probe and the dormancy mail, so Settings → "Privacy and data" was not tried. It
  has been redeployed since, and "Delete my data" removed a throwaway user there once, from the web app
  (2026-12-07, ADR-173).
- **Re-signing was not observed.** What kind of Apple Developer account the team is was not recorded here.
  Apple's documented limits are that a build signed through a free Apple ID stops launching after 7 days
  and must be installed again with the steps above, while a paid account's development profile lasts
  longer. Which applies, and when this build stops launching, is unknown until it happens.
- **One device, one iOS version, one Mac.** Nothing was run on an iPad, on a second iPhone, or on a
  Mac other than the owner's.
- **No distribution.** This is a development install on a registered device. TestFlight and the App Store
  are not set up, and not part of #155.

## Sign-up and recovery mail on the phone (2026-12-07, iOS 27.2.1)

A fresh release build of `19e33d2` (jZen `26522c5`), with the owner's uncommitted `client/pubspec.lock` (`app_links` 7.2.2, committed 7.2.1).
Reported by the owner (ADR-176, jlogicsoftware/prudent#188):

- Both mails, registration and recovery, arrived in the Inbox. The link goes through the relay's redirect and opens **Prudent's own page** in the
  browser; **Continue** offers to open Prudent, and the app opens signed in.
- **Registration finishes. Recovery does not:** on "Choose a new password", **Save password** answers "Please confirm your current password."
  (jZenDev/jZen#357).
- Not checked: that no address along the way names `supabase.co` (none was reported), and what a restart of the app shows after the refusal.

## Password recovery on the phone (2026-12-08)

A fresh release build of `bfdd068` (jZen `9aa2fba`), with the committed `client/pubspec.lock`, against the service deployed from the same commit.
Reported by the owner (ADR-180, jlogicsoftware/prudent#188):

- **Recovery finishes:** the mail, **Continue**, a new password in the app, then signing out and in with it.
- The report was that it worked; what each screen showed was not described, and which language the **Continue** page was in was not recorded.
- No address naming `supabase.co` was reported, though nobody examined each address on the way. `task verify:mail-templates` pins the repository's
  templates to Prudent's own origin; the relay then rewrites the link in the delivered mail (ADR-176).

## After the user is deleted from Supabase

Deleting a user in the Supabase dashboard (Authentication → Users) does **not** delete Prudent's rows
for them; the signed-in erasure routes do (ADR-075), and so does the operator route (ADR-074). A person
already deleted there cannot sign in, so use `POST /api/v1/admin/privacy/users/{userId}/erase` with an
`admin` session. The deployed service has that route since its redeploy (ADR-173), where it has **not yet
been run**.

On 2026-10-27, before the redeploy, the rows of a throwaway test user were removed by hand once with a SQL
script, which is deliberately **not** kept here: the order is `PrudentDataEraser`'s, a table added later
would be missing from a copy, and `PrivacyCoverageTest` is what notices that.
