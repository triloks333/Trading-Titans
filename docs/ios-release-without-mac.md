# Publishing the iOS app from Windows (no Mac)

The iOS build runs on a GitHub Actions macOS runner (`.github/workflows/ios-release.yml`,
using fastlane in `app/ios/fastlane/Fastfile`). Everything you do yourself happens in a
browser or in a Windows terminal. Budget about an hour for the one-time setup.

Bundle ID: `com.kwm.tradingtitans` · App name: **Trading Titans**

---

## 1. Find your Team ID (2 min)

1. Open <https://developer.apple.com/account> and sign in.
2. Scroll to **Membership details**. Copy the 10-character **Team ID** (for example `AB12CD34EF`).
   This becomes the `APPLE_TEAM_ID` secret.

## 2. Register the bundle ID with its capabilities (5 min)

1. Go to <https://developer.apple.com/account/resources/identifiers/list> and click **+**.
2. Choose **App IDs**, then **App**, then **Continue**.
3. Description: `Trading Titans`. Bundle ID: **Explicit**, `com.kwm.tradingtitans`.
4. Under **Capabilities**, tick:
   - **Push Notifications** (Firebase messaging)
   - **Sign in with Apple** (leave it as "Enable as a primary App ID")
5. Click **Continue**, then **Register**.

If the ID already exists, open it and make sure both capabilities are ticked.

> Push notifications through Firebase also need an APNs key. In the same portal, open
> **Keys**, click **+**, tick **Apple Push Notifications service (APNs)**, download the `.p8`,
> then upload it in Firebase console → Project settings → Cloud Messaging → Apple app
> configuration. Without this, the app builds fine but iOS devices get no pushes.

## 3. Create the app record in App Store Connect (5 min)

