import { type FormEvent, Fragment, type ReactNode, useCallback, useEffect, useState } from "react";
import { Link, Navigate, useLocation, useParams } from "react-router";
import { Icon, Mark } from "../../components/Icon";
import { ThemeButton } from "../../components/Shell";
import { APIError, errorMessage, get, post } from "../../lib/api";
import { useSession } from "../../lib/session";
import { FileRequest } from "./FileRequest";
import { MessageCard } from "./Message";
import { FileDetails, Preview, type Probes } from "../../components/preview/Preview";
import type { SharePageData, ShareRow } from "./types";

/// What the server says about a link that can't be shown (ShareLinkAPI / SharePageController.Problem).
const headings: Record<string, string> = {
  notFound: "Link not found",
  linksOff: "Links are off",
  expired: "This link has expired",
  revoked: "This link was turned off",
  notInLink: "Not found",
  noDownloadsLeft: "No downloads left",
};

type State =
  | { status: "loading" }
  | { status: "ready"; page: SharePageData }
  | { status: "password" }
  | { status: "signIn" }
  | { status: "problem"; heading: string; message: string };

/// A share link: `/files/<token>`, and `/files/<token>/i/<item>` for something inside a
/// shared folder. Asks for the password first when the link has one.
export function SharePage() {
  const { token = "", itemID } = useParams();
  const location = useLocation();
  const [state, setState] = useState<State>({ status: "loading" });
  const [generation, setGeneration] = useState(0);

  useEffect(() => {
    let current = true;
    const path = itemID ? `web/links/${token}/items/${itemID}` : `web/links/${token}`;
    get<SharePageData>(path).then(
      (page) => { if (current) setState({ status: "ready", page }); },
      (failed) => {
        if (!current) return;
        if (failed instanceof APIError && failed.code === "needsPassword") setState({ status: "password" });
        else if (failed instanceof APIError && failed.code === "needsSignIn") setState({ status: "signIn" });
        else {
          const code = failed instanceof APIError ? failed.code : undefined;
          setState({ status: "problem", heading: (code && headings[code]) || "Something went wrong", message: errorMessage(failed) });
        }
      },
    );
    return () => { current = false; };
  }, [token, itemID, generation]);

  switch (state.status) {
    case "loading":
      return null;
    case "signIn":
      return <Navigate to={`/login?next=${encodeURIComponent(location.pathname)}`} replace />;
    case "password":
      return <LinkPassword token={token} onUnlock={() => setGeneration((n) => n + 1)} />;
    case "problem":
      return <MessageCard heading={state.heading} message={state.message} />;
    case "ready":
      if (state.page.kind === "request") return <SharedTitle title={`Send files to ${state.page.request?.askedBy ?? "Attic"}`}><FileRequest page={state.page} /></SharedTitle>;
      return (
        <SharedTitle title={`${state.page.name} – shared from Attic`}>
          {state.page.kind === "folder" ? <SharedFolder page={state.page} /> : <SharedFile page={state.page} />}
        </SharedTitle>
      );
  }
}

/// Share pages keep the titles they had: "<name> – shared from Attic".
function SharedTitle({ title, children }: { title: string; children: ReactNode }) {
  useEffect(() => { document.title = title; }, [title]);
  return <>{children}</>;
}

// MARK: Password

function LinkPassword({ token, onUnlock }: { token: string; onUnlock: () => void }) {
  const { server } = useSession();
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const title = "A private link – shared from Attic";
  useEffect(() => { document.title = title; }, []);

  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError(undefined);
    try {
      await post(`web/links/${token}/unlock`, { password });
      onUnlock();
    } catch (failed) {
      setError(errorMessage(failed));
      setBusy(false);
    }
  }

  // The page says nothing about what the link shares until the password is in.
  return (
    <main className="center">
      <form className="card" onSubmit={submit}>
        <div className="brand"><Mark />{server.name}</div>
        <h1>{title}</h1>
        <p className="lede">This link needs a password. Ask the person who sent it.</p>
        {error && <p className="error" role="alert">{error}</p>}
        <label className="field">Password
          <input type="password" name="password" autoFocus required value={password} onChange={(event) => setPassword(event.target.value)} />
        </label>
        <button className="primary" type="submit" disabled={busy}>Open</button>
      </form>
    </main>
  );
}

// MARK: The bar along the top

