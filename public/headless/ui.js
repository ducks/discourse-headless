import { createClient } from "./client.js";

export const base = new URL("../", import.meta.url);
export const route = location.pathname
  .slice(base.pathname.length)
  .replace(/\/$/, "");
export const { request, subscribe } = createClient(base);
export const labels = JSON.parse(document.body.dataset.labels);
export const main = document.querySelector("main");
export const results = document.querySelector("#results");
export const alert = document.querySelector("[role=alert]");
export const member = document.querySelector("#logout");

export function node(tag, text = "") {
  const element = document.createElement(tag);
  element.textContent = text;
  return element;
}

export function navigate(destination) {
  const url = new URL(destination || base, base);
  location.assign(
    url.origin === base.origin && url.pathname.startsWith(base.pathname)
      ? url
      : base
  );
}

export function report(error) {
  if (error.loggedOut && member) {
    location.reload();
  } else if (error.body?.second_factor_challenge_nonce) {
    navigate(
      "session/2fa?nonce=" +
        encodeURIComponent(error.body.second_factor_challenge_nonce)
    );
  } else {
    alert.textContent = error.loggedOut ? labels.expired : error.message;
  }
}

export function bind(target, action) {
  if (!target) return;
  const form = target instanceof HTMLFormElement;
  const button = form ? target.querySelector("button") : target;
  target.addEventListener(form ? "submit" : "click", async (event) => {
    event.preventDefault();
    if (button.disabled) return;
    button.disabled = true;
    alert.textContent = "";
    try {
      await action(
        form ? Object.fromEntries(new FormData(target)) : {},
        target
      );
    } catch (error) {
      report(error);
    } finally {
      button.disabled = false;
    }
  });
}

export function screen(title) {
  main.hidden = false;
  main.dispatchEvent(new Event("authscreen"));
  document.querySelector("#access")?.setAttribute("hidden", "");
  main.replaceChildren(node("h1", title), results);
  results.replaceChildren();
}

export function formFor(label, action) {
  const form = node("form");
  form.method = "post";
  form.append(node("button", label));
  bind(form, action);
  results.append(form);
  return form;
}

export function field(form, name, title, type = "text", required = true) {
  const label = node("label", title);
  const input = node(["select", "textarea"].includes(type) ? type : "input");
  if (input.tagName === "INPUT") input.type = type;
  input.name = name;
  input.required = required;
  label.append(input);
  form.querySelector("button").before(label);
  return input;
}
