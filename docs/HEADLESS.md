# Running Discourse with your own frontend

Discourse serves its usual Ember client by default. You can use the JSON API from another client in either mode. To replace Ember on the forum domain, set `DISCOURSE_HEADLESS=true` during the build and at runtime.

## Try it locally

Start with a configured Discourse checkout, PostgreSQL and Redis. Run these commands from the repository root.

```sh
export DISCOURSE_HEADLESS=true
bundle install
pnpm install --frozen-lockfile
bin/rake db:migrate
bin/rails server
```

Open the Rails origin directly. You can leave the Ember development server stopped. Discourse still builds the server-side Markdown and asset processors from the workspace. Keep the frontend sources and dependencies available during the build.

In production, pass the same environment variable to `bin/rake assets:precompile`, Rails and background workers. Serve `public/headless/` as static files alongside the usual public files. To switch back, unset the variable, rebuild assets and restart.

## Replace the starter

- Edit `public/headless/style.css` to change the design.
- Edit `public/headless/app.js` to change routing and API calls. The module resolves the forum base path relative to its own URL.
- Edit `app/views/layouts/headless.html.erb` to change the markup or load your own bundle. Preserve the script nonce and the site base path. Keep user data escaped.

The starter shows recent topics, the first page of each discussion, plain text replies, moderation queue feedback and live updates. It includes account creation, activation, password recovery, local and email login, TOTP, backup codes, security keys, passkeys, provider callbacks and user key consent. The server decides which methods are available. Rich post rendering, pagination, moderation tools, admin pages and plugin-specific screens still need their own UI. Ember theme components depend on Ember.

Keep the server-hosted login, callback and consent pages when building a separate client. The starter splits those screens between `auth.js` and `consent.js`. The reusable `client.js` module has no dependency on the page markup or Ember.

## Use the API

### Versioned session bootstrap

Use `GET /api/sessions/current` with `Api-Version: 2026-08-31` and `Accept: application/vnd.api+json`. The resource always has ID `current`. Read the viewer's ID and username from `data.attributes.currentUser`, which is null for guests. Never cache this response across viewers.

```js
const client = createClient(new URL("/forum/", location.href), {
  versionedSession: true,
});
const { data } = await client.request("api/sessions/current");
const { currentUser, categories, loginRequired, localLoginEnabled } =
  data.attributes;
```

When subscribing, use the document passed to the first callback instead of making a separate startup request. The client uses `channelPositions` to start MessageBus polling. On a login-required site, guests receive empty categories and positions. Show a sign-in screen and start a new subscription after login. If `localLoginEnabled` is false, send the visitor to the forum's login page.

Each category includes `id`, `name`, `color`, `topicCount` and `canCreateTopic`. The list follows Discourse's initial category visibility and lazy-loading rules. The server checks permissions again on writes.

With `versionedSession` enabled, cookie clients request `?fields[sessions]=csrfToken` on the session endpoint before writes. API keys receive no usable CSRF token. Existing clients default to `/site/bootstrap.json` and `/session/csrf.json`.

### Browser login and logout

Use `POST /api/sessions` with a session cookie and CSRF token. Put credentials in the request body. Login and logout both return 204 on success. Reload the session snapshot and restart subscriptions after either action.

```js
await client.request("api/sessions", "POST", {
  data: { type: "sessions", attributes: { login, password } },
});
```

If the response is 403 and `errors[0].meta.secondFactorRequired` is true, ask for a code. Use `totpEnabled` and `backupEnabled` to choose which options to offer. Resubmit the credentials with `secondFactorMethod` set to 1 for an authenticator or 2 for a backup code and `secondFactorToken` set to the code as a string. Use the forum login page for SSO and security keys. The native session handlers enforce account checks, second factors and rate limits across both login routes.

For logout, call `client.request("api/sessions/current", "DELETE")`. Session changes reject API keys. A client using a user API key should use its existing consent and revocation flow.

### Versioned live updates

Pass `{ versionedEvents: true }` to `createClient` to enable both the versioned session and event endpoints. The subscriber reuses the snapshot's CSRF token for event requests. It polls every three seconds after each successful response. This adds regular Rails requests even when the forum is idle. Clients that leave this option off keep the native MessageBus transport.

`POST /api/event-polls` accepts a JSON:API document with type `event-polls`. Set `data.attributes.clientId` to 32 random lowercase hexadecimal characters per subscription. Set `data.attributes.positions` to a map of 1 to 32 channel names and nonnegative integer cursors. Start with `channelPositions` from the session and add `/topic/:id` with the discussion's `meta.messageBusLastId` when viewing a topic.

