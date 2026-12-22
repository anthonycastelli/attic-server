import { type DragEvent, useRef, useState } from "react";
import { Icon, Mark } from "../../components/Icon";
import { committing, failure, retrying } from "../../lib/api";
import { useSession } from "../../lib/session";
import { sha256 } from "../../lib/sha256";
import type { SharePageData } from "./types";

interface Sending {
  id: number;
  name: string;
  state: string;
  result?: "done" | "failed";
}

interface UploadSession {
  id: string;
  chunkSize: number;
  chunkCount: number;
}

let nextID = 1;

/// A file request (`/files/<token>` on a link that collects files): choose or drop files,
/// and each is hashed, sent in chunks and committed into the owner's folder. Nothing in the
/// folder is shown.
export function FileRequest({ page }: { page: SharePageData }) {
  const { server } = useSession();
  const request = page.request!;
  const [sender, setSender] = useState("");
  const [files, setFiles] = useState<Sending[]>([]);
  const [error, setError] = useState<string>();
  const [over, setOver] = useState(false);
  const queue = useRef(Promise.resolve());
  const senderRef = useRef(sender);
  senderRef.current = sender;

  const update = (id: number, change: Partial<Sending>) =>
    setFiles((all) => all.map((file) => (file.id === id ? { ...file, ...change } : file)));

  // Uploads go to the link's own routes, which only take files for this folder.
  async function call<T>(method: string, path: string, body?: unknown): Promise<T | null> {
    const init: RequestInit = { method, credentials: "same-origin", headers: {} };
    if (body instanceof Blob) {
      init.headers = { "Content-Type": "application/octet-stream" };
      init.body = body;
    } else if (body !== undefined) {
      init.headers = { "Content-Type": "application/json" };
      init.body = JSON.stringify(body);
    }
    const response = await fetch(`/files/${page.token}/${path}`, init);
    if (!response.ok) throw await failure(response);
    return response.status === 201 || response.status === 204 ? null : (response.json() as Promise<T>);
  }

  async function send(file: File, id: number) {
    try {
      update(id, { state: "Preparing…" });
      const hash = await sha256(file);
      const session = (await retrying(() => call<UploadSession>("POST", "uploads", { name: file.name, size: file.size, sha256: hash })))!;
      for (let index = 0; index < session.chunkCount; index++) {
        const start = index * session.chunkSize;
        const chunk = file.slice(start, Math.min(file.size, start + session.chunkSize));
        await retrying(() => call("PUT", `uploads/${session.id}/${index}`, chunk));
        update(id, { state: `${Math.round(((start + chunk.size) / Math.max(file.size, 1)) * 100)}%` });
      }
      await committing(() => call("POST", `uploads/${session.id}/commit`, { sender: senderRef.current }));
      update(id, { state: "Sent", result: "done" });
    } catch (failed) {
      update(id, { state: "Not sent", result: "failed" });
      setError(failed instanceof Error ? failed.message : String(failed));
    }
  }

  function add(list: FileList | null) {
    if (!list?.length) return;
    setError(undefined);
    const added = [...list].map((file) => ({ file, id: nextID++ }));
    setFiles((all) => [...all, ...added.map(({ file, id }) => ({ id, name: file.name, state: "Waiting…" }))]);
    for (const { file, id } of added) queue.current = queue.current.then(() => send(file, id));
  }

  function drop(event: DragEvent) {
    event.preventDefault();
    setOver(false);
    add(event.dataTransfer.files);
  }

  return (
    <main className="center">
      <div className="card file-request">
        <div className="brand"><Mark />{server.name}</div>
        <h1>Send files to {request.askedBy}</h1>
        <p className="lede">
          They go into “{request.folderName}”. You won't see anything else in it.
          {request.expires && ` You can send files until ${request.expires}.`}
        </p>
        <label className="field">Your name
          <input type="text" name="sender" maxLength={60} autoComplete="name" placeholder={`So ${request.askedBy} knows who sent them`}
            value={sender} onChange={(event) => setSender(event.target.value)} />
        </label>
        <label className={over ? "drop-zone over" : "drop-zone"}
          onDragOver={(event) => { event.preventDefault(); setOver(true); }}
          onDragLeave={() => setOver(false)} onDrop={drop}>
          <input type="file" multiple hidden onChange={(event) => { add(event.target.files); event.target.value = ""; }} />
          <Icon name="upload" />
          <strong>Choose files</strong>
          <span className="muted small">or drop them here</span>
        </label>
        <ul className="request-files">
          {files.map((file) => (
            <li key={file.id} className={file.result}>
              <span>{file.name}</span>
              <span className="muted small">{file.state}</span>
            </li>
          ))}
        </ul>
        {error && <p className="error">{error}</p>}
      </div>
    </main>
  );
}
