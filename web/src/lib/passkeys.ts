// Passkeys: the browser asks the person's password manager or security key, and the server
// checks the answer. The server hands out a challenge first (`ticket` + options).

/// Browsers offer passkeys only on a secure page whose address is a name, not an IP.
export function passkeysAvailable(): boolean {
  const host = location.hostname;
  const isIP = host.includes(":") || /^[0-9.]+$/.test(host);
  return typeof window.PublicKeyCredential === "function" && !!navigator.credentials && window.isSecureContext && !isIP;
}

function fromBase64URL(text: string): ArrayBuffer {
  const padded = text.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (text.length % 4)) % 4);
  return Uint8Array.from(atob(padded), (c) => c.charCodeAt(0)).buffer;
}

function toBase64URL(buffer: ArrayBuffer): string {
  let binary = "";
  for (const byte of new Uint8Array(buffer)) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/// Posts JSON to a passkey route (outside /api: these predate the app). Throws the server's reason.
async function postJSON<T>(path: string, body: unknown = {}): Promise<T> {
  const response = await fetch(path, {
    method: "POST",
    credentials: "same-origin",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  let answer: { reason?: string } = {};
  try { answer = await response.json(); } catch { /* empty */ }
  if (!response.ok) throw new Error(answer.reason || "Something went wrong. Try again.");
  return answer as T;
}

/// The person closed the prompt, or a newer request replaced it: nothing to say.
export function isQuiet(error: unknown): boolean {
  return error instanceof DOMException && (error.name === "NotAllowedError" || error.name === "AbortError");
}

// eslint-disable-next-line @typescript-eslint/no-explicit-any
type JSONOptions = any;

export interface PasskeySignIn {
  next?: string;
  remember?: boolean;
  /// The apps' browser sheet: the PKCE challenge for the code handed back to the app.
  codeChallenge?: string;
  mediation?: CredentialMediationRequirement;
  signal?: AbortSignal;
}

/// Signs in with a passkey. Resolves with where to go next, or null if no credential came back.
export async function signInWithPasskey(options: PasskeySignIn): Promise<string | null> {
  const { ticket, publicKey } = await postJSON<{ ticket: string; publicKey: JSONOptions }>("/login/passkey/options");
  const credential = (await navigator.credentials.get({
    publicKey: {
      ...publicKey,
      challenge: fromBase64URL(publicKey.challenge),
      allowCredentials: (publicKey.allowCredentials ?? []).map((c: JSONOptions) => ({ ...c, id: fromBase64URL(c.id) })),
    },
    mediation: options.mediation,
    signal: options.signal,
  })) as PublicKeyCredential | null;
  if (!credential) return null;
  const response = credential.response as AuthenticatorAssertionResponse;
  const answer = await postJSON<{ redirect: string }>("/login/passkey", {
    ticket,
    credential: {
      id: credential.id,
      rawId: toBase64URL(credential.rawId),
      type: credential.type,
      authenticatorAttachment: credential.authenticatorAttachment ?? undefined,
      response: {
        clientDataJSON: toBase64URL(response.clientDataJSON),
        authenticatorData: toBase64URL(response.authenticatorData),
        signature: toBase64URL(response.signature),
        userHandle: response.userHandle ? toBase64URL(response.userHandle) : undefined,
      },
    },
    next: options.next,
    remember: options.remember,
    codeChallenge: options.codeChallenge,
  });
  return answer.redirect;
}

/// Adds a passkey to the signed-in account. Resolves once the server has it.
export async function addPasskey(): Promise<void> {
  const { ticket, publicKey, exclude } = await postJSON<{ ticket: string; publicKey: JSONOptions; exclude?: string[] }>(
    "/account/passkeys/options");
  let credential: PublicKeyCredential;
  try {
    credential = (await navigator.credentials.create({
      publicKey: {
        ...publicKey,
        challenge: fromBase64URL(publicKey.challenge),
        user: { ...publicKey.user, id: fromBase64URL(publicKey.user.id) },
        excludeCredentials: (exclude ?? []).map((id) => ({ type: "public-key" as const, id: fromBase64URL(id) })),
      },
    })) as PublicKeyCredential;
  } catch (error) {
    if (error instanceof DOMException && error.name === "InvalidStateError") {
      throw new Error("This device already has a passkey for your account.");
    }
    throw error;
  }
  const response = credential.response as AuthenticatorAttestationResponse;
  await postJSON("/account/passkeys", {
    ticket,
    credential: {
      id: credential.id,
      rawId: toBase64URL(credential.rawId),
      type: credential.type,
      response: {
        clientDataJSON: toBase64URL(response.clientDataJSON),
        attestationObject: toBase64URL(response.attestationObject),
      },
    },
  });
}

/// Removes one of the signed-in account's passkeys.
export async function removePasskey(id: string): Promise<void> {
  await postJSON(`/account/passkeys/${id}/remove`);
}