1. Open <https://appstoreconnect.apple.com/apps>, click **+**, then **New App**.
2. Platform: **iOS**. Name: `Trading Titans` (must be unique on the App Store; add a
   suffix such as "Paper Trading" if it's taken). Primary language: English (U.K.) or
   English (U.S.). Bundle ID: pick `com.kwm.tradingtitans`. SKU: `tradingtitans-ios`.
   User access: Full Access.
3. Click **Create**.

## 4. Create the App Store Connect API key (3 min)

This key lets the GitHub runner create provisioning profiles and upload builds.

1. App Store Connect → **Users and Access** → **Integrations** tab →
   **App Store Connect API** → **Team Keys**. (Accept the terms the first time.)
2. Click **+** (Generate API Key). Name: `GitHub Actions`. Access: **Admin**
   (needed to create provisioning profiles).
3. Click **Download** next to the new key. You get `AuthKey_XXXXXXXXXX.p8`.
   **Apple only lets you download it once**, so keep it somewhere safe.
4. Note the **Key ID** (in the table) and the **Issuer ID** (above the table).

## 5. Create the Apple Distribution certificate on Windows (10 min)

Git for Windows ships `openssl`. Open **Git Bash**, make a private folder and run:

```bash
mkdir -p ~/ios-signing && cd ~/ios-signing

# 1. Private key + certificate request
openssl genrsa -out ios_distribution.key 2048
openssl req -new -key ios_distribution.key -out ios_distribution.csr \
  -subj "/emailAddress=YOUR_APPLE_ID_EMAIL/CN=Kashivwealth Management LLP/C=IN"
```

Then in the browser:

1. <https://developer.apple.com/account/resources/certificates/list> → **+**.
2. Choose **Apple Distribution** → **Continue** → upload `ios_distribution.csr` →
   **Continue** → **Download**. You get `distribution.cer`.
3. Move `distribution.cer` into `~/ios-signing`.

Back in Git Bash:

```bash
# 2. Turn it into a password-protected .p12
openssl x509 -in distribution.cer -inform DER -out distribution.pem -outform PEM
openssl pkcs12 -export -legacy -inkey ios_distribution.key -in distribution.pem \
  -out ios_distribution.p12 -passout pass:CHOOSE_A_PASSWORD
```

If `-legacy` gives "unknown option", your openssl is older: run the same line without `-legacy`.

The certificate is valid for one year. Keep `ios_distribution.key` and the `.p12` private
and never commit them.

## 6. Add the GitHub secrets (5 min)

Open the repo → **Settings** → **Secrets and variables** → **Actions** →
**New repository secret**, and add these six:

| Secret | Value |
|---|---|
| `APPLE_TEAM_ID` | Team ID from step 1 |
| `APP_STORE_CONNECT_KEY_ID` | Key ID from step 4 |
| `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID from step 4 |
| `APP_STORE_CONNECT_API_KEY` | Open the `.p8` in Notepad and paste the whole text, including the `BEGIN`/`END` lines |
| `APPLE_CERTIFICATE_BASE64` | The `.p12` as base64 (command below) |
| `APPLE_CERTIFICATE_PASSWORD` | The password you chose in step 5 |

To copy the `.p12` as base64 in **PowerShell**:

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("$HOME\ios-signing\ios_distribution.p12")) | Set-Clipboard
```

Then paste into the secret value box. The old `APPLE_PROVISIONING_PROFILE_BASE64` and
`KEYCHAIN_PASSWORD` secrets are no longer used; fastlane creates the profile itself.

## 7. Run the build (25–40 min, unattended)

1. Repo → **Actions** → **iOS Build & TestFlight** → **Run workflow**.
2. Pick the branch, leave **Upload the build to TestFlight** ticked, click **Run workflow**.
   Pushing a tag such as `v2.0.6` also starts it.
3. When it's green, the IPA is attached to the run as an artifact, and the build shows up in
   App Store Connect → your app → **TestFlight** after Apple processes it (10–30 min).
   Apple emails you when processing finishes.

The build number is picked automatically (the pubspec number or one above the newest
TestFlight build). Bump `version:` in `app/pubspec.yaml` for each new App Store version,
as you do for Android.

If you later change capabilities on the App ID, run the workflow once with
**Recreate the App Store provisioning profile** ticked.

## 8. Test with TestFlight

1. App Store Connect → app → **TestFlight** → **Internal Testing** → **+** → add yourself
   and anyone on the team. Answer the export compliance question if asked (the app already
   declares standard encryption only, so usually it isn't).
2. Install the **TestFlight** app on an iPhone, accept the invite, install Trading Titans.

No iPhone of your own? A friend's iPhone works through TestFlight, or a real-device cloud
service such as BrowserStack App Live.

## 9. Submit for review (browser, ~45 min the first time)

App Store Connect → your app → **iOS App 1.0** (left sidebar):

1. **Screenshots**: iPhone 6.9" (1320 × 2868 or 1290 × 2796) are required. Take them on an
   iPhone from the TestFlight build. Don't use Android screenshots; reviewers reject
   screenshots that show another platform's UI. The build is iPhone-only, so no iPad
   screenshots are needed.
2. **Promotional text, Description, Keywords**: reuse the Play Store listing.
3. **Support URL**: `https://thetradingtitans.com` (or a support page). **Marketing URL** optional.
4. **Build**: click **Add Build** and pick the TestFlight build.
5. **App Review Information**: add a working **demo login** (email + password) that skips
   OTP, a contact phone and email, and a note such as: *"Trading Titans is an educational
   paper-trading simulator. All money in the app is virtual; no real trades or payments
   happen. The iOS app is free with all features unlocked."*
6. Left sidebar → **App Information**: Category **Finance** (secondary **Education**), age
   rating questionnaire (answer "No" to gambling; simulated trading is not gambling),
   content rights.
7. **App Privacy**: privacy policy URL (`https://thetradingtitans.com/privacy`) and the
   data-collection questionnaire. Declare at least: Contact Info (email, name), Identifiers
   (user ID, device ID for Firebase), Usage Data and Diagnostics (Firebase Analytics,
   Crashlytics, Performance). Mark them "linked to the user" where the account ID is attached.
8. **Pricing and Availability**: Free; choose countries.
9. Back on the version page, click **Add for Review**, then **Submit to App Review**.
   Review usually takes 1–3 days.

---

## Before you submit: things App Review checks for this app

**Paid plans (Guideline 3.1.1).** Pro, Plus Packs and Titan are sold through Razorpay. Apple
requires in-app purchase for digital subscriptions and unlocks sold inside an iOS app, and
also forbids buttons or links that send iOS users to buy elsewhere. The app already hides
the Subscribe screen and the Razorpay checkout on iOS, and this change makes the
`monetization_enabled` flag always off on iOS, so wallet top-ups, plan badges and plan
prices never appear there even when the flag is on for Android. Keep it that way: no
"Upgrade" buttons, prices, or links to the website's pay page in the iOS build. If you want
iOS revenue later, add StoreKit products (the `in_app_purchase` package is already a
dependency). Apple's multiplatform rule (3.1.3(b)) also only lets Android-bought plans unlock
on iOS if the same items can be bought through in-app purchase, so the simplest safe path
today is a fully free iOS app.

**Sign in with Apple (4.8).** The app offers Google sign-in, so Sign in with Apple must be
offered too; it is shown on iOS. In Supabase → Authentication → Providers → Apple, add
`com.kwm.tradingtitans` to the client IDs so native Apple sign-in is accepted. Also make sure
the redirect URLs for Google sign-in (`tradingtitans://...` / `com.kwm.tradingtitans://...`)
are in Supabase's allowed redirect list.

**Account deletion (5.1.1(v)).** Already in Settings; the reviewer may try it on the demo
account, so use a throwaway one.

**Financial apps (5.1.1(ix)).** Apple asks that apps in regulated finance areas be published
by an organization account, not an individual. As a simulator with no real trading it is
usually fine, but publishing under Kashivwealth Management LLP's organization account avoids
the question. Keep the "educational simulator, virtual money" wording clear in the
description and screenshots.

---

## What changed in the repo

- `.github/workflows/ios-release.yml`: rewritten to use fastlane with the API key. It
  creates or downloads the App Store profile itself, picks a free build number, uploads to
  TestFlight and keeps the IPA as a run artifact.
- `app/ios/fastlane/`, `app/ios/Gemfile`: the fastlane lane the workflow runs.
- `app/ios/Podfile`: added, with iOS 15 as the minimum (needed by Firebase and the plugins).
- `app/ios/Runner/Runner.entitlements`: push notifications and Sign in with Apple, which
  were missing; without them pushes and Apple sign-in fail at runtime.
- `Runner.xcodeproj`: minimum iOS 15.0, iPhone only (no iPad screenshots or iPad review),
  entitlements wired in.
- `Info.plist`: declares standard encryption only (skips the export compliance question);
  clearer microphone purpose string.
- `lib/services/app_flags_service.dart`: `monetizationEnabled` is always false on iOS.
