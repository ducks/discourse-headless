import { authentication } from "./auth.js";
import { consent } from "./consent.js";
import {
  alert,
  base,
  bind,
  labels,
  main,
  member,
  node,
  report,
  request,
  results,
  route,
  subscribe,
} from "./ui.js";

const topicId = route.match(/^t\/(?:[^/]+\/)?(\d+)(?:\/\d+)?$/)?.[1];
const reply = document.querySelector("#reply");
const queued = document.querySelector("#queued");
const unread = node("span");
member?.append(unread);

bind(reply, async (data, form) => {
  const result = await request("posts", "POST", {
    ...data,
    topic_id: Number(topicId),
  });
  form.reset();
  if (result?.action === "enqueued") {
    form.hidden = true;
    queued.hidden = false;
  } else {
    await render();
  }
});

let generation = 0;
async function render() {
  const current = ++generation;
  const cursors = {};
  const fragment = document.createDocumentFragment();
  if (!topicId) {
    const { topic_list: list } = await request("latest");
    if (current !== generation) return;
    document.querySelector("#empty").hidden = list.topics.length > 0;
    for (const topic of list.topics) {
      const link = node("a", topic.title);
      link.href = new URL("t/" + topic.slug + "/" + topic.id, base);
      fragment.append(link);
    }
  } else {
    const topic = await request("t/" + topicId);
    if (current !== generation) return;
    cursors["/topic/" + topic.id] = topic.message_bus_last_id;
    main.querySelector("h1").textContent = topic.title;
    for (const post of topic.post_stream.posts) {
      const article = node("article");
      const parsed = new DOMParser().parseFromString(post.cooked, "text/html");
      article.append(
        node("strong", post.username),
        node("p", parsed.body.textContent)
      );
      fragment.append(article);
    }
    if (reply) reply.hidden = !queued.hidden || !topic.details.can_create_post;
  }
  results.replaceChildren(fragment);
  document.querySelector("#loading")?.remove();
  return cursors;
}

function notifications(count) {
  unread.textContent = labels.unread + " " + (count || 0);
}

async function start() {
  if ((await authentication()) !== false) return;
  if (member && /^user-api-key\/(activate|new|otp)$/.test(route))
    return consent();
  if (!member && ["login", "login-required"].includes(route)) {
    main.hidden = true;
    return;
  }
  let reconnectError;
  let stop;
  main.addEventListener(
    "authscreen",
    () => {
      generation++;
      stop?.();
      stop = undefined;
    },
    { once: true }
  );
  function connect() {
    stop = subscribe(
      async (snapshot) => {
        const user = snapshot.data.currentUser;
        if (user?.id !== (member ? Number(member.dataset.id) : undefined)) {
          location.reload();
          return;
        }
        notifications(user?.unread_notifications);
        const cursors = await render();
        if (alert.textContent === reconnectError) alert.textContent = "";
        return cursors;
      },
      async (event) => {
        if (event.channel.startsWith("/notification/")) {
          notifications(event.data.unread_notifications);
        } else if (
          !topicId ||
          event.channel === "/topic/" + topicId ||
          Number(event.data.topic_id) === Number(topicId)
        ) {
          await render();
        }
      },
      (error) => {
        document.querySelector("#loading")?.remove();
        reconnectError = error.message;
        report(error);
      }
    );
    window.addEventListener("pagehide", stop, { once: true });
  }
  connect();
  window.addEventListener("pageshow", (event) => {
    if (event.persisted && stop) connect();
  });
}

start().catch(report);
