// Runs the proxy locally for testing: node dev.js (PORT, GEMINI_API_KEY or UPSTREAM_* from the environment).
import { createServer } from "node:http";
import { handle } from "./lib/proxy.js";

const port = Number(process.env.PORT || 3000);
createServer(async (req, res) => {
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  const url = `http://localhost:${port}${req.url}`;
  let response;
  if (req.url === "/api/v1/chat/completions") {
    response = await handle(new Request(url, {
      method: req.method, headers: req.headers,
      body: req.method === "POST" ? Buffer.concat(chunks) : undefined,
    }), process.env);
  } else {
    response = Response.json({ error: { message: "Not found." } }, { status: 404 });
  }
  res.writeHead(response.status, Object.fromEntries(response.headers));
  if (response.body) for await (const chunk of response.body) res.write(chunk);
  res.end();
}).listen(port, "127.0.0.1", () => console.log(`Afterword AI dev server on http://127.0.0.1:${port}/api/v1`));
