import { test } from "node:test";
import assert from "node:assert/strict";
import { handle, sanitize, makeLimiter, settings, secondsUntilPacificMidnight } from "../lib/proxy.js";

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
  assert.deepEqual(clean, { model: "m", messages: [{ role: "user", content: "hi" }], max_completion_tokens: 4000, temperature: 1.2 });
  assert.ok(sanitize({ messages: [] }, "m").error);
  assert.ok(sanitize({ messages: [{ role: "tool", content: "x" }] }, "m").error);
  assert.ok(sanitize({ messages: [{ role: "user", content: "x".repeat(80_001) }] }, "m").error);
  assert.ok(sanitize({ messages: Array(5).fill({ role: "user", content: "x" }) }, "m").error);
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
  assert.equal(busy.headers.get("retry-after"), "30");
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
  assert.equal(down.calls.length, 3);
  assert.notEqual(down.calls[0].body.model, "gemini-flash-latest");
  assert.equal(down.calls[1].body.model, "gemini-flash-latest", "After an overload the fallback model is tried");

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

test("an overloaded model is retried on the fallback model, which answers", async () => {
  const models = [];
  const fetch = async (url, init) => {
    const model = JSON.parse(init.body).model;
    models.push(model);
    const status = model === "gemini-flash-latest" ? 200 : 503;
    return new Response(JSON.stringify({ choices: [{ message: { content: "ok" } }] }), { status });
  };
  const result = await handle(request(), env, { fetch, limiter: memory(), pause: async () => {} });
  assert.equal(result.status, 200);
  assert.deepEqual(models, ["gemini-flash-lite-latest", "gemini-flash-latest"]);
});

test("a per-minute limit on the main model moves to the fallback instead of failing", async () => {
  const models = [];
  const fetch = async (url, init) => {
    const model = JSON.parse(init.body).model;
    models.push(model);
    const status = model === "gemini-flash-latest" ? 200 : 429;
    return new Response(JSON.stringify({ choices: [{ message: { content: "ok" } }] }), { status, headers: { "retry-after": "20" } });
  };
  assert.equal((await handle(request(), env, { fetch, limiter: memory(), pause: async () => {} })).status, 200);
  assert.deepEqual(models, ["gemini-flash-lite-latest", "gemini-flash-latest"]);
});

test("when both models are out of today's allowance, the app is told to wait until the reset", async () => {
  const reply = [{ error: { code: 429, message: "You exceeded your current quota.", details: [{ violations: [{ quotaId: "GenerateRequestsPerDayPerProjectPerModel-FreeTier" }] }] } }];
  const out = upstream(429, reply);
  const result = await handle(request(), env, { fetch: out.fetch, limiter: memory(), pause: async () => {} });
  assert.equal(result.status, 429);
  assert.ok(Number(result.headers.get("retry-after")) > 300, "Waits for the daily reset, not seconds");
  assert.equal(out.calls.length, 2, "Tries the fallback model once, then stops");
});

test("seconds until midnight Pacific", () => {
  // 23:00 in Los Angeles (07:00 UTC in winter): an hour to go, plus the margin.
  assert.equal(secondsUntilPacificMidnight(Date.UTC(2026, 11, 18, 7, 0, 0)), 3600 + 300);
});
