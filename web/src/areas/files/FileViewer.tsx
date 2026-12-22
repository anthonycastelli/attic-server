import { type FormEvent, useCallback, useState } from "react";
import { Link, useNavigate } from "react-router";
import { Icon } from "../../components/Icon";
import { useToast } from "../../components/toast";
import { del, errorMessage, post } from "../../lib/api";
import { useSession } from "../../lib/session";
import { useItemActions } from "./actions";
import { FileDetails, Preview, type Probes } from "../../components/preview/Preview";
import type { FilePage, ItemPage } from "./types";

/// A file's own page, the full window: the preview, and beside it the details, links,
/// comments, versions and what can be done to it.
export function FileViewer({ page, file, reload }: { page: ItemPage; file: FilePage; reload: () => void }) {
  const navigate = useNavigate();
  const toast = useToast();
  const { refresh } = useSession();
  const { item, preview } = file;
  const [probes, setProbes] = useState<Probes>({});
  const [copied, setCopied] = useState(false);
  const [starred, setStarred] = useState<boolean>();
  const changed = useCallback(() => { reload(); void refresh(); }, [reload, refresh]);
  const actions = useItemActions(changed);
  const onProbe = useCallback((probe: string, value: string) => {
    setProbes((current) => (current[probe] === value ? current : { ...current, [probe]: value }));
  }, []);
  const isStarred = starred ?? item.isStarred;

  async function run(action: () => Promise<unknown>) {
    try {
      await action();
      changed();
    } catch (error) {
      toast(errorMessage(error), "error");
    }
  }

  return (
    <div className="viewer-page">
      <header className="viewer-bar">
        <Link className="button icon-button" to={file.backHref} title="Close" aria-label="Close"><Icon name="close" /></Link>
        <div className="title">
          <div className="crumbs">
            <Icon name="folder" />
            {page.crumbs.map((crumb) => <span key={crumb.id}><Link to={`/browse/${crumb.id}`}>{crumb.name}</Link><span className="sep">/</span></span>)}
          </div>
          <div><strong>{item.name}</strong><span className="meta">{preview.ext}<span className="sep">|</span>{item.size}</span></div>
        </div>
        <div className="grow" />
        <div className="actions">
          <button className="icon-button star-toggle" aria-pressed={isStarred} title={isStarred ? "Unstar" : "Star"} aria-label={`Star ${item.name}`}
            onClick={async () => { const now = await actions.star(item.id, isStarred); if (now !== undefined) setStarred(now); }}>
            <Icon name="star" className="i off" /><Icon name="star-fill" className="i on" />
          </button>
          <a className="button icon-button" href={`/download/${item.id}`} title="Download" aria-label="Download"><Icon name="download" /></a>
          {item.canShare && (
            <>
              {copied
                ? <button disabled>Link copied</button>
                : <button className="icon-button" title="Copy Link" aria-label="Copy Link"
                    onClick={async () => { if (await actions.copyLink(item.id)) { setCopied(true); setTimeout(() => setCopied(false), 1600); changed(); } }}><Icon name="link" /></button>}
              <button className="primary pill" onClick={() => actions.privateLink(item.id, item.name)}><Icon name="share" />Share</button>
            </>
          )}
        </div>
      </header>
      <div className="viewer-body">
        <div className="viewer-stage"><Preview key={preview.inlineHref ?? item.id} preview={preview} onProbe={onProbe} /></div>
        <aside className="viewer-side">
          <h3>Details</h3>
          <FileDetails details={preview.details} probes={probes} />
          <h3>Links</h3>
          {file.links.length === 0 && <p className="muted small">No links yet. Share makes one.</p>}
          <div className="side-list">
            {file.links.map((link) => (
              <div className="item" key={link.id}>
                <div className="grow"><span className="mono">{link.url}</span><span className="muted small">{link.summary}</span></div>
                <button className="small" onClick={() => void run(() => del(`links/${link.id}`))}>Revoke</button>
              </div>
            ))}
          </div>
          <h3>Comments</h3>
          <div className="comments">
            {file.comments.length === 0 && <p className="muted small">No comments yet. Type @ and someone's username to let them know.</p>}
            {file.comments.map((comment) => (
              <div className="comment" key={comment.id}>
                <span className="avatar small">{comment.initials}</span>
                <div>
                  <div className="who"><strong>{comment.author}</strong><span className="muted small">{comment.when}</span></div>
                  <div className="body">{comment.body}</div>
                </div>
                {comment.canDelete
                  ? <button className="ghost icon-button small" title="Delete Comment" aria-label="Delete comment"
                      onClick={() => void run(() => del(`comments/${comment.id}`))}><Icon name="trash" /></button>
                  : <span />}
              </div>
            ))}
          </div>
          <CommentForm itemID={item.id} onSent={changed} />
          <h3>Versions</h3>
          {file.versions.length === 0 && <p className="muted small">Only the current version.</p>}
          <div className="side-list">
            {file.versions.map((version) => (
              <div className="item" key={version.number}>
                <div className="grow"><strong>Version {version.number}</strong><div className="muted small">{version.date} · {version.size}</div></div>
                <a className="button ghost icon-button small" href={`/download/${item.id}?version=${version.number}`} title="Download"
                  aria-label={`Download version ${version.number}`}><Icon name="download" /></a>
                {item.canWrite && (
                  <button className="small" onClick={() => void run(() => post(`items/${item.id}/versions/${version.number}/restore`))}>Restore</button>
                )}
              </div>
            ))}
          </div>
          {(item.canRename || item.canDelete) && (
            <>
              <h3>Manage</h3>
              <div className="side-actions">
                {item.canRename && (
                  <>
                    <button className="small" onClick={() => void actions.rename(item.id, item.name)}><Icon name="edit" />Rename</button>
                    <button className="small" onClick={() => actions.move(item.id, item.name, item.parentID)}><Icon name="folder" />Move…</button>
                  </>
                )}
                {item.canDelete && (
                  <button className="small danger" onClick={async () => {
                    // The file is in the trash now: back to its folder.
                    if (await actions.remove(item.id, item.name)) { void refresh(); navigate(file.backHref); }
                  }}><Icon name="trash" />Delete</button>
                )}
              </div>
            </>
          )}
        </aside>
      </div>
      {actions.dialog}
    </div>
  );
}

/// A comment box: ⌘Return or Ctrl+Return sends, as in most chat boxes.
function CommentForm({ itemID, onSent }: { itemID: string; onSent: () => void }) {
  const toast = useToast();
  const [body, setBody] = useState("");
  const [busy, setBusy] = useState(false);

  async function send(event?: FormEvent) {
    event?.preventDefault();
    if (!body.trim() || busy) return;
    setBusy(true);
    try {
      await post(`items/${itemID}/comments`, { body });
      setBody("");
      onSent();
    } catch (error) {
      toast(errorMessage(error), "error");
    } finally {
      setBusy(false);
    }
  }

  return (
    <form className="comment-form" onSubmit={send}>
      <textarea name="body" maxLength={4000} placeholder="Add a comment" aria-label="Add a comment" value={body}
        onChange={(event) => setBody(event.target.value)}
        onKeyDown={(event) => { if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) void send(event); }} />
      <div className="row"><button className="small primary" type="submit" disabled={busy}>Comment</button></div>
    </form>
  );
}
