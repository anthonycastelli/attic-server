// The JSON API, sent with the session cookie. Every request carries X-Attic-Web, which the
// server requires before it accepts a cookie-signed change (another site can make a browser
// send the cookie, but not that header).

const webHeader = { "X-Attic-Web": "1" };

/// A failed request: the server's reason, its status and its machine-readable code if any.
export class APIError extends Error {
  constructor(message: string, readonly status: number, readonly code?: string) {
    super(message);
  }
}

type Method = "GET" | "POST" | "PUT" | "PATCH" | "DELETE";

/// Calls `/api/v1/<path>`. Resolves with the decoded JSON (undefined for 204), or throws an
/// APIError carrying the server's reason.
export async function api<T = unknown>(method: Method, path: string, body?: unknown): Promise<T> {
  const headers: Record<string, string> = { ...webHeader, Accept: "application/json" };
  const init: RequestInit = { method, headers, credentials: "same-origin" };
  if (body !== undefined) {
    headers["Content-Type"] = "application/json";
    init.body = JSON.stringify(body);
  }
  const response = await fetch("/api/v1/" + path.replace(/^\//, ""), init);
  if (!response.ok) throw await failure(response);
  if (response.status === 204) return undefined as T;
  const text = await response.text();
  return (text ? JSON.parse(text) : undefined) as T;
}

export const get = <T>(path: string) => api<T>("GET", path);
export const post = <T = unknown>(path: string, body?: unknown) => api<T>("POST", path, body ?? {});
export const put = <T = unknown>(path: string, body?: unknown) => api<T>("PUT", path, body ?? {});
export const patch = <T = unknown>(path: string, body?: unknown) => api<T>("PATCH", path, body ?? {});
export const del = <T = unknown>(path: string) => api<T>("DELETE", path);

/// Sends raw bytes (an upload chunk) to an absolute path.
export async function putBytes(url: string, body: Blob): Promise<void> {
  const response = await fetch(url, {
    method: "PUT",
    headers: { ...webHeader, "Content-Type": "application/octet-stream" },
    body,
    credentials: "same-origin",
  });
  if (!response.ok) throw await failure(response);
}

/// The server's reason for a failed request, or the status text when it gave none.
export async function failure(response: Response): Promise<APIError> {
  let reason = response.statusText || `Request failed (${response.status})`;
  let code: string | undefined;
  try {
    const body = await response.json();
    reason = body.reason || reason;
    code = body.code;
  } catch {
    // Not JSON: keep the status text.
  }
  return new APIError(reason, response.status, code);
}

/// The message to show for anything a request threw.
export function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}
