import {
  bind,
  field,
  formFor,
  labels,
  navigate,
  node,
  request,
  results,
  route,
  screen,
} from "./ui.js";

function code(data) {
  return data.code.toUpperCase().replace(/[\s-]/g, "");
}

function details(app) {
  screen(labels.consent);
  results.append(
    node("strong", app.application_name),
    node("p", labels.warning)
  );
  if (app.unregistered_client) results.append(node("p", labels.unregistered));
  if (app.write_scope) results.append(node("p", labels.write));
  for (const scope of app.localized_scopes || [])
    results.append(node("p", scope));
  if (app.auth_redirect) results.append(node("p", app.auth_redirect));
  if (app.expires_at)
    results.append(node("time", new Date(app.expires_at).toLocaleString()));
}

function deny(action) {
  const button = node("button", labels.deny);
  results.append(button);
  bind(button, action);
}

function device(model) {
  if (model.state === "complete")
    return screen(model.denied ? labels.denied : labels.approved);
  if (model.no_trust_level) return screen(labels.denied);
  if (model.state === "enter_code") {
    screen(labels.consent);
    results.append(node("p", labels.warning));
    if (model.expired_code || model.invalid_code)
      results.append(node("p", labels.invalid_code));
    const form = formFor(labels.verify, async (data) =>
      device(await request(route, "POST", { code: code(data) }))
    );
    field(form, "code", labels.code);
    return;
  }
  if (model.state !== "authorize") return screen(labels.unavailable);
  details(model.device_auth);
  if (model.invalid_code) results.append(node("p", labels.invalid_code));
  const approval = { approval_token: model.approval_token };
  const form = formFor(labels.approve, async (data) => {
    const params = model.request_token
      ? { request: model.request_token, code: code(data) }
      : approval;
    device(await request("user-api-key/device/authorize", "POST", params));
  });
  if (model.request_token) field(form, "code", labels.code);
  deny(async () => {
    if (model.approval_token)
      device(await request("user-api-key/device/deny", "POST", approval));
    else navigate();
  });
}

export async function consent() {
  screen(labels.consent);
  const model = await request(route + location.search);
  if (route === "user-api-key/activate") return device(model);
  const otp = route === "user-api-key/otp";
  if (!otp && model.state !== "ready") return screen(labels.denied);
  details(model);
  if (otp) results.append(node("p", labels.otp));
  const params = {};
  for (const name of [
    "application_name",
    "public_key",
    "nonce",
    "client_id",
    "auth_redirect",
    "push_url",
    "scopes",
    "padding",
    "expires_in_seconds",
  ]) {
    if (model[name] != null) params[name] = model[name];
  }
  formFor(labels.approve, async () => {
    const result = await request(otp ? route : "user-api-key", "POST", params);
    if (result.redirect_url) {
      const url = new URL(result.redirect_url);
      if (!["http:", "https:", "discourse:"].includes(url.protocol))
        throw new Error(labels.unavailable);
      location.assign(url);
    } else {
      screen(result.instructions);
      results.append(node("code", result.payload));
    }
  });
  deny(() => navigate());
}
