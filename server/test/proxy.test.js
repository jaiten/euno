import { test } from "node:test";
import assert from "node:assert/strict";
import { handle as serve, sanitize, makeLimiter, makeState, modelsFor, quotaIn, settings, secondsUntilPacificMidnight } from "../lib/proxy.js";

// Each test starts with a server that knows nothing about the models yet, unless it passes its own state.
const handle = (request, env, deps) => serve(request, env, { state: makeState(), ...deps });
const LITE = "gemini-flash-lite-latest", LITE2 = "gemini-3.1-flash-lite", FLASH = "gemini-flash-latest", FLASH2 = "gemini-3.6-flash";
const perDay = [{ error: { code: 429, message: "You exceeded your current quota.", details: [{ violations: [{ quotaId: "GenerateRequestsPerDayPerProjectPerModel-FreeTier" }] }] } }];
const perMinute = [{ error: { code: 429, message: "You exceeded your current quota.", details: [{ violations: [{ quotaId: "GenerateRequestsPerMinutePerProjectPerModel-FreeTier" }] }, { retryDelay: "23s" }] } }];
/** A pretend Gemini: `reply(model)` gives [status, body]. Records the models asked. */
function gemini(reply) {
  const models = [];
  const fetch = async (url, init) => {
    const model = JSON.parse(init.body).model;
    models.push(model);
    const [status, body] = reply(model);
    return new Response(JSON.stringify(body ?? { choices: [{ message: { content: "ok" } }] }), { status });
  };
  return { fetch, models };
}

const install = "6F9619FF-8B86-D011-B42D-00C04FC964FF";
const env = { GEMINI_API_KEY: "server-key", AFTERWORD_APP_TOKEN: "app-token" };
const body = {
  model: "anything",
  messages: [{ role: "system", content: "Be kind." }, { role: "user", content: "Long day." }],
  temperature: 0.6, max_completion_tokens: 2000, response_format: { type: "json_object" }, reasoning_effort: "medium",
};

function request(overrides = {}) {
  const headers = { "content-type": "application/json", "x-afterword-token": "app-token", "x-afterword-install": install, "x-forwarded-for": "1.2.3.4", ...overrides.headers };
  return new Request("http://localhost/api/v1/chat/completions", {
    method: overrides.method ?? "POST", headers, body: overrides.method === "GET" ? undefined : JSON.stringify(overrides.body ?? body),
  });
}

function upstream(status = 200, reply = { choices: [{ message: { content: "{\"summary\":\"ok\"}" } }] }, headers = {}) {
  const calls = [];
  const fetch = async (url, init) => {
    calls.push({ url, init, body: JSON.parse(init.body) });
    return new Response(JSON.stringify(reply), { status, headers });
  };
  return { fetch, calls };
}

const memory = () => makeLimiter({});

test("forwards a clean request with the server's key and a fixed model", async () => {
  const up = upstream();
  const response = await handle(request(), env, { fetch: up.fetch, limiter: memory() });
  assert.equal(response.status, 200);
  assert.equal((await response.json()).choices[0].message.content, "{\"summary\":\"ok\"}");
  assert.equal(up.calls.length, 1);
  assert.match(up.calls[0].url, /generativelanguage\.googleapis\.com\/v1beta\/openai\/chat\/completions$/);
  assert.equal(up.calls[0].init.headers.Authorization, "Bearer server-key");
  assert.equal(up.calls[0].body.model, "gemini-flash-lite-latest");
  assert.deepEqual(up.calls[0].body.response_format, { type: "json_object" });
  assert.equal(up.calls[0].body.reasoning_effort, "medium");
});