The response contains `data.attributes.events`. Each event has `channel`, `messageId` and `data`. Advance each cursor after processing its event. A `/__status` event supplies updated positions in `data`. If a cursor moves backwards, reload the snapshot. The server checks discussion access and applies MessageBus audience filters.

### Versioned JSON:API feed

Use `GET /api/topic-summaries` for feed cards and `GET /api/topic-summaries/:id` for one card. Both routes use the viewer's latest feed permissions and exclude unlisted topics, private messages and hidden opening posts. A login-required site requires authentication. The feed defaults to descending activity without pin promotion.

```sh
curl -g -H 'Api-Version: 2026-08-31' -H 'Accept: application/vnd.api+json' \
  'http://localhost:3000/api/topic-summaries?sort=-createdAt&page[size]=6'
```

The starter sends these headers for `client.request("api/topic-summaries")`. Each entry in `data` has a string `id` and camelCase `attributes`. Use `likeCount` for the whole topic and `opLikeCount`, `opLiked` and `firstPostId` for the opening post. Render the excerpt as plain text.

Follow `links.next` for cursor pagination (30 per page by default, up to 50). Keep requests on the configured forum origin. Use `filter[categoryId]=5` to select a category, `fields[topic-summaries]=title,categoryId` to select fields and `sort=-likeCount` to rank by likes.

### Versioned discussion reads

Use the same version and media type for a discussion. Pass `include=posts` to load the opening post and replies with the topic.

```js
const { data, included, meta } = await client.request(
  "api/discussions/123?include=posts"
);
const posts = included.toSorted(
  (a, b) => a.attributes.postNumber - b.attributes.postNumber
);
const canReply = data.attributes.canReply === true;
const positions = { [`/topic/${data.id}`]: meta.messageBusLastId };
```

Return `positions` from the subscription's initial load callback. Rails samples the topic channel before reading posts so events during the request can be replayed. Treat the absence of `canReply` as read-only.

The first page contains up to 20 visible regular posts ordered by post number. For the next page, apply the query string from `data.relationships.posts.links.next` to `/api/discussions/123/posts` to get full post resources. The relationship link itself returns identifiers. Continue with the collection's `links.next` until it is empty. Fetch a single post at `/api/discussion-posts/:id`.

The discussion and post routes use the same listed topics as the feed. Hidden posts, deleted posts and whispers are excluded. The body is cooked HTML. Relay renders its text content.

### Versioned discussion writes

Sign in before writing. The starter sends the API version, JSON:API media type for request bodies and a CSRF token for session writes. Use numeric category IDs, topic IDs and post numbers in attributes. The top-level resource ID in a response is a string.

| Request | Input | Success |
| --- | --- | --- |
| POST /api/discussions | `title`, `categoryId`, `raw` | 201 with the discussion |
| POST /api/discussion-posts | `topicId`, `raw`, optional `replyToPostNumber` | 201 with the post |
| POST /api/discussion-posts/:id/like | No body | 204 |
| DELETE /api/discussion-posts/:id/like | No body | 204 |

Both creation routes accept `typingDurationMsecs`. Measure the elapsed time from the first edit so Discourse can apply its first-post checks. A post awaiting moderation returns 202 with `meta.action` set to `enqueued`. Wait for publication before linking to a resource. A validation failure returns 422 with an `errors` array.

```js
const result = await client.request("api/discussion-posts", "POST", {
  data: {
    type: "discussion-posts",
    attributes: {
      topicId: 123,
      replyToPostNumber: 2,
      raw: draft,
      typingDurationMsecs: Math.round(performance.now() - firstEdit),
    },
  },
});
```

For topic creation use `type: "discussions"`. Likes use the post ID, which can differ from its number within a topic. A successful like or unlike has no response body. Refresh the relevant card or discussion to read its updated count.

### Existing JSON routes

Requests below are relative to the forum base path. Use the JSON suffix and check the HTTP status and response body. The server still applies site visibility, permissions and rate limits.

| Request                   | Purpose                                                                    |
| ------------------------- | -------------------------------------------------------------------------- |
| GET /site/basic-info.json | Site identity and login requirement                                        |
| GET /site/bootstrap.json  | Versioned startup state and channel positions for this viewer              |
| GET /site.json            | Categories and site metadata visible to the viewer                         |
| GET /latest.json          | Read topic_list.topics and follow topic_list.more_topics_url for more      |
| GET /t/123.json           | Read post_stream.posts and post_stream.stream                              |
| GET /session/current.json | Signed-in user, or 404 when anonymous on a public site                     |
| POST /posts.json          | Send raw and topic_id to reply, or raw, title and category for a new topic |

