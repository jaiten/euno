# Afterword AI server

A tiny serverless function that lets the app use Google's Gemini without anyone entering an API key.
The app sends a reflection request here; the server checks it, applies usage limits, and forwards it
to Gemini with **your** key. Nothing is stored, and only the status code and timing are logged.

```
server/
  api/v1/chat/completions.js   POST: the OpenAI-compatible endpoint the app calls
  api/health.js                GET: shows whether the key, token and shared limits are set up
  lib/proxy.js                 checks, limits, forwarding (tested in test/)
  dev.js                       run it locally: node dev.js
```

## Deploy to Vercel (free Hobby plan)

1. Get a Gemini API key at https://aistudio.google.com/apikey.
2. Make an app token, any long random string: `openssl rand -hex 24`.
3. From this folder:
   ```
   npx vercel login
   npx vercel link        # create a project, e.g. "afterword-ai"
   npx vercel env add GEMINI_API_KEY production
   npx vercel env add AFTERWORD_APP_TOKEN production
   npx vercel deploy --prod
   ```
4. Open `https://<project>.vercel.app/api/health`; it should say `"ok": true`.
5. In the app repo's `Signing.local.xcconfig` (gitignored):
   ```
   AFTERWORD_AI_HOST = <project>.vercel.app
   AFTERWORD_AI_TOKEN = <the same app token>
   ```
   Builds made after that use Afterword AI by default, with nothing to set up on the phone.

Afterword's own server is the `euno-ai` project, live at `euno-ai-two.vercel.app`. It's connected to this
GitHub repo with **Root Directory** set to `server`, so every push to `main` that changes this folder
deploys to production by itself. Pushes that don't touch `server/` are skipped
(Ignored Build Step: `git diff --quiet HEAD^ HEAD -- .`). Changing an environment variable still
needs a redeploy: `npx vercel redeploy <latest deployment URL>`. Its secrets were saved before the app
was renamed, as `EUNO_APP_TOKEN` and `EUNO_MODEL`; the server reads any `EUNO_*` name as the matching
`AFTERWORD_*` one, so they keep working.

Optional, recommended before inviting others: add **Upstash Redis** from the Vercel Marketplace
(free tier) to the project. It sets `KV_REST_API_URL` and `KV_REST_API_TOKEN`, and usage limits then
hold across all server instances instead of per instance.

## Limits and settings (environment variables)

| Variable | Default | Meaning |
| --- | --- | --- |
| `GEMINI_API_KEY` | required | Your Gemini key (or `UPSTREAM_API_KEY` for another OpenAI-compatible provider) |
| `AFTERWORD_APP_TOKEN` | none | Requests must carry it; keeps casual callers out |
| `AFTERWORD_MODEL` | none | Tried first, ahead of the built-in quick models (`gemini-flash-lite-latest` and `gemini-3.1-flash-lite`), which take turns because each has its own free allowance |
| `AFTERWORD_FALLBACK_MODEL` | `gemini-flash-latest,gemini-3.6-flash` | Slow backups, used only when the quick ones cannot answer. Empty turns them off |
| `UPSTREAM_BASE_URL` | Gemini's OpenAI endpoint | Point at Groq, OpenRouter, etc. instead |
| `AFTERWORD_PER_INSTALL_HOURLY` / `_DAILY` | 40 / 300 | Requests per app install |
| `AFTERWORD_PER_IP_HOURLY` | 120 | Requests per network address |
| `AFTERWORD_GLOBAL_DAILY` | 2000 | All requests per day: caps your cost |

The server only accepts up to 4 messages and 80,000 characters, forces the model, and caps output at
4,000 tokens, so it can't be used as a general-purpose free AI endpoint.

## Things to know

- **Cost.** Gemini's free tier is enough for you and a few testers. Its data may be used by Google
  to improve products and read by reviewers. With a paid key (billing on), it isn't, and limits are
  much higher; Flash costs a fraction of a cent per reflection. Use a paid key before a public release.
- **The app token isn't a real secret**: it ships inside the app. Limits are what protect your bill.
  For a public release, add App Attest so only genuine copies of the app are served.
- **Privacy.** With Afterword AI on, App Store Connect's App Privacy should list "Other User Content" sent
  for app functionality (not linked to identity, not used for tracking), and your privacy policy
  should name Google as the processor.

## Test

```
npm test
```
