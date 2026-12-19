import assert from "node:assert/strict";
import { createServer } from "node:http";
import { test } from "node:test";
import { createClient } from "../public/headless/client.js";

test("client preserves failures and never replays uncertain writes", async (t) => {
  let writes = 0;
  const server = createServer((req, res) => {
    const path = req.url.slice("/forum/".length);
    if (path === "session/csrf.json") {
      res.setHeader("Content-Type", "application/json");
      return res.end('{"csrf":"test-token"}');
    }
    if (req.method === "POST") {
      writes++;
      if (req.headers["x-csrf-token"] !== "test-token")
        return res.writeHead(403).end();
    }
    const [status, type, body, headers] = {
      "empty.json": [200, "application/json", ""],
      "guest.json": [404, "text/plain", ""],
      "missing.json": [404, "text/html", "<p>Missing</p>"],
      "expired.json": [
        403,
        "text/plain",
        "BAD CSRF",
        { "Discourse-Logged-Out": "1" },
      ],
      "moved.json": [302, "text/html", "", { Location: "/forum/empty.json" }],
      "broken.json": [200, "application/json", "{"],
      "invalid.json": [
        200,
        "application/json",
        '{"success":false,"errors":{"name":["missing"]}}',
      ],
      "write.json": [
        429,
        "application/json",
        '{"errors":["slow down"]}',
        { "Retry-After": "10" },
      ],
    }[path];
    res.writeHead(status, { "Content-Type": type, ...headers }).end(body);
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => server.close());
  const { request } = createClient(
    "http://127.0.0.1:" + server.address().port + "/forum"
  );
  assert.equal(await request("empty"), null);
  for (const path of ["guest", "missing"])
    await assert.rejects(request(path), { status: 404 });
  await assert.rejects(request("expired"), { status: 403, loggedOut: true });
  await assert.rejects(request("moved"), { redirected: true });
  await assert.rejects(request("broken"), { message: "Invalid JSON" });
  await assert.rejects(request("invalid"), { message: "missing" });
  await assert.rejects(request("write", "POST", {}), {
    status: 429,
    retryAfter: "10",
    message: "slow down",
  });
  assert.equal(writes, 1);
  await assert.rejects(request("../elsewhere"), TypeError);
  await assert.rejects(request("https://example.org/"), TypeError);
});

test("versioned resources use JSON:API paths, headers and error details", async (t) => {
  const server = createServer((req, res) => {
    res.setHeader("Content-Type", "application/vnd.api+json");
    if (req.url.endsWith("/bad")) {
      res.writeHead(400);
      return res.end(
        JSON.stringify({
          errors: [{ title: "Bad request", detail: "Unknown sort field" }],
        })
      );
    }
    res.end(
      JSON.stringify({
        path: req.url,
        accept: req.headers.accept,
        version: req.headers["api-version"],
      })
    );
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => server.close());
  const { request } = createClient(
    "http://127.0.0.1:" + server.address().port + "/forum/"
  );
  assert.deepEqual(await request("api/topic-summaries?sort=-createdAt"), {
    path: "/forum/api/topic-summaries?sort=-createdAt",
    accept: "application/vnd.api+json",
    version: "2026-08-31",
  });
  await assert.rejects(request("api/bad"), {
    status: 400,
    message: "Unknown sort field",
  });
  assert.deepEqual(await request("latest"), {
    path: "/forum/latest.json",
    accept: "application/json",
  });
});

test("a versioned session keeps the viewer across sparse token reads and stops on expiry", async (t) => {
  const seen = [];
  let expired = false;
  const server = createServer((req, res) => {
    const url = new URL(req.url, "http://forum.test");
    const token = url.searchParams.get("fields[sessions]") === "csrfToken";
    seen.push([
      req.method,
      url.pathname,
      req.headers["discourse-logged-in"],
      req.headers["x-csrf-token"],
    ]);
    res.setHeader("Content-Type", "application/vnd.api+json");
    if (expired) res.setHeader("Discourse-Logged-Out", "1");
    const attributes = token
      ? { csrfToken: "fresh" }
      : { currentUser: { id: 1 } };
    res.end(JSON.stringify({ data: { attributes } }));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => server.close());
  const client = createClient(
    "http://127.0.0.1:" + server.address().port + "/forum",
    { versionedSession: true }
  );
  await client.request("api/sessions/current");
  await client.request("api/discussion-posts/4/like", "POST");
  expired = true;
  await assert.rejects(
    client.request("api/discussion-posts/4/like", "DELETE"),
    { loggedOut: true }
  );
  assert.deepEqual(seen, [
    ["GET", "/forum/api/sessions/current", undefined, undefined],
    ["GET", "/forum/api/sessions/current", "true", undefined],
    ["POST", "/forum/api/discussion-posts/4/like", "true", "fresh"],
    ["GET", "/forum/api/sessions/current", "true", undefined],
  ]);
});

test(
  "versioned polling uses session positions, CSRF and per-topic cursors",
  { timeout: 5000 },
  async (t) => {
    const received = [];
    const server = createServer(async (req, res) => {
      res.setHeader("Content-Type", "application/vnd.api+json");
      if (req.url === "/api/sessions/current") {
        res.end(
          JSON.stringify({
            data: {
              attributes: {
                channelPositions: { "/latest": 3 },
                csrfToken: "session-token",
              },
            },
          })
        );
        return;
      }
      let body = "";
      for await (const chunk of req) body += chunk;
      received.push([
        req.url,
        req.headers["x-csrf-token"],
        JSON.parse(body).data.attributes,
      ]);
      res.end(
        JSON.stringify({
          data: {
            attributes: {
              events: [
                { channel: "/latest", messageId: 3, data: {} },
                { channel: "/topic/2", messageId: 5, data: { postId: 12 } },
              ],
            },
          },
        })
      );
    });
    await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
    t.after(() => server.close());
    const client = createClient("http://127.0.0.1:" + server.address().port, {
      versionedEvents: true,
    });
    const event = await new Promise((resolve, reject) => {
      const stop = client.subscribe(() => ({ "/topic/2": 4 }), resolve, reject);
      t.after(stop);
    });
    assert.equal(event.data.postId, 12);
    assert.equal(received.length, 1);
    const [[path, token, attributes]] = received;
    assert.equal(path, "/api/event-polls");
    assert.equal(token, "session-token");
    assert.match(attributes.clientId, /^[a-f0-9]{32}$/);
    assert.deepEqual(attributes.positions, { "/latest": 3, "/topic/2": 4 });
  }
);