test("rejects a wrong app token, a missing install ID and a missing server key", async () => {
  const up = upstream();
  assert.equal((await handle(request({ headers: { "x-afterword-token": "nope" } }), env, { fetch: up.fetch, limiter: memory() })).status, 401);
  assert.equal((await handle(request({ headers: { "x-afterword-install": "" } }), env, { fetch: up.fetch, limiter: memory() })).status, 400);
  assert.equal((await handle(request(), {}, { fetch: up.fetch, limiter: memory() })).status, 503);
  assert.equal((await handle(request({ method: "GET" }), env, { fetch: up.fetch, limiter: memory() })).status, 405);
  assert.equal(up.calls.length, 0);
});

test("sanitize drops unknown fields and clamps limits", () => {
  const { body: clean } = sanitize({
    messages: [{ role: "user", content: "hi", name: "x" }], max_completion_tokens: 99_999, temperature: 9,
    tools: [{}], stream: true, reasoning_effort: "extreme", response_format: { type: "json_schema" },
  }, "m");
  assert.deepEqual(clean, { model: "m", messages: [{ role: "user", content: "hi" }], max_completion_tokens: 4000, temperature: 1.2, stream: true });
  assert.ok(sanitize({ messages: [] }, "m").error);
  assert.ok(sanitize({ messages: [{ role: "tool", content: "x" }] }, "m").error);
  assert.ok(sanitize({ messages: [{ role: "user", content: "x".repeat(80_001) }] }, "m").error);
  assert.ok(sanitize({ messages: Array(41).fill({ role: "user", content: "x" }) }, "m").error);
});

test("per-install hourly limit returns 429 with a long Retry-After and a readable message", async () => {
  const up = upstream();
  const limiter = memory();
  const limited = { ...env, AFTERWORD_PER_INSTALL_HOURLY: "2" };
  const now = Date.UTC(2026, 11, 15, 18, 0, 0);
  assert.equal((await handle(request(), limited, { fetch: up.fetch, limiter, now })).status, 200);
  assert.equal((await handle(request(), limited, { fetch: up.fetch, limiter, now })).status, 200);
  const blocked = await handle(request(), limited, { fetch: up.fetch, limiter, now });
  assert.equal(blocked.status, 429);
  assert.equal(blocked.headers.get("retry-after"), "3600");
  assert.equal(blocked.headers.get("x-afterword-limit"), "1");
  assert.match((await blocked.json()).error.message, /last hour/);
  assert.equal(up.calls.length, 2);
  // Another install still gets through.
  const other = request({ headers: { "x-afterword-install": "7F9619FF-8B86-D011-B42D-00C04FC964FF" } });
  assert.equal((await handle(other, limited, { fetch: up.fetch, limiter, now })).status, 200);
});

test("upstream problems become messages about Afterword, not about the person's key", async () => {
  for (const [status, expected] of [[401, 502], [404, 502], [500, 503]]) {
    const up = upstream(status, { error: { message: "API key not valid" } });
    const response = await handle(request(), env, { fetch: up.fetch, limiter: memory(), pause: async () => {} });
    assert.equal(response.status, expected);
    assert.doesNotMatch((await response.json()).error.message, /key/i);
  }
  const busy = await handle(request(), env, { fetch: upstream(429, {}, { "retry-after": "120" }).fetch, limiter: memory() });
  assert.equal(busy.status, 429);
  assert.equal(busy.headers.get("retry-after"), "30", "Never more than half a minute for a brief limit");
  const bad = await handle(request(), env, { fetch: upstream(400, [{ error: { message: "reasoning_effort unsupported" } }]).fetch, limiter: memory() });
  assert.equal(bad.status, 400);
  assert.match((await bad.json()).error.message, /reasoning_effort/);
});

test("a broken limit store doesn't stop reflections", async () => {
  const up = upstream();
  const limiter = { async hit() { throw new Error("down"); } };
  assert.equal((await handle(request(), env, { fetch: up.fetch, limiter })).status, 200);
});

