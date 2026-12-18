// Afterword AI proxy: checks and trims each request, applies usage limits, and forwards it to the model
// with Afterword's own key. Request and reply bodies are never logged or stored.

import { timingSafeEqual } from "node:crypto";

const DEFAULTS = {
  upstream: "https://generativelanguage.googleapis.com/v1beta/openai",
  model: "gemini-flash-lite-latest",
  // When the main model is overloaded (Gemini's 503s come in spells), the next attempt goes to this one:
  // a different model with its own capacity and its own free-tier limits.
  fallbackModel: "gemini-flash-latest",
  // Generous while there's a single user working through a backlog; Gemini's own free-tier limits
  // (requests per minute and per day) are the real ceiling, and the app backs off when it says so.
  perInstallHourly: 1000,
  perInstallDaily: 5000,
  perIPHourly: 1500,
  globalDaily: 8000,
};

const MAX_BODY_BYTES = 120_000;
// A request with a recording attached: ~3 minutes of 8 kHz WAV, base64, inside Vercel's 4.5 MB body limit.
const MAX_AUDIO_BODY_BYTES = 4_400_000;
const MAX_AUDIO_CHARS = 4_200_000;
const AUDIO_FORMATS = new Set(["wav", "mp3"]);
const BASE64 = /^[A-Za-z0-9+/]+={0,2}$/;
// Every attempt must fit inside the function's 60-second limit.
const ATTEMPT_TIMEOUT_MS = 27_000;
const DEADLINE_MS = 55_000;
const ATTEMPTS = 3;
const PAUSES_MS = [1_000, 2_500];
const MAX_MESSAGES = 4;
const MAX_CHARS = 80_000;
const MAX_TOKENS = 4_000;
const EFFORTS = new Set(["minimal", "low", "medium", "high"]);
const ROLES = new Set(["system", "user", "assistant"]);
const INSTALL_ID = /^[0-9A-Fa-f-]{36}$/;

/**
 * Settings, with the names used before the rename (EUNO_*) still honoured, so a deployment whose
 * secrets were saved under the old names keeps working.
 */
export function settings(env) {
  const out = { ...env };
  for (const [key, value] of Object.entries(env)) {
    if (key.startsWith("EUNO_")) out[`AFTERWORD_${key.slice(5)}`] ??= value;
  }
  return out;
}

function error(status, message, headers = {}) {
  return Response.json({ error: { message } }, { status, headers });
}

function number(value, fallback) {
  const n = Number(value);
  return Number.isFinite(n) && n > 0 ? n : fallback;
}

function sameSecret(a, b) {
  const x = Buffer.from(String(a ?? "")), y = Buffer.from(String(b ?? ""));
  return x.length === y.length && timingSafeEqual(x, y);
}

/** Keeps only the fields the app sends, within limits. Returns { body } or { error }. */
export function sanitize(input, model) {
  if (!input || typeof input !== "object" || Array.isArray(input)) return { error: "The request isn't a JSON object." };
  const { messages } = input;
  if (!Array.isArray(messages) || messages.length === 0 || messages.length > MAX_MESSAGES) {
    return { error: `Send between 1 and ${MAX_MESSAGES} messages.` };
  }
  let chars = 0, audioParts = 0;
  const cleaned = [];
  for (const m of messages) {
    if (!m || !ROLES.has(m.role)) return { error: "Each message needs a role and text content." };
    if (typeof m.content === "string") {
      chars += m.content.length;
      cleaned.push({ role: m.role, content: m.content });
      continue;
    }
    // A user message may carry text parts and one recording.
    if (m.role !== "user" || !Array.isArray(m.content) || m.content.length === 0 || m.content.length > 4) {
      return { error: "Each message needs a role and text content." };
    }
    const parts = [];
    for (const part of m.content) {
      if (part?.type === "text" && typeof part.text === "string") {
        chars += part.text.length;
        parts.push({ type: "text", text: part.text });
      } else if (part?.type === "input_audio" && typeof part.input_audio?.data === "string" && AUDIO_FORMATS.has(part.input_audio.format)) {
        audioParts += 1;
        const data = part.input_audio.data;
        if (audioParts > 1 || data.length > MAX_AUDIO_CHARS || !BASE64.test(data)) return { error: "Send at most one short recording." };
        parts.push({ type: "input_audio", input_audio: { data, format: part.input_audio.format } });
      } else {
        return { error: "Each message needs a role and text content." };
      }
    }
    cleaned.push({ role: m.role, content: parts });
  }
  if (chars > MAX_CHARS) return { error: "This note is too long for Afterword AI." };

  const body = {
    model,
    messages: cleaned,
    max_completion_tokens: Math.min(Math.floor(number(input.max_completion_tokens ?? input.max_tokens, 2_000)), MAX_TOKENS),
    temperature: Math.min(Math.max(Number.isFinite(input.temperature) ? input.temperature : 0.6, 0), 1.2),
  };
  if (input.response_format?.type === "json_object") body.response_format = { type: "json_object" };
  if (EFFORTS.has(input.reasoning_effort)) body.reasoning_effort = input.reasoning_effort;
  return { body };
}

