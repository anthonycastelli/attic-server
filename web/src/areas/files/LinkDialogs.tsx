import { useState } from "react";
import { Modal } from "../../components/Modal";
import { errorMessage, post } from "../../lib/api";
import { useToast } from "../../components/toast";
import { copy } from "./clipboard";
import type { ShareLink } from "./types";

const minimumLength = 6;

/// A password-protected link: choose the password and how often it may be downloaded.
export function PrivateLinkDialog({ id, name, onCreated, onClose }: {
  id: string; name: string; onCreated: (link: ShareLink) => void; onClose: () => void;
}) {
  const [password, setPassword] = useState("");
  const [reveal, setReveal] = useState(false);
  const [downloads, setDownloads] = useState("any");
  return (
    <Modal
      title={`Private link to “${name}”`}
      confirmTitle="Create Link"
      onClose={onClose}
      onConfirm={async () => {
        if (password.length < minimumLength) throw new Error(`Use at least ${minimumLength} characters.`);
        const limit = Number(downloads);
        const link = await post<ShareLink>(`items/${id}/links`, {
          kind: "private", password, requireSignIn: false,
          allowDownload: downloads !== "view",
          maxDownloads: Number.isInteger(limit) && limit > 0 ? limit : undefined,
        });
        onCreated(link);
      }}
    >
      <label className="field">Password
        <span className="password-wrap">
          <input type={reveal ? "text" : "password"} autoComplete="new-password" minLength={minimumLength} value={password}
            onChange={(event) => setPassword(event.target.value)} />
          <button type="button" className="ghost reveal" onClick={() => setReveal(!reveal)}>{reveal ? "Hide" : "Show"}</button>
        </span>
      </label>
      <p className="hint">At least {minimumLength} characters. Attic keeps only a hash, so send the password separately from the link.</p>
      <label className="field">Downloads
        <select aria-label="Downloads" value={downloads} onChange={(event) => setDownloads(event.target.value)}>
          <option value="any">Allowed</option>
          <option value="1">Just once</option>
          <option value="5">Up to 5 times</option>
          <option value="10">Up to 10 times</option>
          <option value="view">View only, no downloads</option>
        </select>
      </label>
    </Modal>
  );
}

/// Request Files…: a link anyone can use to send files into a folder, without seeing it.
export function RequestFilesDialog({ id, name, onCreated, onClose }: {
  id: string; name: string; onCreated: (link: ShareLink) => void; onClose: () => void;
}) {
  const [days, setDays] = useState("7");
  return (
    <Modal
      title={`Request files for “${name}”`}
      message="Anyone with the link can send files into this folder, without an account. They can't see what's already in it. You'll see who sent what in Activity."
      confirmTitle="Create Link"
      onClose={onClose}
      onConfirm={async () => {
        onCreated(await post<ShareLink>(`items/${id}/links`, {
          kind: "public", isFileRequest: true, requireSignIn: false, allowDownload: false, expiresInDays: Number(days),
        }));
      }}
    >
      <label className="field">Accept files for
        <select aria-label="Accept files for" value={days} onChange={(event) => setDays(event.target.value)}>
          <option value="7">7 days</option>
          <option value="30">30 days</option>
          <option value="0">Until I turn it off</option>
        </select>
      </label>
    </Modal>
  );
}

/// The link, ready to copy.
export function LinkReadyDialog({ link, message, onClose }: { link: ShareLink; message: string; onClose: () => void }) {
  const toast = useToast();
  const [copied, setCopied] = useState(false);
  return (
    <Modal title="Link ready" message={message} confirmTitle="Done" cancelTitle={null} onClose={onClose}>
      <span className="copy-field">
        <input type="text" value={link.url} readOnly onFocus={(event) => event.target.select()} />
        <button type="button" className="primary" onClick={async () => {
          try { await copy(link.url); setCopied(true); } catch (error) { toast(errorMessage(error), "error"); }
        }}>{copied ? "Copied" : "Copy Link"}</button>
      </span>
    </Modal>
  );
}
