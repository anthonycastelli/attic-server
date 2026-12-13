// The same JSON API the apps call, sent with the session cookie. Every request carries
// X-Attic-Web, which the server requires for cookie-signed changes.
import { sha256 } from "./sha256.js";

const headers = { "X-Attic-Web": "1" };

/// Calls /api/v1/<path>. Resolves with the decoded JSON (null for 204), or throws an
/// Error carrying the server's reason.
export async function api(method, path, body) {
  const options = { method, headers: { ...headers }, credentials: "same-origin" };
  if (body !== undefined) {
    options.headers["Content-Type"] = "application/json";
    options.body = JSON.stringify(body);
  }
  const response = await fetch("/api/v1/" + path, options);
  if (!response.ok) throw await failure(response);
  return response.status === 204 ? null : response.json();
}

/// Uploads a file in the chunks the server asks for, then commits it into the folder.
/// `onProgress` gets the fraction sent so far, 0...1.
export async function upload(file, parentID, onProgress) {
  const hash = await sha256(file);
  const session = await api("POST", "uploads", { parentID, name: file.name, size: file.size, sha256: hash });
  for (let index = 0; index < session.chunkCount; index++) {
    const start = index * session.chunkSize;
    const chunk = file.slice(start, Math.min(file.size, start + session.chunkSize));
    const response = await fetch(`/api/v1/uploads/${session.id}/chunks/${index}`, {
      method: "PUT",
      headers: { ...headers, "Content-Type": "application/octet-stream" },
      body: chunk,
      credentials: "same-origin",
    });
    if (!response.ok) throw await failure(response);
    onProgress((start + chunk.size) / Math.max(file.size, 1));
  }
  return api("POST", `uploads/${session.id}/commit`);
}

/// The server's reason for a failed request, or the status text when it gave none.
async function failure(response) {
  let reason = response.statusText;
  try { reason = (await response.json()).reason || reason; } catch {}
  return new Error(reason);
}
