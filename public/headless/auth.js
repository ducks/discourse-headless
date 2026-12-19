import {
  base,
  bind,
  field,
  formFor,
  labels,
  member,
  navigate,
  node,
  request,
  results,
  route,
  screen,
} from "./ui.js";

function encoded(buffer) {
  return btoa(String.fromCharCode(...new Uint8Array(buffer)));
}

async function assertion(challenge, ids = [], passkey = false) {
  const credential = await navigator.credentials.get({
    publicKey: {
      challenge: new TextEncoder().encode(challenge),
      allowCredentials: ids.map((id) => ({
        type: "public-key",
        id: Uint8Array.from(atob(id), (ch) => ch.charCodeAt(0)),
      })),
      userVerification: passkey ? "required" : "discouraged",
      timeout: 60000,
    },
  });
  const { rawId, response } = credential;
  return {
    credentialId: encoded(rawId),
    signature: encoded(response.signature),
    clientData: encoded(response.clientDataJSON),
    authenticatorData: encoded(response.authenticatorData),
    ...(response.userHandle && { userHandle: encoded(response.userHandle) }),
  };
}

function factors(form, info) {
  const methods = [
    info.totp_enabled ??
      (info.second_factor_required && !info.security_key_required),
    info.backup_enabled || info.backup_codes_enabled,
    info.security_key_enabled ||
      info.security_key_required ||
      info.security_keys_enabled,
    info.passkeys_enabled,
  ];
  const names = [
    labels.totp,
    labels.backup,
    labels.security_key,
    labels.passkey,
  ];
  if (!methods.some(Boolean)) return;
  form
    .querySelectorAll("[name^=second_factor]")
    .forEach((el) => el.parentElement.remove());
  const select = field(form, "second_factor_method", labels.method, "select");
  methods.forEach((enabled, i) => {
    if (
      enabled &&
      (!info.allowed_methods || info.allowed_methods.includes(i + 1))
    ) {
      select.add(new Option(names[i], i + 1));
    }
  });
  const token = field(form, "second_factor_token", labels.code);
  token.autocomplete = "one-time-code";
  select.onchange = () => {
    token.disabled = token.parentElement.hidden = Number(select.value) >= 3;
  };
  select.onchange();
  form.challenge = info;
  if (!token.disabled) token.focus();
}

async function verify(data, form) {
  const method = Number(data.second_factor_method);
  if (method >= 3) {
    const info = form.challenge;
    const ids =
      method === 4
        ? info.passkey_allowed_credential_ids
        : info.allowed_credential_ids;
    data.second_factor_token = await assertion(
      info.challenge,
      ids,
      method === 4
    );
  }
  return data;
}

function destination() {
  const value = document.cookie
    .split("; ")
    .find((cookie) => cookie.startsWith("destination_url="));
  if (!value) return;
  document.cookie = "destination_url=; Max-Age=0; Path=" + base.pathname;
  try {
    return decodeURIComponent(value.slice("destination_url=".length));
  } catch {
    return;
  }
}

function finish(result) {
  if (result?.login_error) return screen(result.login_error);
  if (
    result?.needs_approval ||
    result?.requires_approval ||
    result?.pending_approval
  )
    return screen(labels.approval);
  navigate(
    result?.redirect_to ||
      result?.redirect_url ||
      destination() ||
      (route.startsWith("t/") ? location.href : base)
  );
}

async function challenge() {
  const { value, challenge: token } = await request("session/hp");
  return {
    password_confirmation: value,
    challenge: token.split("").reverse().join(""),
  };
}

function loginCode() {
  screen(labels.email_code);
  const form = formFor(labels.email_code, async ({ email }) => {
    await request("session/login-code", "POST", {
      email,
      ...(await challenge()),
    });
    screen(labels.sent);
    const verifyForm = formFor(labels.verify, async (data, target) => {
      const params = { email, ...(await verify(data, target)) };
      const info = await request("session/login-code/verify", "POST", params);
      if (info.second_factor_required) return factors(verifyForm, info);
      if (
        info.signup_details_required ||
        info.user_fields_required ||
        info.name_required ||
        info.username_required
      ) {
        return signup(
          { email, email_valid: true, username: info.username },
          info.signup_token ? { signup_token: info.signup_token } : params
        );
      }
      finish(info);
    });
    field(verifyForm, "code", labels.code).autocomplete = "one-time-code";
  });
  field(form, "email", labels.email, "email");
}

