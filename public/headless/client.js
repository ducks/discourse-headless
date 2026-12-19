export class ForumError extends Error {
  constructor(response, body, problem) {
    const errors = body?.friendly_messages || body?.errors;
    const messages = Array.isArray(errors)
      ? errors
      : Object.values(errors || {}).flat();
    const detail = [
      body?.error,
      body?.message,
      ...messages.map((item) => item?.detail || item?.title || item),
    ].find((value) => typeof value === "string" && value);
    super(
      detail || problem || response.statusText || "HTTP " + response.status
    );
    this.status = response.status;
    this.body = body;
    this.retryAfter = response.headers.get("Retry-After");
    this.loggedOut = response.headers.has("Discourse-Logged-Out");
    this.redirected =
      response.type === "opaqueredirect" ||
      (response.status >= 300 && response.status < 400) ||
      response.headers.has("Discourse-Xhr-Redirect");
  }
}

export function createClient(
  root,
  {
    key,
    clientId,
    versionedEvents = false,
    versionedSession = versionedEvents,
  } = {}
) {
  if (versionedEvents && !versionedSession)
    throw new TypeError("Versioned events require a versioned session");
  const base = new URL(root);
  if (!base.pathname.endsWith("/")) base.pathname += "/";
  const sessionPath = "api/sessions/current";

  let loggedIn = false;

  async function request(path, method = "GET", data, signal, eventToken) {
    const url = new URL(path, base);
    if (url.origin !== base.origin || !url.pathname.startsWith(base.pathname)) {
      throw new TypeError("Invalid forum path");
    }
    const poll = url.pathname.startsWith(base.pathname + "message-bus/");
    const jsonApi = url.pathname.startsWith(base.pathname + "api/");
    if (!poll && !jsonApi && !url.pathname.endsWith(".json"))
      url.pathname += ".json";
    const headers = {
      Accept: jsonApi ? "application/vnd.api+json" : "application/json",
      "X-Requested-With": "XMLHttpRequest",
    };
    if (jsonApi) headers["Api-Version"] = "2026-08-31";
    if (key) {
      headers["User-Api-Key"] = key;
      if (clientId) headers["User-Api-Client-Id"] = clientId;
    } else if (eventToken) {
      headers["X-CSRF-Token"] = eventToken;
    } else if (!poll && !["GET", "HEAD"].includes(method)) {
      const token = await request(
        versionedSession
          ? sessionPath + "?fields[sessions]=csrfToken"
          : "session/csrf",
        "GET",
        undefined,
        signal
      );
      headers["X-CSRF-Token"] = versionedSession
        ? token.data.attributes.csrfToken
        : token.csrf;
    }
    if (loggedIn && !key) headers["Discourse-Logged-In"] = "true";
    if (poll) headers["Dont-Chunk"] = "true";
    if (data !== undefined) headers["Content-Type"] = headers.Accept;
    const response = await fetch(url, {
      method,
      headers,
      signal,
      redirect: "manual",
      credentials: key ? "omit" : "include",
      body: JSON.stringify(data),
    });
    if (response.headers.has("Discourse-Logged-Out")) loggedIn = false;
    if (
      response.type === "opaqueredirect" ||
      response.headers.has("Discourse-Xhr-Redirect")
    ) {
      throw new ForumError(response, null, "Redirect");
    }
    const text = await response.text();
    let result = null;
    if (text.trim()) {
      const type = response.headers.get("Content-Type") || "";
      if (!poll && !/[/+]json\b/i.test(type)) {
        throw new ForumError(
          response,
          null,
          response.ok ? "Expected JSON" : undefined
        );
      }
      try {
        result = JSON.parse(text);
      } catch {
        throw new ForumError(response, null, "Invalid JSON");
      }
    }
    if (
      !response.ok ||
      result?.success === false ||
      result?.error ||
      Object.keys(result?.errors || {}).length > 0 ||
      response.headers.has("Discourse-Logged-Out")
    ) {
      throw new ForumError(response, result);
    }
    if (
      url.pathname === base.pathname + sessionPath &&
      result?.data?.attributes &&
      "currentUser" in result.data.attributes
    ) {
      loggedIn = Boolean(result.data.attributes.currentUser);
    } else if (url.pathname === base.pathname + "site/bootstrap.json") {
      loggedIn = Boolean(result?.data?.currentUser);
    } else if (
      method === "DELETE" &&
      (url.pathname.startsWith(base.pathname + "session/") ||
        url.pathname === base.pathname + sessionPath)
    ) {
      loggedIn = false;
    }
    return result;
  }

  // Snapshot first, then consume retained events. Rebuild state after a lost connection.
  function subscribe(onSnapshot, onEvent, onError) {
    const controller = new AbortController();
    const { signal } = controller;
    const id = Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) =>
      b.toString(16).padStart(2, "0")
    ).join("");
    let timer,
      eventToken,
      positions,
      delay = 1000;

    async function poll() {
      try {
        if (!positions) {
          const snapshot = await request(
            versionedSession ? sessionPath : "site/bootstrap",
            "GET",
            undefined,
            signal
          );
          if (signal.aborted) return;
          const extra = await onSnapshot(snapshot);
          if (versionedSession) {
            const { currentUser, loginRequired, channelPositions } =
              snapshot.data.attributes;
            if (loginRequired && !currentUser) return;
            eventToken = snapshot.data.attributes.csrfToken;
            positions = { ...channelPositions, ...extra };
          } else {
            const { currentUser, topicTrackingStateMeta } = snapshot.data;
            positions = { ...topicTrackingStateMeta, ...extra };
            if (currentUser) {
              positions["/notification/" + currentUser.id] =
                currentUser.notification_channel_position;
            }
          }
        }
        const response = versionedEvents
          ? await request(
              "api/event-polls",
              "POST",
              {
                data: {
                  type: "event-polls",
                  attributes: { clientId: id, positions },
                },
              },
              signal,
              eventToken
            )
          : await request(
              "message-bus/" + id + "/poll",
              "POST",
              positions,
              signal
            );
        const events = versionedEvents
          ? response.data.attributes.events
          : response;
        for (const event of events) {
          const messageId = versionedEvents
            ? event.messageId
            : event.message_id;
          if (signal.aborted) return;
          if (event.channel === "/__status") {
            for (const [channel, position] of Object.entries(event.data)) {
              if (position < positions[channel]) {
                positions = null;
                break;
              }
              positions[channel] = position;
            }
            if (!positions) break;
          } else if (messageId > positions[event.channel]) {
            await onEvent(event);
            positions[event.channel] = messageId;
          }
        }
        delay = 1000;
        if (!signal.aborted)
          timer = setTimeout(poll, versionedEvents ? 3000 : 1000);
      } catch (error) {
        if (signal.aborted) return;
        positions = null;
        onError(error);
        if (
          error.loggedOut ||
          error.redirected ||
          (error.status >= 400 &&
            error.status < 500 &&
            ![408, 429].includes(error.status))
        )
          return;
        timer = setTimeout(
          poll,
          Math.max(delay, Number(error.retryAfter || 0) * 1000)
        );
        delay = Math.min(30000, delay * 2);
      }
    }

    poll();
    return () => {
      clearTimeout(timer);
      controller.abort();
    };
  }
  return { request, subscribe };
}
