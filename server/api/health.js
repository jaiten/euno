import { settings } from "../lib/proxy.js";

// GET /api/health: shows whether the server is set up, without revealing any secret.
export function GET() {
  const env = settings(process.env);
  return Response.json({
    ok: Boolean(env.GEMINI_API_KEY || env.UPSTREAM_API_KEY),
    appToken: Boolean(env.AFTERWORD_APP_TOKEN),
    sharedLimits: Boolean((env.KV_REST_API_URL || env.UPSTASH_REDIS_REST_URL) && (env.KV_REST_API_TOKEN || env.UPSTASH_REDIS_REST_TOKEN)),
  });
}
