// Run inside a disposable local development site with a regular test account.
const fs = require("node:fs");
const assert = require("node:assert/strict");
const { request } = require(
  require.resolve("playwright", {
    paths: [
      process.cwd() + "/frontend/discourse",
      process.cwd() + "/frontend/playwright-runner",
    ],
  })
);
const { login, password, topic } = JSON.parse(fs.readFileSync(process.argv[2]));
assert.match(login, /^\w+$/);
assert(Number.isInteger(topic));
const cases = [
  "/site/basic-info",
  "/site",
  "/site/settings",
  "/site/emoji",
  "/site/banner",
  "/session/current",
  "/session/csrf",
  "/session/hp",
  "/latest",
  "/categories",
  "/tags",
  "/groups",
  "/badges",
  "/directory_items?period=weekly&order=likes_received",
  "/search?q=standalone",
  "/t/" + topic,
  "/u/" + login,
  "/u/" + login + "/topic-tracking-state",
  "/u/" + login + "/private-message-topic-tracking-state",
  "/u/" + login + "/user-menu-bookmarks",
  "/session/2fa",
  "/site/custom_html",
  "/notifications",
  "/drafts",
  "/u/" + login + "/bookmarks",
  "/topics/private-messages/" + login,
  "/user_actions?username=" + login,
  "/review",
  "/admin/site_settings",
  "/admin/users/list/active",
  "/chat/api/me/channels",
  "/about",
  "/login",
  "/signup",
  "/password-reset",
  "/user-api-key/activate",
  "/user-api-key/new",
  "/missing-audit-page",
];
async function run() {
  const api = await request.newContext({
    baseURL: "http://localhost:3000",
    maxRedirects: 0,
  });
  const rows = ["role\trequest\tstatus\ttype\tshape"];
  const xhr = { "X-Requested-With": "XMLHttpRequest" };
  const csrf = async () => ({
    ...xhr,
    "X-CSRF-Token": (await (await api.get("/session/csrf.json")).json()).csrf,
  });
  try {
    for (const role of ["guest", "member"]) {
      if (role === "member") {
        const res = await api.post("/session.json", {
          headers: await csrf(),
          data: { login, password },
        });
        assert(res.ok());
        const me = await (await api.get("/session/current.json")).json();
        assert.equal(me.current_user.username, login);
      }
      for (const path of cases) {
        const json = path.replace(/(?=\?|$)/, ".json");
        const formats = [[json, {}]];
        if (
          [
            "/latest",
            "/login",
            "/signup",
            "/user-api-key/activate",
            "/password-reset",
            "/session/current",
            "/missing-audit-page",
          ].includes(path)
        ) {
          formats.push(
            [path, {}],
            [path, xhr],
            [path, { Accept: "application/json" }]
          );
        }
        for (const [url, headers] of formats) {
          const res = await api.get(url, { headers, maxRedirects: 0 });
          const type = res.headers()["content-type"]?.split(";")[0] || "-";
          const body = await res.text();
          let shape = body ? "other" : "empty";
          if (body && type.includes("json")) {
            const value = JSON.parse(body);
            shape = Array.isArray(value)
              ? "array"
              : Object.keys(value || {})
                  .slice(0, 4)
                  .join(",") || "scalar/empty";
          } else if (body.includes("/headless/app.js")) {
            shape = "starter shell";
          }
          rows.push(
            [
              role,
              url.replace(login, ":user").replace("/t/" + topic, "/t/:id") +
                (headers === xhr
                  ? " XHR"
                  : headers.Accept
                    ? " AcceptJSON"
                    : ""),
              res.status(),
              type,
              shape,
            ].join("\t")
          );
        }
      }
    }
  } finally {
    try {
      await api.delete("/session/" + login + ".json", {
        headers: await csrf(),
      });
    } finally {
      await api.dispose();
    }
  }
  console.log(rows.join("\n"));
}
run().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