function ShareBar({ page, meta, download }: { page: SharePageData; meta?: ReactNode; download?: ReactNode }) {
  const { server } = useSession();
  return (
    <header className="viewer-bar">
      <span className="brand"><Mark /></span>
      <div className="title">
        <div className="crumbs">
          <span>{server.name}</span>
          {page.crumbs.map((crumb) => (
            <Fragment key={crumb.href}><span className="sep">/</span><Link to={crumb.href}>{crumb.name}</Link></Fragment>
          ))}
        </div>
        <div><strong>{page.name}</strong>{meta}</div>
      </div>
      <div className="grow" />
      <div className="actions">
        {page.expires && <span className="small muted hide-narrow">Link expires {page.expires}</span>}
        <ThemeButton />
        {download}
      </div>
    </header>
  );
}

// MARK: A folder

function SharedFolder({ page }: { page: SharePageData }) {
  const items = page.items ?? [];
  return (
    <div className="share-page">
      <ShareBar page={page} download={page.zipHref && (
        <a className="button primary pill" href={page.zipHref} download><Icon name="download" />Download All</a>
      )} />
      <main className="share-folder">
        <div className="page-head"><div><h1>{page.name}</h1><p className="lede">Shared by {page.sharedBy} · {page.summary}</p></div></div>
        {page.downloadsUsedUp && <p className="notice">This link has been downloaded as many times as its owner allowed.</p>}
        {items.length === 0 ? <div className="empty">This folder is empty.</div> : page.isGallery ? (
          <div className="gallery">
            {items.map((item) => (
              <Link key={item.href} className={`gallery-tile ${item.icon}`} to={item.href} title={item.name}>
                <Picture src={item.cover} alt={item.name} fallback={
                  <span className="gallery-icon"><Icon name={item.icon} /><span>{item.name}</span></span>
                } />
                {item.isVideo && <span className="gallery-badge"><Icon name="video" /></span>}
              </Link>
            ))}
          </div>
        ) : (
          <table className="list">
            <thead><tr><th>Name</th><th className="hide-narrow">Modified</th><th className="hide-narrow">Size</th><th /></tr></thead>
            <tbody>{items.map((item) => <FolderRow key={item.href} item={item} />)}</tbody>
          </table>
        )}
      </main>
      <footer className="share-foot">Shared privately from a family server with Attic</footer>
    </div>
  );
}

function FolderRow({ item }: { item: ShareRow }) {
  return (
    <tr>
      <td className="name">
        <Link to={item.href}>
          <span className={`thumb ${item.icon}`}><Picture src={item.thumb} alt="" fallback={<Icon name={item.icon} />} /></span>
          <span className="item-name"><span>{item.name}</span><span className="meta">{item.meta}</span></span>
        </Link>
      </td>
      <td className="hide-narrow muted">{item.modified}</td>
      <td className="hide-narrow muted">{item.size}</td>
      <td className="actions">
        {item.downloadHref && (
          <a className="button ghost icon-button small" href={item.downloadHref} title="Download" aria-label={`Download ${item.name}`}>
            <Icon name="download" />
          </a>
        )}
      </td>
    </tr>
  );
}

/// A thumbnail, or the type icon when there's none or the server can't draw it (404).
function Picture({ src, alt, fallback }: { src?: string; alt: string; fallback: ReactNode }) {
  const [failed, setFailed] = useState(false);
  if (!src || failed) return <>{fallback}</>;
  return <img src={src} alt={alt} loading="lazy" onError={() => setFailed(true)} />;
}

// MARK: A file

function SharedFile({ page }: { page: SharePageData }) {
  const preview = page.preview!;
  const [probes, setProbes] = useState<Probes>({});
  const onProbe = useCallback((probe: string, value: string) => {
    setProbes((current) => (current[probe] === value ? current : { ...current, [probe]: value }));
  }, []);
  useEffect(() => setProbes({}), [preview.inlineHref]);
  return (
    <div className="share-page viewer-page">
      <ShareBar
        page={page}
        meta={<span className="meta">{preview.ext}<span className="sep">|</span>{preview.size}</span>}
        download={preview.downloadHref && (
          <a className="button primary pill" href={preview.downloadHref}><Icon name="download" />Download</a>
        )}
      />
      <div className="viewer-body">
        <div className="viewer-stage"><Preview key={preview.inlineHref} preview={preview} onProbe={onProbe} /></div>
        <aside className="viewer-side share-side">
          <h3>Shared by</h3>
          <div className="owner">
            <span className="avatar">{page.sharerInitials}</span>
            <div><strong>{page.sharedBy}</strong><div className="muted small">{page.sharedAt}</div></div>
          </div>
          {!preview.downloadHref && (
            <p className="notice">
              {page.downloadsUsedUp
                ? "No downloads left: this link has been downloaded as many times as its owner allowed."
                : "View only: downloads are off for this link."}
            </p>
          )}
          <h3>Details</h3>
          <FileDetails details={preview.details} probes={probes} />
          <p className="share-foot">Shared privately from a family server with Attic</p>
        </aside>
      </div>
    </div>
  );
}
