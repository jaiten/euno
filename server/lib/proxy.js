// Afterword AI proxy: checks and trims each request, applies usage limits, and forwards it to the model
// with Afterword's own key. Request and reply bodies are never logged or stored.

import { timingSafeEqual } from "node:crypto";

const DEFAULTS = {
  upstream: "https://generativelanguage.googleapis.com/v1beta/openai",
  // The quick models share the work in turn. Each has its own free allowance (15 requests a minute, 500 a day),
  // so two of them do twice as much, and one being overloaded rarely means both are.
  models: "gemini-flash-lite-latest,gemini-3.1-flash-lite",
  // Only when the quick ones can't answer: slower, often stalls, and just 20 free requests a day each.
  backups: "gemini-flash-latest,gemini-3.6-flash",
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
// A quick model answers a note in about 5 seconds; one that hasn't by now has stalled, so try the other.
const QUICK_TIMEOUT_MS = 15_000;
// Long notes, recordings and the slower backups get longer.
const ATTEMPT_TIMEOUT_MS = 25_000;
const LONG_CHARS = 30_000;
// Someone is watching a chat's answer: if the first model hasn't begun by now, ask the other as well and use
// whichever starts first, rather than waiting out a stall.
const HEDGE_MS = 4_000;
// A model that fails this many times in a row is left alone for a while instead of slowing every request down.
const FAILURES_BEFORE_REST = 2;
const REST_MS = 30_000;
const DEADLINE_MS = 55_000;
const SECOND_ROUND_PAUSE_MS = 1_500;
// A chat sends its earlier turns along; everything else sends two messages.
const MAX_MESSAGES = 40;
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
  // A chat's answer is passed on as it's written.
  if (input.stream === true) body.stream = true;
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

/** What this server instance has learned about each model: when one that ran out can be used again. */
export function makeState() {
  return { turn: 0, outUntil: new Map(), today: new Map(), retired: new Map(), failures: new Map() };
}
// A random first turn, so several server instances started together don't all begin with the same model.
const sharedState = { ...makeState(), turn: Math.floor(Math.random() * 1000) };

const list = (value) => String(value ?? "").split(",").map((m) => m.trim()).filter(Boolean);

/** The models to use: AFTERWORD_MODEL goes first if set, then the built-in ones. Backups can be turned off with "". */
export function modelsFor(env) {
  const quick = [...new Set([...list(env.AFTERWORD_MODEL), ...list(DEFAULTS.models)])];
  const backups = list(env.AFTERWORD_FALLBACK_MODEL ?? DEFAULTS.backups).filter((m) => !quick.includes(m));
  return { quick, backups };
}

/** Reads a 429: whether it's the daily allowance, and otherwise how many seconds to leave the model alone. */
export function quotaIn(text, retryAfter) {
  const ids = [...text.matchAll(/"quotaId"\s*:\s*"([^"]+)"/g)].map((m) => m[1]);
  const daily = ids.length ? ids.some((id) => /PerDay/i.test(id)) : /per day/i.test(text);
  const delay = Number((text.match(/"retryDelay"\s*:\s*"([\d.]+)s"/) || [])[1]);
  return { daily, id: ids[0] ?? "", seconds: Math.min(Math.max(1, Math.ceil(number(retryAfter, number(delay, 20)))), 60) };
}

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
  const { body, error: invalid } = sanitize(input, "");
  if (invalid) return error(400, invalid);

  // Take turns between the quick models; if one is overloaded or out, go straight to the next. After both
  // have failed, pause briefly and try them once more before falling back to the slow ones.
  const url = `${(env.UPSTREAM_BASE_URL || DEFAULTS.upstream).replace(/\/$/, "")}/chat/completions`;
  const pause = deps.pause ?? ((ms) => new Promise((resolve) => setTimeout(resolve, ms)));
  const state = deps.state ?? sharedState;
  const { quick, backups } = modelsFor(env);
  const first = state.turn++ % quick.length;
  const round = [...quick.slice(first), ...quick.slice(0, first)];
  const plan = [...round, ...round, ...backups];
  const isOut = (model) => (state.outUntil.get(model) ?? 0) > Date.now();
  const failed = (m) => {
    const count = (state.failures.get(m) ?? 0) + 1;
    state.failures.set(m, count);
    if (count >= FAILURES_BEFORE_REST) { state.failures.delete(m); state.outUntil.set(m, Date.now() + REST_MS); }
  };
  let upstream, model, attempts = 0;
  const pair = body.stream ? round.filter((m) => !isOut(m)).slice(0, 2) : [];
  if (pair.length === 2) {
    const won = await firstToStart(pair, {
      send: (candidate, signal) => fetchImpl(url, {
        method: "POST",
        headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
        body: JSON.stringify({ ...body, model: candidate }),
        signal,
      }),
      hedge: deps.hedge ?? HEDGE_MS, patience: ATTEMPT_TIMEOUT_MS, deadline: DEADLINE_MS - (Date.now() - started) - 1_000,
      onStart: () => { attempts += 1; },
      onFail: (candidate, status) => { failed(candidate); log(status, started, `${candidate} didn't start`); },
    });
    if (won) { state.failures.delete(won.model); upstream = won.response; model = won.model; }
  }
  for (const [index, candidate] of upstream ? [] : plan.entries()) {
    if (isOut(candidate)) continue;
    const left = DEADLINE_MS - (Date.now() - started);
    if (attempts > 0 && left < 8_000) break;
    if (attempts > 0 && index === round.length) await pause(SECOND_ROUND_PAUSE_MS);
    model = candidate;
    const patience = quick.includes(model) && text.length < LONG_CHARS ? QUICK_TIMEOUT_MS : ATTEMPT_TIMEOUT_MS;
    attempts += 1;
    // Patience covers the wait for an answer to begin. One that's being written gets the rest of the deadline.
    const stop = new AbortController();
    const timer = setTimeout(() => stop.abort(), Math.max(1_000, Math.min(patience, left - 1_000)));
    timer.unref?.();
    try {
      upstream = await fetchImpl(url, {
        method: "POST",
        headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
        body: JSON.stringify({ ...body, model }),
        signal: stop.signal,
      });
      if (body.stream && upstream.ok) {
        clearTimeout(timer);
        setTimeout(() => stop.abort(), Math.max(1_000, left - 1_000)).unref?.();
      }
    } catch {
      upstream = undefined;
      failed(model);
      log(504, started, `attempt ${attempts} ${model} unreachable`);
      continue;
    }
    let note = "";
    if (upstream.status === 429) {
      // Which quota was hit (an ID like "...PerDay..."), never any content: read from a copy of the reply.
      const quota = quotaIn(await upstream.clone().text().catch(() => ""), upstream.headers.get("retry-after"));
      note = quota.id;
      const seconds = quota.daily ? secondsUntilPacificMidnight(Date.now()) : quota.seconds;
      state.outUntil.set(model, Date.now() + seconds * 1000);
      if (quota.daily) state.today.set(model, Date.now() + seconds * 1000);
    } else if (upstream.status === 404) {
      // Google retired this model: leave it out for an hour and use the others.
      state.outUntil.set(model, Date.now() + 3_600_000);
      state.retired.set(model, Date.now() + 3_600_000);
    } else if (upstream.status < 500) {
      state.failures.delete(model);
      break;
    } else {
      failed(model);
    }
    log(upstream.status, started, `attempt ${attempts} ${model}${note ? ` ${note}` : ""}`);
  }

  // How many requests this used of the free allowance, so the app can show it.
  const used = { "X-Afterword-Requests": String(attempts) };
  const all = [...quick, ...backups];
  const until = (map, m) => map.get(m) ?? 0;
  const spent = all.filter((m) => until(state.today, m) > Date.now());
  if (!upstream?.ok && spent.length && all.every((m) => spent.includes(m) || until(state.retired, m) > Date.now())) {
    // Every model still offered is out until midnight Pacific time: tell the app to stop asking until then.
    const wait = Math.min(...spent.map((m) => until(state.today, m))) - Date.now();
    return error(429, "Afterword AI has used today's free allowance. It carries on by itself after it resets overnight.",
                 { ...used, "Retry-After": String(Math.max(61, Math.ceil(wait / 1000))) });
  }
  if (attempts === 0 || upstream?.status === 429) {
    // A per-minute limit: back as soon as the first quick model is.
    const soonest = Math.min(...quick.map((m) => state.outUntil.get(m) ?? 0)) - Date.now();
    const retry = Math.min(Math.max(1, Math.ceil(soonest / 1000)), 30);
    return error(429, "Afterword AI is busy right now. Try again in a moment.", { ...used, "Retry-After": String(retry) });
  }
  if (!upstream) return error(504, "Afterword AI took too long to answer. Try again.", used);

  if (body.stream && upstream.ok) {
    log(200, started, `${model} stream`);
    return new Response(upstream.body, { status: 200, headers: { ...used, "Content-Type": "text/event-stream", "Cache-Control": "no-cache" } });
  }
  const reply = await upstream.text();
  log(upstream.status, started, model);
  if (upstream.ok) return new Response(reply, { status: 200, headers: { ...used, "Content-Type": "application/json" } });
  if (upstream.status === 400) {
    // Pass the model's own message on, so the app can retry without optional settings.
    let message = "The AI couldn't handle this request.";
    try { message = JSON.parse(reply)?.error?.message || JSON.parse(reply)?.[0]?.error?.message || message; } catch {}
    return error(400, String(message).slice(0, 300), used);
  }
  // Key or model problems are ours to fix, not the person's.
  return error(upstream.status >= 500 ? 503 : 502, "Afterword AI is having trouble right now. Try again later.", used);
}

