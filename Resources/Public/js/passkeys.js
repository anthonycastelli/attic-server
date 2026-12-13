// Passkeys: signing in with one (sign-in page, code page, and the apps' browser sheet) and
// adding one from Account. The server hands out a challenge, the browser asks the person's
// password manager or security key, and the server checks the answer.

/// Browsers offer passkeys only on a secure page whose address is a name, not an IP.
function available() {
  const host = location.hostname;
  const isIP = host.includes(":") || /^[0-9.]+$/.test(host);
  return typeof window.PublicKeyCredential === "function" && !!navigator.credentials && window.isSecureContext && !isIP;
}

function fromBase64URL(text) {
  const padded = text.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (text.length % 4)) % 4);
  return Uint8Array.from(atob(padded), (c) => c.charCodeAt(0)).buffer;
}

function toBase64URL(buffer) {
  let binary = "";
  for (const byte of new Uint8Array(buffer)) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/// Posts JSON to a sign-in route. Throws an Error carrying the server's reason.
async function post(path, body = {}) {
  const response = await fetch(path, {
    method: "POST",
    credentials: "same-origin",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  let answer = {};
  try { answer = await response.json(); } catch {}
  if (!response.ok) throw new Error(answer.reason || "Something went wrong. Try again.");
  return answer;
}

function requestOptions(json) {
  return {
    ...json,
    challenge: fromBase64URL(json.challenge),
    allowCredentials: (json.allowCredentials || []).map((c) => ({ ...c, id: fromBase64URL(c.id) })),
  };
}

function creationOptions(json, exclude) {
  return {
    ...json,
    challenge: fromBase64URL(json.challenge),
    user: { ...json.user, id: fromBase64URL(json.user.id) },
    excludeCredentials: (exclude || []).map((id) => ({ type: "public-key", id: fromBase64URL(id) })),
  };
}

function assertionJSON(credential) {
  const r = credential.response;
  return {
    id: credential.id,
    rawId: toBase64URL(credential.rawId),
    type: credential.type,
    authenticatorAttachment: credential.authenticatorAttachment || undefined,
    response: {
      clientDataJSON: toBase64URL(r.clientDataJSON),
      authenticatorData: toBase64URL(r.authenticatorData),
      signature: toBase64URL(r.signature),
      userHandle: r.userHandle ? toBase64URL(r.userHandle) : undefined,
    },
  };
}

function registrationJSON(credential) {
  return {
    id: credential.id,
    rawId: toBase64URL(credential.rawId),
    type: credential.type,
    response: {
      clientDataJSON: toBase64URL(credential.response.clientDataJSON),
      attestationObject: toBase64URL(credential.response.attestationObject),
    },
  };
}

/// The person closed the prompt, or a newer request replaced it: nothing to say.
function isQuiet(error) {
  return error && (error.name === "NotAllowedError" || error.name === "AbortError");
}

function showError(root, message) {
  const node = root.querySelector("[data-passkey-error]");
  if (!node) return;
  node.textContent = message || "";
  node.hidden = !message;
}

// MARK: Signing in

/// The autofill request on the sign-in page, cancelled when the button asks instead.
let pendingAutofill = null;

async function signIn(root, mediation) {
  pendingAutofill?.abort();
  const controller = new AbortController();
  if (mediation === "conditional") pendingAutofill = controller;
  const { ticket, publicKey } = await post("/login/passkey/options");
  const credential = await navigator.credentials.get({ publicKey: requestOptions(publicKey), mediation, signal: controller.signal });
  if (!credential) return;
  showError(root, null);
  const remember = document.querySelector("input[name=remember]");
  const answer = await post("/login/passkey", {
    ticket,
    credential: assertionJSON(credential),
    next: root.dataset.next || undefined,
    remember: remember ? remember.checked : undefined,
    codeChallenge: root.dataset.codeChallenge || undefined,
  });
  location.assign(answer.redirect);
}

/// Offers saved passkeys in the username field's autofill, where the browser supports it.
async function offerAutofill(root) {
  if (!document.querySelector("input[autocomplete~=webauthn]")) return;
  if (!(await PublicKeyCredential.isConditionalMediationAvailable?.())) return;
  try {
    await signIn(root, "conditional");
  } catch (error) {
    if (!isQuiet(error)) showError(root, error.message);
  }
}

function wireSignIn(root) {
  root.hidden = false;
  const button = root.querySelector("[data-passkey-start]");
  const start = async () => {
    button.disabled = true;
    try {
      await signIn(root, "optional");
    } catch (error) {
      if (!isQuiet(error)) showError(root, error.message);
      offerAutofill(root);
    } finally {
      button.disabled = false;
    }
  };
  button.addEventListener("click", start);
  // The apps' browser sheet opens straight to the prompt; the button is there if the
  // browser wants a tap first.
  if (root.hasAttribute("data-auto-start")) start();
  else offerAutofill(root);
}

// MARK: Account

function wireAdd(button) {
  const root = button.closest("[data-passkeys]") || document;
  button.hidden = false;
  button.addEventListener("click", async () => {
    button.disabled = true;
    showError(root, null);
    try {
      const { ticket, publicKey, exclude } = await post("/account/passkeys/options");
      const credential = await navigator.credentials.create({ publicKey: creationOptions(publicKey, exclude) });
      const answer = await post("/account/passkeys", { ticket, credential: registrationJSON(credential) });
      location.assign(answer.redirect);
    } catch (error) {
      if (error && error.name === "InvalidStateError") {
        showError(root, "This device already has a passkey for your account.");
      } else if (!isQuiet(error)) {
        showError(root, error.message);
      }
    } finally {
      button.disabled = false;
    }
  });
}

export function wirePasskeys() {
  const signIns = document.querySelectorAll("[data-passkey-sign-in]");
  const adds = document.querySelectorAll("[data-passkey-add]");
  if (!signIns.length && !adds.length) return;
  if (!available()) {
    for (const node of document.querySelectorAll("[data-passkey-unsupported]")) node.hidden = false;
    return;
  }
  signIns.forEach(wireSignIn);
  adds.forEach(wireAdd);
}
