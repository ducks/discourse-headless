# Discourse frontend API audit

> This is the original baseline. See the [current client guide](../HEADLESS.md) and [two-origin browser check](browser-contract.cjs) for the changes that followed.

December 17, 2026 · `dev/headless` · base `e0942f593d84310f021904b638768eb20f00fece` plus the local headless changes in [the deployment guide](../HEADLESS.md). The local tracking ref for main was 45 commits ahead at audit time. The test container and worktree had matching base commits and file checksums.

**A same-origin forum client is practical today.** For a separately hosted browser client, fix cross-origin negotiation and the sign-in handoff first. For a stable public API, specify the handful of operations that let a new client boot, read a discussion and contribute. Rewriting the controllers would leave the largest observed gaps in place.

## Findings in priority order

### 1. A trusted browser origin can read the forum but cannot reproduce all of Ember's requests

With the Rails origin on port 3100 and only `DISCOURSE_CORS_ORIGIN=http://localhost:3000` configured alongside `DISCOURSE_ENABLE_CORS=true`, [Chromium](browser.txt) read `/latest.json` using `X-Requested-With` and rejected the same fetch with `Discourse-Logged-In`. A generic client can omit this header. The limitation matters when reusing the built-in client conventions.

[Four preflights](preflight.txt) all returned HTTP 200. Inspect the headers.

- The general middleware omits `Discourse-Logged-In`, `Api-Version` and the PATCH method. The versioned handler sets `Api-Version: 2026-08-31`. There are PATCH routes under `/api/data-explorer`. A browser cannot make that versioned request under the tested configuration.
- The branch exposes device authorization capabilities and `Retry-After`. Ember also reads `Discourse-Logged-Out`, `Discourse-Readonly` and `Discourse-Xhr-Redirect`. The shared expose list omits these.
- MessageBus answered the port 3000 origin with port 3063, the configured site origin. Its initializer reads the per-site list. The ordinary middleware also reads the global list. The poll response policy has its own allowed headers and no credential grant in this preflight. A working public topic fetch tells us little about authenticated live updates.