/**
 * Asks the first model, and the second too once `hedge` ms pass (or the first fails). Resolves to
 * { model, response } for the first to begin answering, or undefined if neither does. The loser is cancelled.
 */
async function firstToStart(models, { send, hedge, patience, deadline, onStart, onFail }) {
  const stops = models.map(() => new AbortController());
  let settled = false;
  return new Promise((resolve) => {
    let running = 0, next = 0, timer;
    const start = () => {
      clearTimeout(timer);
      if (settled || next >= models.length) return;
      const i = next++, model = models[i];
      running += 1;
      onStart();
      const giveUp = setTimeout(() => stops[i].abort(), Math.max(1_000, Math.min(patience, deadline)));
      if (next < models.length) timer = setTimeout(start, hedge);
      const lost = (status) => {
        clearTimeout(giveUp);
        if (settled) return;
        running -= 1;
        // A limit (429) or a refusal isn't a stall: the usual loop reads those properly.
        if (status >= 500) onFail(model, status);
        if (next < models.length) start();
        else if (running === 0) { settled = true; resolve(undefined); }
      };
      Promise.resolve().then(() => send(model, stops[i].signal)).then((response) => {
        if (!response.ok) { response.body?.cancel?.().catch(() => {}); return lost(response.status); }
        clearTimeout(giveUp);
        if (settled) { response.body?.cancel?.().catch(() => {}); return; }
        settled = true;
        clearTimeout(timer);
        stops.forEach((stop, j) => { if (j !== i) stop.abort(); });
        setTimeout(() => stops[i].abort(), Math.max(1_000, deadline)).unref?.();
        resolve({ model, response });
      }).catch(() => lost(504));
    };
    start();
  });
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
