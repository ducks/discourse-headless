// Run only against a disposable local forum. Creates a reply and revokes the test key.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const crypto = require("node:crypto");
const { chromium } = require(
  require.resolve("playwright", {
    paths: [process.cwd() + "/frontend/playwright-runner"],
  })
);
const { login, password, topic } = JSON.parse(fs.readFileSync(process.argv[2]));
const root = "http://localhost:3000/";
async function run() {
  const servers = [3100, 3101].map((port) =>
    require("node:http")
      .createServer((req, res) => {
        if (req.url === "/client.js") {
          res.setHeader("Content-Type", "text/javascript");
          res.end(fs.readFileSync("public/headless/client.js"));
        } else {
          res.setHeader("Content-Type", "text/html");
          res.end("<title>Reader</title>");
        }
      })
      .listen(port, "127.0.0.1")
  );
  const browser = await chromium.launch({
    executablePath: process.env.CHROMIUM || "/usr/bin/chromium",
  });
  try {
    const context = await browser.newContext();
    context.setDefaultTimeout(60000);
    const page = await context.newPage();
    page.on("pageerror", (e) => console.error(e.message));
    page.on("console", (m) => {
      if (m.type() === "error") console.error(m.text().slice(0, 180));
    });
    await page.goto("http://localhost:3101/");
    assert.equal(
      await page.evaluate(
        async (root) =>
          fetch(root + "latest.json", { credentials: "include" }).then(
            () => true,
            () => false
          ),
        root
      ),
      false
    );
    await page.goto("http://localhost:3100/");
    await page.evaluate(async (root) => {
      window.client = (await import("/client.js")).createClient(root);
    }, root);
    const call = (...args) =>
      page.evaluate((args) => client.request(...args), args);
    assert.equal((await call("site/bootstrap")).data.currentUser, undefined);
    await call("session", "POST", { login, password });
    const user = (await call("site/bootstrap")).data.currentUser;
    assert.equal(user.username.toLowerCase(), login.toLowerCase());
    console.log("Origin, session and bootstrap passed");
    const { privateKey, publicKey } = crypto.generateKeyPairSync("rsa", {
      modulusLength: 2048,
    });
    const clientId = crypto.randomBytes(16).toString("hex");
    const nonce = crypto.randomBytes(12).toString("hex");
    const grant = await call("user-api-key/device", "POST", {
      client_id: clientId,
      nonce,
      application_name: "Local reader",
      public_key: publicKey.export({ type: "spki", format: "pem" }),
      padding: "oaep",
      scopes: "read,write",
      expires_in_seconds: 3600,
    });
    const forum = await context.newPage();
    await forum.goto(root + "user-api-key/activate");
    await forum.fill("[name=code]", grant.user_code);
    await forum.click("main button");
    await forum.getByRole("button", { name: "Allow", exact: true }).click();
    await forum.getByText(/Access granted/).waitFor();
    const result = await call("user-api-key/device/poll", "POST", {
      device_code: grant.device_code,
    });
    assert.equal(result.status, "authorized");
    const payload = JSON.parse(
      crypto.privateDecrypt(privateKey, Buffer.from(result.payload, "base64"))
    );
    assert.equal(payload.nonce, nonce);
    await page.evaluate(
      async (opts) => {
        window.keyClient = (await import("/client.js")).createClient(
          opts.root,
          opts
        );
      },
      { root, clientId, key: payload.key }
    );
    const scoped = (...args) =>
      page.evaluate((args) => keyClient.request(...args), args);
    try {
      await forum.click("#logout button");
      await forum.waitForSelector("#login");
      assert.equal(
        await page.evaluate(async () => {
          try {
            await client.request("site/bootstrap");
          } catch (error) {
            return error.loggedOut;
          }
          return false;
        }),
        true
      );
      assert.equal((await call("site/bootstrap")).data.currentUser, undefined);
      assert.equal(
        (await scoped("site/bootstrap")).data.currentUser.id,
        user.id
      );
      console.log("Consent, logout and scoped bootstrap passed");
      page.on("response", async (r) => {
        if (r.url().includes("message-bus"))
          console.log(
            "poll",
            r.status(),
            (await r.json().catch(() => [])).map((e) => e.channel)
          );
      });
      await page.evaluate((topic) => {
        window.snapshots = 0;
        window.events = [];
        window.errors = [];
        window.stopClient = keyClient.subscribe(
          async () => {
            const view = await keyClient.request("t/" + topic);
            snapshots++;
            return { ["/topic/" + topic]: view.message_bus_last_id };
          },
          (event) => events.push(event),
          (error) => errors.push(error.message)
        );
      }, topic);
      await page.waitForFunction(() => snapshots > 0 || errors.length);
      console.log(await page.evaluate(() => ({ snapshots, errors })));
      await scoped("posts", "POST", {
        topic_id: topic,
        raw: "Cross-origin discussion reply " + Date.now(),
      });
      await page.waitForFunction(
        (id) =>
          events.some((e) => e.channel === "/topic/" + id) || errors.length,
        Number(topic)
      );
      assert.deepEqual(await page.evaluate(() => errors), []);
      console.log("Scoped write and live event passed");
      await context.setOffline(true);
      await page.waitForFunction(() => errors.length);
      await context.setOffline(false);
      await page.waitForFunction(() => snapshots > 1);
      await page.evaluate(() => stopClient());
      console.log("Reconnect passed");
    } finally {
      await context.setOffline(false);
      await scoped("user-api-key/revoke", "POST", {});
    }
    await assert.rejects(() => scoped("site/bootstrap"));
    console.log("Revocation passed");
  } finally {
    await browser.close();
    for (const server of servers) server.close();
  }
}
run().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