See [CORS](../../config/initializers/008-rack-cors.rb), [MessageBus](../../config/initializers/004-message_bus.rb#L29), [AJAX](../../frontend/discourse/app/lib/ajax.ts#L81) and [the versioned handler](../../frontend/discourse/app/data/handlers/json-api.ts).

**Next test**: run the same read, session expiry, scoped write and notification delivery in two browser origins. Include an unlisted origin, global-only and per-site configuration. Keep the existing authorization checks. Only expose headers the public client actually needs.

### 2. A client needs an explicit startup and authentication contract

The [application layout](../../app/views/layouts/application.html.erb#L96) embeds setup metadata, authentication results and preloaded JSON. The [standalone layout](../../app/views/layouts/headless.html.erb) replaces that shell. The API exposes many of the pieces individually. The [preloader](../../lib/application_layout_preloader.rb#L90) also includes topic tracking channel cursors, site write restrictions, user-specific upcoming changes, theme overrides, admin plugin visibility and plugin callbacks.

A concrete difference is that the [tracking action](../../app/controllers/users_controller.rb#L439) serializes the data array. Ember [initializes subscriptions](../../frontend/discourse/app/models/topic-tracking-state.ts#L1287) with a separate metadata object. The member probe got the array. I found no equivalent cursor in that response. A client that takes a snapshot, then subscribes, needs a way to avoid losing changes between those steps.

A signed-in GET to `/user-api-key/activate.json` returned a state. The HTML URL served the starter, which handles a topic path or falls back to latest. It cannot complete device consent. The same fallback affects email links, registration and recovery. OAuth completion also reads [an HTML data element](../../frontend/discourse/app/instance-initializers/auth-complete.js#L28). A backend route and a usable end-to-end flow are separate requirements.

**Next test**: start with no HTML preloads. Discover the site, determine session state and permissions, read the first topic, subscribe from an agreed cursor, and handle session expiry. Run against public and login-required sites. Decide which identity screens the server will host and which the client must implement. Reuse the existing permissions and [user key scopes](../../app/models/user_api_key_scope.rb).

### 3. HTTP status and response format vary by route

The [118 read probes](probes.tsv) cover 38 paths per role with a JSON suffix, plus three more request variants on seven paths per role. A regular account signed in through the session API. The client checked the returned username. No admin credentials were used.

| Request                                                                       | Observed behavior                                                                                                      |
| ----------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| GET /latest                                                                   | HTML even with the XHR header alone. A JSON suffix or explicit JSON Accept header returned the list.                   |
| GET /session/current.json                                                     | Guest received an empty plain-text 404. Member received JSON under current_user.                                       |
| GET /signup.json and /password-reset.json                                     | Guest received a 200 with JSON content type and zero bytes. These are page URLs. Registration uses a different action. |
| GET /notifications.json, /drafts.json, bookmarks and private messages         | Guest received a JSON 403. Member received JSON 200.                                                                   |
| GET /admin/site_settings.json and /admin/users/list/active.json               | Both roles received HTML 404s in development. This can be an intentional visibility boundary.                          |
| GET /session/2fa.json and /user-api-key/new.json without challenge parameters | JSON 400. Both endpoints require additional input.                                                                     |
| GET /user-api-key/activate.json                                               | Guest redirected. Member received JSON with state.                                                                     |

The [starter](../../public/headless/app.js#L16) calls `response.json()` before checking the status or body. A zero-byte response will throw. The [built-in wrapper](../../frontend/discourse/app/lib/ajax.ts#L197) also handles redirects, logout and a plain-text CSRF failure. The [browser trace](trace.tsv) recorded six 403s on profile PUTs. The Rails log reported failed CSRF verification. A subsequent PUT succeeded. This was an Ember session established through the test harness. The cause of the stale or missing token was not isolated.

**Next test**: assert status, content type, body shape and session state on success, guest, forbidden, unknown, expired and throttled requests. Handle empty bodies, redirects and non-JSON errors before parsing. Do not automatically replay an uncertain write.

## Coverage matrix

"Observed" refers to this run. "Source" identifies an implementation path whose full behavior still needs testing.

| Capability                                 | Evidence                                                                                                                                                                                                           | Remaining dependency or test                                                                                                                               |
| ------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Startup and discovery                      | Observed site, settings, basic info, banner, emoji and custom HTML reads                                                                                                                                           | Define the minimum stable bootstrap fields without sending theme HTML or staff-only data to every client.                                                  |
| Local session                              | Observed CSRF, password login, current user and session teardown request                                                                                                                                           | Verify logout invalidation, expiry and rotation under separate origins.                                                                                    |
| Registration and recovery                  | Observed honeypot response. Source in users and session controllers for creation, activation and reset                                                                                                             | Exercise email links, codes, account approval, invite-only and login-required sites.                                                                       |
| MFA, passkeys, OAuth and user keys         | Observed challenge errors and authorized activation state. Source in session and user API key controllers                                                                                                          | Complete challenges, redirects, consent, scope denial and revocation without Ember.                                                                        |
| Discovery and discussion                   | Observed latest, categories, tags, search, topic and user JSON. Ember followed a topic link using XHR                                                                                                              | Exercise pagination, hidden categories, deleted posts and long discussions. The starter loads one page.                                                    |
| Writing and moderation queue               | Existing [system tests](../../spec/system/headless_spec.rb) cover published and queued replies. [Post adapter](../../frontend/discourse/app/adapters/post.js#L12) sends nested_post                                | Specify the envelope. [Posts controller](../../app/controllers/posts_controller.rb#L856) also supports a bare post. Test editing, conflicts and rejection. |
| Uploads and composer                       | Source in [upload client](../../frontend/discourse/app/lib/uppy/uppy-upload.js#L42), multipart helper and [upload specs](../../spec/requests/api/uploads_spec.rb)                                                  | Exercise synchronous upload, remote completion, short URLs, errors and rich rendering. Upload roots are configurable.                                      |
| Drafts, bookmarks, notifications, messages | Observed paired guest and member reads, plus Ember notifications and bookmarks traffic                                                                                                                             | Verify save, resume, read markers, removal and private visibility with a second account.                                                                   |
| Unread state and realtime                  | Observed tracking arrays and same-origin MessageBus polls. Found 94 subscription call sites                                                                                                                        | Prove reconnect, cursor recovery, authorization and cross-origin delivery.                                                                                 |
| Moderation and administration              | Observed denial for non-staff. Source includes admin store paths and preloaded visiblePlugins                                                                                                                      | Run separate moderator and admin sessions, including a scoped moderator. No staff success claim.                                                           |
| Plugins and themes                         | Observed chat channel metadata. Scanned bundled JS, service workers and themes                                                                                                                                     | Exercise enabled and disabled plugins. Theme and plugin UI tied to Ember needs an alternative renderer.                                                    |
| Static content and embedded views          | [Static page model](../../frontend/discourse/app/models/static-page.ts#L27) explicitly requests HTML. [Topic list adapter](../../frontend/discourse/app/adapters/topic-list.js#L7) falls back from preload to JSON | Classify expected HTML, RSS and download routes separately from JSON contracts.                                                                            |

## How much of the client is covered by API specs?

The scan considered 5,081 tracked JS, TS and Glimmer source files and parsed 1,272 with relevant markers. It found 1,126 transport and request-builder sites. Of those, 970 yielded a method and normalized path, collapsing to 775 distinct pairs. The other 156 include 29 unresolved methods and 127 dynamic, relative or external targets.

| Source area                    | Sites | Distinct pairs | Rails candidates | Also in API specs | Unmatched pairs | Unresolved sites |
| ------------------------------ | ----: | -------------: | ---------------: | ----------------: | --------------: | ---------------: |
| Core including shared packages |   453 |            312 |              308 |                39 |               4 |               72 |
| Admin                          |   243 |            192 |              191 |                15 |               1 |               25 |
| Bundled plugins                |   405 |            282 |              273 |                 5 |               9 |               59 |
| Bundled themes                 |    25 |             20 |               20 |                 6 |               0 |                0 |
| Combined, deduplicated         | 1,126 |            775 |              761 |                59 |              14 |              156 |

Of the 761 route candidates, **59 have a matching method and path in the scanned rswag definitions**. The other 702 deserve classification before deciding which to support publicly. This measures exact overlap with one documentation source. It does not measure API availability, total test coverage or progress toward headless support. Internal endpoints, plugin operations and alternate path aliases contribute to the difference.

The scanner found 95 distinct [rswag operations](openapi.tsv). A route such as GET /latest can be in these specs and work in a browser while the corresponding Ember call uses a computed URL. POST /users and POST /u also differ as strings. These cases make the automatic overlap conservative. Conversely, a route match ignores constraints, authorization, request data and response schema and may overstate compatibility.

## Triage of all 14 unmatched pairs

The source column in [calls.tsv](calls.tsv) links each expression to a file and line. Filter the Rails candidate column by `unmatched`.

| Pair or family                                                                      | Assessment                                                                                                                                                                                                                                                                                                                               |
| ----------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| PUT /posts/:id/bookmark                                                             | [User stream](../../frontend/discourse/app/components/user-stream.gjs#L88) calls [updateBookmark](../../frontend/discourse/app/models/post.ts#L325) with false. The [route](../../config/routes.rb#L1409) registers DELETE there, and the model already has destroyBookmark. Reproduce removal through that UI before fixing the caller. |
| PUT /discourse-post-event/events/:id                                                | The service defines updateEvent. [Plugin routes](../../plugins/discourse-events/config/routes.rb#L14) offer show and destroy at this path. I found no direct call to this service method. Check for dead code before adding a route.                                                                                                     |
| POST /srv/pv                                                                        | [Request tracker middleware](../../lib/middleware/request_tracker.rb#L609) handles the beacon outside the controller table.                                                                                                                                                                                                              |
| POST /admin/plugins/discourse-data-explorer/queries/:id/run.csv                     | The mounted run action accepts CSV. The scan preserves the explicit CSV suffix.                                                                                                                                                                                                                                                          |
| GET /admin/email-logs/:status and GET /groups/:name/:type                           | Status and type select literal routes such as sent, received, posts or mentions.                                                                                                                                                                                                                                                         |
| PUT /posts/:id/:field                                                               | Field selects operations such as locked, wiki and notice.                                                                                                                                                                                                                                                                                |
| GET and PUT /policy/:action                                                         | The plugin names accepted, not-accepted, accept and unaccept individually.                                                                                                                                                                                                                                                               |
| POST /boards/api/boards/:id/:action and POST /captcha/:provider/create              | Archive and unarchive, or a provider-specific path, are resolved at runtime.                                                                                                                                                                                                                                                             |
| DELETE /discourse-ai/ai-bot/:collection/:key and POST /discourse-ai/ai-helper/:mode | The caller selects a concrete collection or suggestion action.                                                                                                                                                                                                                                                                           |
| GET /discourse-reactions/posts/:list                                                | The plugin has separate reactions and reactions-received routes.                                                                                                                                                                                                                                                                         |

## Evidence and reproduction

- [Calls](calls.tsv), [indirect dependencies](indirect.tsv), [API operations](openapi.tsv) and [summary](summary.tsv) are generated by [scan.cjs](scan.cjs). The separate indirect inventory contains 173 store calls, 131 persistence calls, 66 preload references, 94 subscription sites and 14 request dispatch sites. A local createRecord, cache hit or subscription need not produce an HTTP request.
- [Ember traffic](trace.tsv) contains 80 distinct response observations across guest and member navigation and the final cross-origin check. The page column is the current navigation step when the response arrived. It may include a previous page's background work. The last fetch belongs to the cross-origin check. Documents, XHR, fetch, ping and event sources are included. Query strings, cookies, bodies and static asset downloads are excluded.
- [Read probes](probes.tsv) record up to four top-level keys or a body classification. [Browser result](browser.txt) and [preflight headers](preflight.txt) cover CORS. The headless server ran on 3000. The Ember server ran on 3100 with the same development database and bundled plugins. The server's configured public origin was 3063.

From the repo root after installing dependencies, use a Rails environment with the desired plugins loaded. The route dump and file list may be copied between matching checkouts.

```sh
bin/rails routes > /tmp/routes.txt
git ls-files > /tmp/files.txt
node docs/headless-audit/scan.cjs /tmp/routes.txt < /tmp/files.txt
```

The scanner masks Glimmer templates with content-tag and parses script bodies with Babel. It handles common ajax, fetch, beacon, upload, chat, event and WarpDrive patterns. It indexes controller actions including mounted engines, expands simple optional segments, excludes broad wildcard routes and normalizes parameter names, query strings and JSON suffixes. A pattern result allows a literal client segment to match a Rails parameter. The rswag index reads literal path and HTTP verb blocks under spec/requests/api. Source areas follow file locations. The same operation can occur in multiple areas.

For the live samples, use a disposable public development database and a regular local account. Use the same checkout on both ports. Set `DISCOURSE_HEADLESS=true` on 3000. On 3100 use the default Ember build, `DISCOURSE_ENABLE_CORS=true` and `DISCOURSE_CORS_ORIGIN=http://localhost:3000`. Supply a private JSON file outside the repo containing login, password and a numeric topic ID. The browser follows a topic link, which can record views, clear pins and update profile preferences. Review generated artifacts before sharing.

```sh
d=docs/headless-audit
node "$d/probe.cjs" /tmp/browser-check.json > /tmp/probes.tsv
node "$d/trace.cjs" /tmp/browser-check.json > /tmp/trace.tsv 2> /tmp/browser.txt
bash "$d/preflight.sh" > /tmp/preflight.txt
```

**Limits.** This is a source inventory plus sampled traffic. Arbitrary wrappers, computed methods and URLs, template-only interactions, service-specific adapters, redirects, plugin configuration and user-dependent paths require runtime coverage. A trace counts responses in a bounded navigation window. It cannot establish that every reachable request ran. No full regression suite, staff workflow, private-site deployment, third-party theme or production traffic capture was part of this audit.
