# Getting Afterword onto TestFlight

Everything Apple needs is in the project already: app icon, privacy manifests, export-compliance
answer (`ITSAppUsesNonExemptEncryption = NO`), version numbers, and an upload script. What's left
needs your Apple account.

## One-time setup

1. **Join the Apple Developer Program** (US$99/year) at developer.apple.com/programs. TestFlight
   isn't available on a free account.
2. **Sign in to Xcode** with that Apple ID: Xcode → Settings → Accounts → +.
3. **Find your Team ID**: developer.apple.com/account → Membership details (10 characters, e.g. `ABCDE12345`).
4. **Pick your own identifiers.** `com.afterword.*` belongs to no one you control, so create
   `Signing.local.xcconfig` in the repo root (it's gitignored):

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   AFTERWORD_BUNDLE_ID = com.yourname.afterword
   AFTERWORD_APP_GROUP = group.com.yourname.afterword
   ```

   These feed both the app and the share extension (bundle IDs, App Group entitlements, and the
   group the code reads), so there's nothing else to change. Xcode registers the IDs and App Group
   for you on the first archive (`-allowProvisioningUpdates`).
5. **Create the app record**: appstoreconnect.apple.com → Apps → + → New App. Platform iOS, name
   "Afterword" (or another if taken), bundle ID = your `AFTERWORD_BUNDLE_ID`, SKU anything (e.g. `afterword`).
   If the bundle ID isn't in the list yet, run step "Upload" once with `--no-upload` first, or
   register it at developer.apple.com → Identifiers.

## Upload a build

```bash
scripts/testflight.sh
```

It generates the project, archives with a fresh build number (a timestamp), and uploads. To check
the archive without uploading: `scripts/testflight.sh --no-upload`. On a CI machine without an
Xcode account, set `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH` (an App Store Connect API key,
Users and Access → Integrations).

Bump `MARKETING_VERSION` in `Signing.xcconfig` (1.0 → 1.1) when you start a new version.

## Testing

- **Internal testers** (you and up to 100 people on your App Store Connect team): App Store
  Connect → your app → TestFlight → Internal Testing → add yourself. Builds are available as soon
  as processing finishes. Install the TestFlight app on your iPhone and accept the invite.
- **External testers** (anyone with a link): need a short Beta App Review the first time. Fill in
  Test Information (what to test, a contact email) and the privacy policy URL.

## App Privacy answers

App Store Connect asks what data the app collects. With the default setup the answer is **Data Not Collected**:
audio, transcripts and reflections never leave the device (speech recognition and Afterword's
reflection both run on-device; there are no analytics or servers). This matches
`Privacy/App/PrivacyInfo.xcprivacy`.

Afterword AI (the hosted model in `server/`) is on by default in builds that set `AFTERWORD_AI_HOST`.
Transcripts, memories and related-note summaries then go through Afterword's server to Google Gemini.
For a public release, list "Other User Content" (app functionality, not linked, no tracking) in
App Privacy, use a paid Gemini key, and name Google in the privacy policy. See server/README.md.

People can also choose their own model in AI Model & Memory. When it's on, transcripts, memories and related-note summaries go to the provider they
chose. For a private TestFlight build for yourself this needs nothing extra. Before a public
release, describe this in the privacy policy, and if Afterword ever ships its own key or server,
App Privacy must list User Content (Other User Content) as collected but not linked or tracked.

## Notes for review

Afterword's reflection is a wellbeing feature, not medical advice. It says so in the app, doesn't
diagnose, and shows crisis resources (988) when a note mentions self-harm. Mention this in the
review notes for external testing.

Then work through [DEVICE_CHECKLIST.md](DEVICE_CHECKLIST.md) on a real iPhone: speech
recognition and Apple Intelligence don't fully work in the Simulator.