test("Redis limiter uses one pipelined INCR + EXPIRE", async () => {
  const sent = [];
  const fetch = async (url, init) => { sent.push({ url, init }); return Response.json([{ result: 3 }, { result: 1 }]); };
  const limiter = makeLimiter({ KV_REST_API_URL: "https://kv.example/", KV_REST_API_TOKEN: "t" }, fetch);
  assert.equal(limiter.shared, true);
  assert.equal(await limiter.hit("k", 60), 3);
  assert.equal(sent[0].url, "https://kv.example/pipeline");
  assert.deepEqual(JSON.parse(sent[0].init.body), [["INCR", "k"], ["EXPIRE", "k", "60", "NX"]]);
});

test("retries once when the model stalls or has a brief server error", async () => {
  const replies = [new Error("timeout"), 200];
  const calls = [];
  const flaky = async (url, init) => {
    calls.push(init);
    const next = replies.shift();
    if (next instanceof Error) throw next;
    return new Response(JSON.stringify({ choices: [{ message: { content: "ok" } }] }), { status: next });
  };
  const fine = await handle(request(), env, { fetch: flaky, limiter: memory(), pause: async () => {} });
  assert.equal(fine.status, 200);
  assert.equal(calls.length, 2);

  const down = upstream(503, { error: { message: "overloaded" } });
  const failed = await handle(request(), env, { fetch: down.fetch, limiter: memory(), pause: async () => {} });
  assert.equal(failed.status, 503);
  assert.deepEqual(down.calls.map((c) => c.body.model), [LITE, LITE2, LITE, LITE2, FLASH, FLASH2], "Both quick models twice, then the slow ones");

  const rejected = upstream(401, { error: { message: "bad" } });
  await handle(request(), env, { fetch: rejected.fetch, limiter: memory(), pause: async () => {} });
  assert.equal(rejected.calls.length, 1, "Client errors aren't retried");
});

test("settings saved under the old EUNO_ names still work", async () => {
  const up = upstream();
  const legacy = { GEMINI_API_KEY: "server-key", EUNO_APP_TOKEN: "app-token", EUNO_MODEL: "old-model" };
  assert.equal((await handle(request({ headers: { "x-afterword-token": "nope" } }), legacy, { fetch: up.fetch, limiter: memory() })).status, 401);
  assert.equal((await handle(request(), legacy, { fetch: up.fetch, limiter: memory() })).status, 200);
  assert.equal(up.calls[0].body.model, "old-model");
  assert.equal(settings({ EUNO_MODEL: "a", AFTERWORD_MODEL: "b" }).AFTERWORD_MODEL, "b", "New names win");
});

test("sanitize lets one recording through with the text, and nothing else", () => {
  const audio = { type: "input_audio", input_audio: { data: "UklGRg==", format: "wav", extra: 1 } };
  const { body } = sanitize({ messages: [{ role: "system", content: "s" },
    { role: "user", content: [{ type: "text", text: "hi" }, audio] }] }, "m");
  assert.deepEqual(body.messages[1].content, [{ type: "text", text: "hi" }, { type: "input_audio", input_audio: { data: "UklGRg==", format: "wav" } }]);
  assert.ok(sanitize({ messages: [{ role: "user", content: [audio, audio] }] }, "m").error, "one recording only");
  assert.ok(sanitize({ messages: [{ role: "system", content: [audio] }] }, "m").error, "only in user messages");
  assert.ok(sanitize({ messages: [{ role: "user", content: [{ type: "image_url", image_url: { url: "x" } }] }] }, "m").error);
  assert.ok(sanitize({ messages: [{ role: "user", content: [{ type: "input_audio", input_audio: { data: "not base64!", format: "wav" } }] }] }, "m").error);
  assert.ok(sanitize({ messages: [{ role: "user", content: [{ type: "input_audio", input_audio: { data: "UklGRg==", format: "flac" } }] }] }, "m").error);
});

