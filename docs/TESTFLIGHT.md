# Getting Euno onto TestFlight

`codemagic.yaml` builds a signed IPA and uploads it to TestFlight. Apple does not let an API create the app
itself, so a few one-time steps happen in your Apple and Codemagic accounts.

1. **Bundle identifiers.** The project uses `com.euno.Euno`, `com.euno.Euno.Share` and the App Group
   `group.com.euno.app`. If those are taken, choose your own prefix and change it in `project.yml`,
   `Shared/SharedInbox.swift` and `codemagic.yaml`.
2. **Apple Developer → Identifiers:** register both bundle IDs and the App Group; turn on App Groups for both IDs.
3. **App Store Connect → Apps → +:** create the app with the main bundle ID (name "Euno" or your choice).
4. **Codemagic:** add the `jaiten/euno` repository as an app that uses `codemagic.yaml`. Under Team integrations,
   use your App Store Connect API key (the Orbit key works) and set its name in `codemagic.yaml`
   (`integrations.app_store_connect`). Codemagic creates or fetches the signing certificate and profiles.
5. Start the **TestFlight** workflow (or push to `main`). The build appears in TestFlight after Apple processes it.

Before inviting testers, run the release checks in [DEVICE_CHECKLIST.md](DEVICE_CHECKLIST.md) on a real iPhone.