For a same-origin browser, fetch `/session/csrf.json` with the session cookie before a write. Send its csrf value as `X-CSRF-Token`. The starter also sets `X-Requested-With: XMLHttpRequest`. Refresh the token after session changes.

For a separate browser origin, set `DISCOURSE_ENABLE_CORS=true` and list trusted origins in `DISCOURSE_CORS_ORIGIN` separated by commas, including scheme and port. Restart Rails. A same-origin reverse proxy simplifies cookie handling. For an independent authenticated client, use a scoped user API key with `User-Api-Key` and `User-Api-Client-Id`. Never ship an admin API key to the browser. A client can check the supported authorization flow with `HEAD /user-api-key/new` and read `Auth-Api-Version` and `Auth-Api-Device-Code`. The forum hosts consent at `/user-api-key/new` and `/user-api-key/activate`.

## Build a client

Copy [client.js](../public/headless/client.js) into your project. Pass the forum root including any subfolder. This example follows a discussion and refreshes its state after a disconnect.

```js
import { createClient } from "./client.js";

const forum = createClient("https://forum.example.org/community/");
const topicId = 123;
const channel = "/topic/" + topicId;
const stop = forum.subscribe(
  async ({ version, data }) => {
    if (version !== 1) throw new Error("Unknown bootstrap version");
    console.log(data.siteSettings.title, data.currentUser?.username);
    const topic = await forum.request("t/" + topicId);
    console.log(topic.title, topic.post_stream.posts);
    return { [channel]: topic.message_bus_last_id };
  },
  async (event) => {
    if (event.channel === channel) {
      const topic = await forum.request("t/" + topicId);
      console.log(topic.post_stream.posts);
    }
  },
  (error) => console.error(error.status, error.message)
);
window.addEventListener("pagehide", stop, { once: true });
```

- Bootstrap returns `version`, `base_url`, `base_path`, `locale` and `data`. The envelope is versioned. Nested site, user and plugin serializers can evolve. Values are already decoded. Use `site`, `siteSettings`, `isReadOnly` and the permissions on individual resources. Never inject plugin data as HTML. Keep responses private.
- Public guests receive public channel positions. A member also gets `currentUser`, `topicTrackingStates` and member channels in `topicTrackingStateMeta`. A login-required forum can return 403 before login. Start with `site/basic-info` and send guests to the forum login page.
- The subscriber tracks the notification and topic tracking cursors automatically. Return any additional channel positions from the snapshot callback. Events can overlap the snapshot. Treat them as invalidations or deduplicate by channel and message ID. Redis retention is finite. After transport failures the client takes a new snapshot and resumes from its positions. Call the returned function to cancel polling.
- For cookie sessions, the client fetches CSRF tokens and signals an established login after bootstrap. Browser cookie policies still apply. For a user key, pass `{key, clientId}` as the second argument to `createClient`. This omits cookies. Read-only subscriptions require both `read` and `message_bus` scopes. Request `write` only for clients that need it. A key limited to a single feature cannot fetch the full bootstrap.
- The HTTP client adds `.json` to legacy JSON paths and sends version headers for `api/` paths. It returns `null` for empty success and throws `ForumError` with `status`, `body`, `loggedOut`, `redirected` and `retryAfter` for unsuccessful responses. A browser can hide the original status of a redirect. Network errors propagate separately. Clear private state on logout. Check the resulting state before retrying an interrupted write.

## Verify locally

Run `node --test spec/headless_client_test.mjs` and `bin/rspec spec/system/headless_spec.rb spec/requests/site_controller_spec.rb spec/integration/message_bus_spec.rb` in the development environment.

For a disposable browser test, run headless Rails on localhost port 3000 with CORS enabled for `http://localhost:3100` only. Start Redis and Sidekiq. Provide an eligible test account and a writable topic in a private JSON file with keys `login`, `password` and numeric `topic`. Run `node docs/headless-audit/browser-contract.cjs /path/to/test-account.json` from the repository root. Set `CHROMIUM` to the browser executable if needed. The script uses ports 3100 and 3101, issues a temporary user key, writes a real reply, checks event delivery and reconnect, then revokes the key. It intentionally triggers an origin denial, an offline error and a revoked-key rejection.