test("the quick models take turns, and an overloaded one hands over to the other", async () => {
  const state = makeState();
  const fine = gemini(() => [200]);
  for (let i = 0; i < 4; i++) await handle(request(), env, { fetch: fine.fetch, limiter: memory(), state });
  assert.deepEqual(fine.models, [LITE, LITE2, LITE, LITE2]);

  const half = gemini((model) => [model === LITE2 ? 200 : 503]);
  const result = await handle(request(), env, { fetch: half.fetch, limiter: memory() });
  assert.equal(result.status, 200);
  assert.deepEqual(half.models, [LITE, LITE2]);
  assert.equal(result.headers.get("x-afterword-requests"), "2");
});

test("a backup model running out for the day doesn't stop the quick ones", async () => {
  // What really happened: Flash Lite busy for a moment, Flash out of its 20 a day.
  const state = makeState();
  const busy = gemini((model) => (model === FLASH || model === FLASH2 ? [429, perDay] : [429, perMinute]));
  const result = await handle(request(), env, { fetch: busy.fetch, limiter: memory(), pause: async () => {}, state });
  assert.equal(result.status, 429);
  assert.ok(Number(result.headers.get("retry-after")) <= 30, "Back in seconds, not tomorrow");
  assert.deepEqual(busy.models, [LITE, LITE2, FLASH, FLASH2], "A model that's out isn't asked again");
  // Within that minute nothing more is sent.
  const again = await handle(request(), env, { fetch: busy.fetch, limiter: memory(), pause: async () => {}, state });
  assert.equal(again.status, 429);
  assert.ok(Number(again.headers.get("retry-after")) <= 30);
  assert.equal(busy.models.length, 4);
});

test("one quick model out for the day leaves the work to the other", async () => {
  const state = makeState();
  const up = gemini((model) => (model === LITE ? [429, perDay] : [200]));
  for (let i = 0; i < 3; i++) assert.equal((await handle(request(), env, { fetch: up.fetch, limiter: memory(), state })).status, 200);
  assert.deepEqual(up.models, [LITE, LITE2, LITE2, LITE2]);
});

test("a retired model is skipped", async () => {
  const up = gemini((model) => (model === LITE ? [404, { error: { message: "gone" } }] : [200]));
  assert.equal((await handle(request(), env, { fetch: up.fetch, limiter: memory() })).status, 200);
});