function signup(provider, proof) {
  screen(labels.signup);
  const config = document.querySelector("#registration").dataset;
  const fields = JSON.parse(config.fields);
  const form = formFor(labels.signup, async (data) => {
    const user_fields = {};
    for (const custom of fields) {
      const name = "field_" + custom.id;
      user_fields[custom.id] =
        custom.field_type === "multiselect"
          ? new FormData(form).getAll(name)
          : data[name];
      delete data[name];
    }
    if (proof) {
      const response = await request("session/login-code/verify", "POST", {
        ...data,
        user_fields,
        ...proof,
      });
      if (response.username_errors)
        throw new Error(response.username_errors.join(" "));
      return finish(response);
    }
    const result = await request("users", "POST", {
      ...data,
      user_fields,
      ...(await challenge()),
    });
    if (result.active) finish(result);
    else screen(labels.sent);
  });
  const email = field(form, "email", labels.email, "email");
  email.value = provider?.email || "";
  email.readOnly = !!provider?.email_valid && !!email.value;
  const username = field(form, "username", labels.account);
  username.value = provider?.username || "";
  username.readOnly = provider?.can_edit_username === false && !!username.value;
  if (config.name === "true") {
    const name = field(
      form,
      "name",
      labels.name,
      "text",
      config.required === "true"
    );
    name.value = provider?.name || "";
    name.readOnly = provider?.can_edit_name === false && !!name.value;
  }
  if (!provider)
    field(form, "password", labels.password, "password").autocomplete =
      "new-password";
  if (config.invite === "true") field(form, "invite_code", labels.invite);
  for (const custom of fields) {
    const type =
      { dropdown: "select", multiselect: "select", confirm: "checkbox" }[
        custom.field_type
      ] || custom.field_type;
    const input = field(
      form,
      "field_" + custom.id,
      custom.name || custom.description,
      type,
      custom.required
    );
    if (type === "select") {
      input.multiple = custom.field_type === "multiselect";
      if (!input.multiple) input.add(new Option("", ""));
      for (const option of custom.options || [])
        input.add(new Option(option, option));
    } else if (type === "checkbox") input.value = "true";
  }
}

function sendEmail(reset) {
  const title = reset ? labels.reset : labels.email_login;
  screen(title);
  const form = formFor(title, async (data) => {
    const result = await request(
      reset ? "session/forgot_password" : "u/email-login",
      "POST",
      data
    );
    screen(labels.sent);
    if (result?.email_code) {
      const codeForm = formFor(labels.verify, async (code) =>
        finish(
          await request("session/password-reset-code/verify", "POST", code)
        )
      );
      field(codeForm, "code", labels.code).autocomplete = "one-time-code";
    }
  });
  field(form, "login", labels.username);
}

async function tokenPage() {
  const reset = route.includes("/password-reset/");
  const title = reset ? labels.reset : labels.login;
  screen(title);
  const info = await request(route);
  if (info.message) return screen(info.message);
  if (info.token_email) results.append(node("p", info.token_email));
  const form = formFor(title, async (data, target) => {
    const params = await verify(data, target);
    finish(await request(route, reset ? "PUT" : "POST", params));
  });
  if (reset) {
    field(form, "password", labels.password, "password").autocomplete =
      "new-password";
    if (info.has_connected_apps)
      field(
        form,
        "revoke_connected_apps",
        labels.revoke,
        "checkbox",
        false
      ).value = "true";
  }
  factors(form, info);
}

async function stepUp() {
  screen(labels.verify);
  const nonce = new URLSearchParams(location.search).get("nonce");
  const info = await request("session/2fa?nonce=" + encodeURIComponent(nonce));
  if (info.description) results.append(node("p", info.description));
  const form = formFor(labels.verify, async (data, target) => {
    const result = await request("session/2fa", "POST", {
      nonce,
      ...(await verify(data, target)),
    });
    const url = new URL(result.callback_path, base);
    const method = result.callback_method.toUpperCase();
    const params = { second_factor_nonce: nonce };
    if (method === "GET") url.searchParams.set("second_factor_nonce", nonce);
    const callback = await request(
      url,
      method,
      method === "GET" ? undefined : params
    );
    finish(callback?.redirect_url ? callback : result);
  });
  factors(form, info);
}

export async function authentication() {
  bind(member, async () => {
    await request(
      "session/" + encodeURIComponent(member.dataset.user),
      "DELETE"
    );
    navigate();
  });
  if (route === "session/2fa") return stepUp();
  if (member) return false;
  bind(document.querySelector("#login"), async (data, form) => {
    try {
      finish(await request("session", "POST", await verify(data, form)));
    } catch (error) {
      if (error.body) factors(form, error.body);
      throw error;
    }
  });
  bind(document.querySelector("#passkey"), async () => {
    const info = await request("session/passkey/challenge");
    finish(
      await request("session/passkey/auth", "POST", {
        publicKeyCredential: await assertion(info.challenge, [], true),
      })
    );
  });
  bind(document.querySelector("#login-code"), loginCode);
  bind(document.querySelector("#email-login"), () => sendEmail(false));
  for (const form of document.querySelectorAll(".provider")) {
    bind(form, async () => {
      field(form, "authenticity_token", "", "hidden").value = (
        await request("session/csrf")
      ).csrf;
      form.submit();
    });
  }
  if (document.body.dataset.auth) {
    const provider = JSON.parse(document.body.dataset.auth);
    if (provider.auth_provider) return signup(provider);
    if (provider.awaiting_approval) return screen(labels.approval);
    if (provider.awaiting_activation) return screen(labels.sent);
    return screen(provider.suspended_message || labels.denied);
  }
  if (route === "signup" && document.querySelector('a[href$="/signup"]'))
    return signup();
  if (route === "password-reset") return sendEmail(true);
  if (/^(u|users)\/activate-account\/[^/]+$/.test(route)) {
    screen(labels.activate);
    formFor(labels.activate, async () =>
      finish(await request(route, "PUT", await challenge()))
    );
    return;
  }
  if (/^((u|users)\/password-reset|session\/email-login)\/[^/]+$/.test(route))
    return tokenPage();
  return false;
}