/** Fixed-window counters. Uses Redis (Upstash / Vercel KV) when configured so limits hold across instances. */
export function makeLimiter(env, fetchImpl = fetch) {
  const url = env.KV_REST_API_URL || env.UPSTASH_REDIS_REST_URL;
  const token = env.KV_REST_API_TOKEN || env.UPSTASH_REDIS_REST_TOKEN;
  if (url && token) {
    return {
      shared: true,
      async hit(key, windowSeconds) {
        const response = await fetchImpl(`${url.replace(/\/$/, "")}/pipeline`, {
          method: "POST",
          headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
          body: JSON.stringify([["INCR", key], ["EXPIRE", key, String(windowSeconds), "NX"]]),
        });
        if (!response.ok) throw new Error(`limit store ${response.status}`);
        const [count] = await response.json();
        return Number(count?.result ?? 0);
      },
    };
  }
  const counts = new Map();
  return {
    shared: false,
    async hit(key) {
      const n = (counts.get(key) ?? 0) + 1;
      counts.set(key, n);
      if (counts.size > 50_000) counts.clear();
      return n;
    },
  };
}

let defaultLimiter;

/**
 * Handles one chat request. `deps` lets tests replace the network, the limiter and the clock.
 */
export async function handle(request, rawEnv, deps = {}) {
  const env = settings(rawEnv);
  const fetchImpl = deps.fetch ?? fetch;
  const now = deps.now ?? Date.now();
  const limiter = deps.limiter ?? (defaultLimiter ??= makeLimiter(env, fetchImpl));
  const started = Date.now();

  if (request.method !== "POST") return error(405, "Use POST.");
  const key = env.GEMINI_API_KEY || env.UPSTREAM_API_KEY;
  if (!key) return error(503, "Afterword AI isn't set up yet.");
  if (env.AFTERWORD_APP_TOKEN && !sameSecret(request.headers.get("x-afterword-token"), env.AFTERWORD_APP_TOKEN)) {
    return error(401, "This version of Afterword can't use Afterword AI. Update the app.");
  }
  const install = request.headers.get("x-afterword-install") ?? "";
  if (!INSTALL_ID.test(install)) return error(400, "Missing app install ID.");

  // Limits: per install (hour and day), per network address, and a daily total that caps cost.
  const hour = 3_600, day = 86_400;
  const bucket = (seconds) => Math.floor(now / 1000 / seconds);
  const resetIn = (seconds) => seconds - (Math.floor(now / 1000) % seconds);
  const ip = (request.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() || "unknown";
  const checks = [
    { key: `afterword:i:h:${install}:${bucket(hour)}`, window: hour, limit: number(env.AFTERWORD_PER_INSTALL_HOURLY, DEFAULTS.perInstallHourly),
      message: "You've used Afterword AI a lot in the last hour. It'll be ready again soon." },
    { key: `afterword:i:d:${install}:${bucket(day)}`, window: day, limit: number(env.AFTERWORD_PER_INSTALL_DAILY, DEFAULTS.perInstallDaily),
      message: "You've reached today's Afterword AI limit. It resets tomorrow." },
    { key: `afterword:ip:h:${ip}:${bucket(hour)}`, window: hour, limit: number(env.AFTERWORD_PER_IP_HOURLY, DEFAULTS.perIPHourly),
      message: "Too many requests from this network. Try again later." },
    { key: `afterword:all:d:${bucket(day)}`, window: day, limit: number(env.AFTERWORD_GLOBAL_DAILY, DEFAULTS.globalDaily),
      message: "Afterword AI is very busy today. Try again tomorrow." },
  ];
  try {
    for (const check of checks) {
      const count = await limiter.hit(check.key, check.window);
      if (count > check.limit) {
        log(429, started, "limit");
        return error(429, check.message, { "Retry-After": String(resetIn(check.window)), "X-Afterword-Limit": "1" });
      }
    }
  } catch {
    // If the limit store is down, keep serving rather than failing every reflection.
  }

  const text = await request.text();
  const limit = text.length > MAX_BODY_BYTES && text.includes('"input_audio"') ? MAX_AUDIO_BODY_BYTES : MAX_BODY_BYTES;
  if (text.length > limit) return error(413, "This note is too long for Afterword AI.");
  let input;
  try { input = JSON.parse(text); } catch { return error(400, "The request isn't valid JSON."); }
  const { body, error: invalid } = sanitize(input, env.AFTERWORD_MODEL || DEFAULTS.model);
  if (invalid) return error(400, invalid);

  // Gemini sometimes stalls or is overloaded for a while. Retry with short pauses, and after an
  // overload switch to the fallback model, which has its own capacity.
  const url = `${(env.UPSTREAM_BASE_URL || DEFAULTS.upstream).replace(/\/$/, "")}/chat/completions`;
  const pause = deps.pause ?? ((ms) => new Promise((resolve) => setTimeout(resolve, ms)));
  const fallback = env.AFTERWORD_FALLBACK_MODEL ?? DEFAULTS.fallbackModel;
  let upstream;
  let model = body.model;
  // Models that said their free daily allowance is used up, so the reply can say "until tomorrow".
  const outForToday = new Set();
  for (let attempt = 1; attempt <= ATTEMPTS; attempt++) {
    const left = DEADLINE_MS - (Date.now() - started);
    if (attempt > 1 && left < 8_000) break;
    try {
      upstream = await fetchImpl(url, {
        method: "POST",
        headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
        body: JSON.stringify({ ...body, model }),
        // The last try gets whatever time is left: the fallback model is slower on long replies.
        signal: AbortSignal.timeout(Math.max(1_000, attempt === ATTEMPTS ? left - 1_000 : Math.min(ATTEMPT_TIMEOUT_MS, left - 1_000))),
      });
      let quota = "";
      if (upstream.status === 429) {
        // Which quota was hit (an ID like "...PerDay..."), never any content: read from a copy of the reply.
        const text = await upstream.clone().text().catch(() => "");
        quota = (text.match(/"quotaId"\s*:\s*"([^"]+)"/) || [])[1] || "";
        if (/PerDay/i.test(quota) || /per day/i.test(text)) outForToday.add(model);
      }
      if (upstream.status < 500 && !(upstream.status === 429 && attempt < ATTEMPTS && fallback && model !== fallback)) break;
      log(upstream.status, started, `attempt ${attempt} ${model}${quota ? ` ${quota}` : ""}`);
      // Overloaded (503) or out of this model's quota (429): the other model may well have room.
      if (fallback && (upstream.status === 503 || upstream.status === 429)) model = fallback;
    } catch {
      upstream = undefined;
      log(504, started, `attempt ${attempt} ${model} unreachable`);
    }
    if (attempt < ATTEMPTS) await pause(PAUSES_MS[attempt - 1]);
  }
  if (!upstream) return error(504, "Afterword AI took too long to answer. Try again.");

  const reply = await upstream.text();
  log(upstream.status, started);
  if (upstream.ok) return new Response(reply, { status: 200, headers: { "Content-Type": "application/json" } });
  if (upstream.status === 400) {
    // Pass the model's own message on, so the app can retry without optional settings.
    let message = "The AI couldn't handle this request.";
    try { message = JSON.parse(reply)?.error?.message || JSON.parse(reply)?.[0]?.error?.message || message; } catch {}
    return error(400, String(message).slice(0, 300));
  }
  if (upstream.status === 429 && outForToday.has(model)) {
    // Gemini's free daily allowance resets at midnight Pacific time: tell the app to stop asking until then.
    const wait = secondsUntilPacificMidnight(Date.now());
    return error(429, "Afterword AI has used today's free allowance. It carries on by itself after it resets overnight.",
                 { "Retry-After": String(wait) });
  }
  if (upstream.status === 429) {
    const retry = Math.min(number(upstream.headers.get("retry-after"), 10), 30);
    return error(429, "Afterword AI is busy right now. Try again in a moment.", { "Retry-After": String(retry) });
  }
  // Key or model problems are ours to fix, not the person's.
  return error(upstream.status >= 500 ? 503 : 502, "Afterword AI is having trouble right now. Try again later.");
}

/// Seconds from `now` until the next midnight in Los Angeles, plus a few minutes' margin.
export function secondsUntilPacificMidnight(now) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Los_Angeles", hour12: false, hour: "2-digit", minute: "2-digit", second: "2-digit",
  }).formatToParts(new Date(now)).map((p) => [p.type, p.value]));
  const elapsed = (Number(parts.hour) % 24) * 3600 + Number(parts.minute) * 60 + Number(parts.second);
  return 86_400 - elapsed + 300;
}

function log(status, started, note = "") {
  // Status and timing only: never request or reply content.
  console.log(`afterword-ai ${status} ${Date.now() - started}ms${note ? ` ${note}` : ""}`);
}