test("only when every model is out of today's allowance is the app told to wait until the reset", async () => {
  const out = gemini(() => [429, perDay]);
  const result = await handle(request(), env, { fetch: out.fetch, limiter: memory(), pause: async () => {} });
  assert.equal(result.status, 429);
  assert.ok(Number(result.headers.get("retry-after")) > 300, "Waits for the daily reset, not seconds");
  assert.match((await result.json()).error.message, /today's free allowance/);
  assert.equal(out.models.length, 4, "Asks each model once, then stops");
});

test("quota replies and model settings are read correctly", () => {
  assert.equal(quotaIn(JSON.stringify(perDay), null).daily, true);
  assert.deepEqual(quotaIn(JSON.stringify(perMinute), null), { daily: false, id: "GenerateRequestsPerMinutePerProjectPerModel-FreeTier", seconds: 23 });
  assert.deepEqual(modelsFor({ AFTERWORD_MODEL: LITE }), { quick: [LITE, LITE2], backups: [FLASH, FLASH2] });
  assert.deepEqual(modelsFor({ AFTERWORD_FALLBACK_MODEL: "" }).backups, []);
});

test("seconds until midnight Pacific", () => {
  // 23:00 in Los Angeles (07:00 UTC in winter): an hour to go, plus the margin.
  assert.equal(secondsUntilPacificMidnight(Date.UTC(2026, 11, 18, 7, 0, 0)), 3600 + 300);
});

test("a model that keeps failing is rested, so later requests go straight to the one that works", async () => {
  const state = { ...makeState() };
  const calls = [];
  const fetch = async (url, init) => {
    const { model } = JSON.parse(init.body);
    calls.push(model);
    if (model === LITE) return new Response("{}", { status: 503 });
    return new Response(JSON.stringify({ choices: [{ message: { content: "ok" } }] }), { status: 200 });
  };
  for (let i = 0; i < 8; i++) {
    const r = await handle(request(), env, { fetch, limiter: memory(), state, pause: async () => {} });
    assert.equal(r.status, 200);
  }
  assert.equal(calls.filter((m) => m === LITE).length, 2);
  assert.equal(calls.length, 10);
});

test("a retired backup doesn't hide that everything else is used up for the day", async () => {
  const fetch = async (url, init) => JSON.parse(init.body).model === FLASH2
    ? new Response("{}", { status: 404 })
    : new Response(JSON.stringify({ error: { details: [{ quotaId: "GenerateRequestsPerDayPerProject" }] } }), { status: 429 });
  const r = await handle(request(), env, { fetch, limiter: memory(), state: makeState(), pause: async () => {} });
  assert.equal(r.status, 429);
  assert.ok(Number(r.headers.get("retry-after")) > 60);
  assert.match((await r.json()).error.message, /today's free allowance/);
});

test("a chat keeps its earlier turns and streams the answer through untouched", async () => {
  const events = 'data: {"choices":[{"delta":{"content":"Hel"}}]}\n\ndata: {"choices":[{"delta":{"content":"lo"}}]}\n\ndata: [DONE]\n\n';
  const calls = [];
  const fetch = async (url, init) => { calls.push(JSON.parse(init.body)); return new Response(events, { status: 200 }); };
  const messages = [{ role: "system", content: "s" }, ...Array.from({ length: 21 }, (_, i) => ({ role: i % 2 ? "assistant" : "user", content: `turn ${i}` }))];
  const r = await handle(request({ body: { messages, stream: true } }), env, { fetch, limiter: memory() });
  assert.equal(r.headers.get("content-type"), "text/event-stream");
  assert.equal(r.headers.get("x-afterword-requests"), "1");
  assert.equal(await r.text(), events);
  assert.equal(calls[0].stream, true);
  assert.equal(calls[0].messages.length, 22);
});

test("a chat that fails still tries the other model, and errors aren't streamed", async () => {
  const g = gemini(() => [503, {}]);
  const r = await handle(request({ body: { ...body, stream: true } }), env, { fetch: g.fetch, limiter: memory(), pause: async () => {} });
  assert.equal(r.status, 503);
  assert.ok(g.models.length > 1);
  assert.match((await r.json()).error.message, /trouble/);
});

test("requests that aren't chats don't stream", () => {
  assert.equal("stream" in sanitize(body, "m").body, false);
  assert.equal("stream" in sanitize({ ...body, stream: "yes" }, "m").body, false);
});

test("a chat whose first model stalls is answered by the other, and the stalled one is cancelled", async () => {
  const asked = [], cancelled = [];
  const fetch = (url, { body: sent, signal }) => {
    const { model } = JSON.parse(sent);
    asked.push(model);
    if (asked.length > 1) return Promise.resolve(new Response("data: hi\n\n", { status: 200 }));
    return new Promise((_, reject) => signal.addEventListener("abort", () => { cancelled.push(model); reject(new Error("aborted")); }));
  };
  const started = Date.now();
  const r = await handle(request({ body: { ...body, stream: true } }), env, { fetch, limiter: memory(), hedge: 20 });
  assert.equal(await r.text(), "data: hi\n\n");
  assert.equal(r.headers.get("x-afterword-requests"), "2");
  assert.equal(new Set(asked).size, 2);
  assert.deepEqual(cancelled, [asked[0]]);
  assert.ok(Date.now() - started < 1_000);
});

test("a chat that starts quickly asks only one model", async () => {
  let calls = 0;
  const fetch = async () => { calls += 1; return new Response("data: hi\n\n", { status: 200 }); };
  await (await handle(request({ body: { ...body, stream: true } }), env, { fetch, limiter: memory(), hedge: 20 })).text();
  await new Promise((resolve) => setTimeout(resolve, 60));
  assert.equal(calls, 1);
});
