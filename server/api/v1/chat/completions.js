import { handle } from "../../../lib/proxy.js";

// POST /api/v1/chat/completions: the OpenAI-compatible endpoint the app calls.
export async function POST(request) {
  return handle(request, process.env);
}

export function GET() {
  return Response.json({ error: { message: "Use POST." } }, { status: 405 });
}
