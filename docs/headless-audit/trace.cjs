// Run against the same disposable development database as probe.cjs.
const fs = require("node:fs");
const assert = require("node:assert/strict");
const { chromium } = require(
  require.resolve("playwright", {
    paths: [process.cwd() + "/frontend/playwright-runner"],
  })
);
const { login, password, topic } = JSON.parse(fs.readFileSync(process.argv[2]));
const origin = "http://localhost:3100";
async function run() {
  const browser = await chromium.launch({
    executablePath: process.env.CHROMIUM || "/usr/bin/chromium",
  });
  const page = await browser.newPage();
  const api = page.request;
  const rows = new Set(["role\tpage\ttransport\tmethod\tpath\tstatus\ttype"]);
  let role = "guest",
    step = "bootstrap";
  function mask(s) {
    return s
      .replace(/\/message-bus\/[^/]+\/poll/, "/message-bus/:client/poll")
      .replaceAll(login, ":user")
      .replace(/\/t\/[^/]+\/\d+$/, "/t/:slug/:id")
      .replace(/\/\d+(?=\.|\/|$)/g, "/:id");
  }
  page.on("response", (res) => {
    const url = new URL(res.url()),
      req = res.request(),
      kind = req.resourceType();
    if (
      url.origin !== origin ||
      !["document", "xhr", "fetch", "ping", "eventsource"].includes(kind) ||
      url.pathname.startsWith("/mini-profiler")
    )
      return;
    rows.add(
      [
        role,
        step,
        kind,
        req.method(),
        mask(url.pathname),
        res.status(),
        res.headers()["content-type"]?.split(";")[0] || "-",
      ].join("\t")
    );
  });
  const csrf = async () => ({
    "X-Requested-With": "XMLHttpRequest",
    "X-CSRF-Token": (
      await (await api.get(origin + "/session/csrf.json")).json()
    ).csrf,
  });
  try {
    for (role of ["guest", "member"]) {
      if (role === "member") {
        const res = await api.post(origin + "/session.json", {
          headers: await csrf(),
          data: { login, password },
        });
        assert(res.ok());
        assert.equal(
          (await (await api.get(origin + "/session/current.json")).json())
            .current_user.username,
          login
        );
      }
      for (const path of [
        "/latest",
        "/categories",
        "/t/" + topic,
        "/search?q=standalone",
        "/u/" + login + "/summary",
        ...(role === "member"
          ? [
              "/u/" + login + "/notifications",
              "/u/" + login + "/preferences/account",
              "/u/" + login + "/activity/bookmarks",
            ]
          : []),
      ]) {
        step = mask(path.split("?")[0]);
        await page.goto(origin + path, {
          timeout: 90000,
          waitUntil: "domcontentloaded",
        });
        await page.waitForSelector("#main-outlet", { timeout: 60000 });
        if (step === "/latest") {
          await page.waitForSelector(".topic-list-item", { timeout: 60000 });
          await page.locator(".topic-list-item a.title").first().click();
          await page.waitForSelector("article[data-post-id]", {
            timeout: 60000,
          });
        }
        await page.waitForTimeout(1500);
      }
    }
    await page.goto("http://localhost:3000/");
    const cors = await page.evaluate(async (origin) => {
      const req = async (headers) => {
        try {
          return (await fetch(origin + "/latest.json", { headers })).status;
        } catch (error) {
          return error.name;
        }
      };
      return [
        await req({ "X-Requested-With": "XMLHttpRequest" }),
        await req({ "Discourse-Logged-In": "true" }),
      ];
    }, origin);
    console.error(
      "Allowed origin GET with XHR header, then Discourse-Logged-In",
      cors
    );
  } finally {
    console.log([...rows].join("\n"));
    try {
      if (role === "member")
        await api.delete(origin + "/session/" + login + ".json", {
          headers: await csrf(),
        });
    } finally {
      await browser.close();
    }
  }
}
run().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
