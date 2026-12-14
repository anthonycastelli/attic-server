// A file request page (/files/<token> on a link that collects files): choose or drop files,
// and each is hashed, sent in chunks and committed into the owner's folder. Nothing in the
// folder is shown.
import { sha256 } from "../lib/sha256.js";

export function wireFileRequest() {
  const page = document.querySelector("[data-file-request]");
  if (!page) return;
  const token = page.dataset.fileRequest;
  const input = page.querySelector("input[type=file]");
  const zone = page.querySelector("[data-drop]");
  const list = page.querySelector("[data-request-files]");
  const error = page.querySelector("[data-request-error]");
  const sender = page.querySelector("input[name=sender]");
  let queue = Promise.resolve();

  const add = (files) => {
    error.hidden = true;
    for (const file of files) {
      const row = document.createElement("li");
      const name = document.createElement("span");
      name.textContent = file.name;
      const state = document.createElement("span");
      state.className = "muted small";
      state.textContent = "Waiting…";
      row.append(name, state);
      list.append(row);
      queue = queue.then(() => send(file, state, row));
    }
  };

  const send = async (file, state, row) => {
    try {
      state.textContent = "Preparing…";
      const hash = await sha256(file);
      const session = await call("POST", "uploads", { name: file.name, size: file.size, sha256: hash });
      for (let index = 0; index < session.chunkCount; index++) {
        const start = index * session.chunkSize;
        const chunk = file.slice(start, Math.min(file.size, start + session.chunkSize));
        await call("PUT", `uploads/${session.id}/${index}`, chunk);
        state.textContent = `${Math.round(((start + chunk.size) / Math.max(file.size, 1)) * 100)}%`;
      }
      await call("POST", `uploads/${session.id}/commit`, { sender: sender.value });
      state.textContent = "Sent";
      row.classList.add("done");
    } catch (failure) {
      state.textContent = "Not sent";
      row.classList.add("failed");
      error.textContent = failure.message;
      error.hidden = false;
    }
  };

  const call = async (method, path, body) => {
    const options = { method, credentials: "same-origin", headers: {} };
    if (body instanceof Blob) {
      options.headers["Content-Type"] = "application/octet-stream";
      options.body = body;
    } else if (body !== undefined) {
      options.headers["Content-Type"] = "application/json";
      options.body = JSON.stringify(body);
    }
    const response = await fetch(`/files/${token}/${path}`, options);
    if (!response.ok) {
      let reason = response.statusText;
      try { reason = (await response.json()).reason || reason; } catch {}
      throw new Error(reason);
    }
    return response.status === 201 || response.status === 204 ? null : response.json();
  };

  input.addEventListener("change", () => { add(input.files); input.value = ""; });
  zone.addEventListener("dragover", (event) => { event.preventDefault(); zone.classList.add("over"); });
  zone.addEventListener("dragleave", () => zone.classList.remove("over"));
  zone.addEventListener("drop", (event) => {
    event.preventDefault();
    zone.classList.remove("over");
    add(event.dataTransfer.files);
  });
}
