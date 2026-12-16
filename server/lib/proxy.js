// Afterword AI proxy: checks and trims each request, applies usage limits, and forwards it to the model
// with Afterword's own key. Request and reply bodies are never logged or stored.

import { timingSafeEqual } from "node:crypto";

const DEFAULTS = {
  upstream: "https://generativelanguage.googleapis.com/v1beta/openai",
  model: "gemini-flash-lite-latest",
  perInstallHourly: 40,
  perInstallDaily: 300,
  perIPHourly: 120,
  globalDaily: 2000,
};

const MAX_BODY_BYTES = 120_000;
// Two attempts must fit inside the function's 60-second limit.
const ATTEMPT_TIMEOUT_MS = 27_000;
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
  let chars = 0;
  for (const m of messages) {
    if (!m || !ROLES.has(m.role) || typeof m.content !== "string") return { error: "Each message needs a role and text content." };
    chars += m.content.length;
  }
  if (chars > MAX_CHARS) return { error: "This note is too long for Afterword AI." };

  const body = {
    model,
    messages: messages.map(({ role, content }) => ({ role, content })),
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
  if (text.length > MAX_BODY_BYTES) return error(413, "This note is too long for Afterword AI.");
  let input;
  try { input = JSON.parse(text); } catch { return error(400, "The request isn't valid JSON."); }
  const { body, error: invalid } = sanitize(input, env.AFTERWORD_MODEL || DEFAULTS.model);
  if (invalid) return error(400, invalid);

  // Gemini sometimes stalls or returns a brief 5xx; one quick retry hides most of those.
  const url = `${(env.UPSTREAM_BASE_URL || DEFAULTS.upstream).replace(/\/$/, "")}/chat/completions`;
  const pause = deps.pause ?? ((ms) => new Promise((resolve) => setTimeout(resolve, ms)));
  let upstream;
  for (let attempt = 1; attempt <= 2; attempt++) {
    try {
      upstream = await fetchImpl(url, {
        method: "POST",
        headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(ATTEMPT_TIMEOUT_MS),
      });
      if (upstream.status < 500) break;
      log(upstream.status, started, `attempt ${attempt}`);
    } catch {
      upstream = undefined;
      log(504, started, `attempt ${attempt} unreachable`);
    }
    if (attempt === 1) await pause(500);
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
  if (upstream.status === 429) {
    const retry = Math.min(number(upstream.headers.get("retry-after"), 10), 30);
    return error(429, "Afterword AI is busy right now. Try again in a moment.", { "Retry-After": String(retry) });
  }
  // Key or model problems are ours to fix, not the person's.
  return error(upstream.status >= 500 ? 503 : 502, "Afterword AI is having trouble right now. Try again later.");
}

function log(status, started, note = "") {
  // Status and timing only: never request or reply content.
  console.log(`afterword-ai ${status} ${Date.now() - started}ms${note ? ` ${note}` : ""}`);
}
