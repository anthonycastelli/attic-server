import { type ReactEventHandler, useState } from "react";
import { Link } from "react-router";
import { Icon } from "../../components/Icon";
import type { ItemActions } from "./actions";
import type { Row } from "./types";

/// A file the server can't draw answers its thumbnail with 404: drop the picture and the
/// type icon underneath shows instead.
export const dropPicture: ReactEventHandler<HTMLImageElement> = (event) => { event.currentTarget.hidden = true; };

/// The list and grid of items in a folder, a search, Starred or Recent. Which one shows is
/// the `data-view` of the page around it.
export function ItemTable({ items, actions, onRemoved, onStarred }: {
  items: Row[];
  actions: ItemActions;
  /// After an item went to the trash.
  onRemoved: () => void;
  /// After a star changed, with the new state.
  onStarred: (row: Row, starred: boolean) => void;
}) {
  const [copied, setCopied] = useState<string>();
  return (
    <>
      <table className="list list-view">
        <thead><tr><th>Name</th><th className="hide-narrow">Modified</th><th className="hide-narrow">Size</th><th /></tr></thead>
        <tbody>
          {items.map((item) => (
            <tr key={item.id}>
              <td className="name"><Link to={item.href}>
                <span className={`thumb ${item.icon}`}><Icon name={item.icon} />{item.thumb && <img src={item.thumb} alt="" loading="lazy" onError={dropPicture} />}</span>
                <span className="item-name">
                  <span>
                    {item.name}
                    {item.isStarred && <svg className="i star-mark" role="img" aria-label="Starred"><use href="/icons.svg#star-fill" /></svg>}
                    {item.isShared && <span className="badge">Shared</span>}
                    {item.hasLink && <span className="badge accent">Link</span>}
                  </span>
                  <span className="meta">{item.meta}</span>
                </span>
              </Link></td>
              <td className="hide-narrow muted">{item.modified}</td>
              <td className="hide-narrow muted">{item.size}</td>
              <td className="actions"><span className="row-actions">
                <button className="ghost icon-button small star-toggle" aria-pressed={item.isStarred} title={item.isStarred ? "Unstar" : "Star"}
                  aria-label={`Star ${item.name}`} onClick={async () => {
                    const starred = await actions.star(item.id, item.isStarred);
                    if (starred !== undefined) onStarred(item, starred);
                  }}>
                  <Icon name="star" className="i off" /><Icon name="star-fill" className="i on" />
                </button>
                {item.isFile && (
                  <a className="button ghost icon-button small" href={`/download/${item.id}`} title="Download" aria-label={`Download ${item.name}`}><Icon name="download" /></a>
                )}
                {item.canShareWith && (
                  <button className="ghost icon-button small" title="Share with…" aria-label={`Share ${item.name} with people`}
                    onClick={() => actions.shareWith(item.id, item.name)}><Icon name="people" /></button>
                )}
                {item.canShare && (copied === item.id
                  ? <button className="ghost small" disabled>Link copied</button>
                  : (
                    <button className="ghost icon-button small" title="Copy Link" aria-label="Copy Link"
                      onClick={async () => { if (await actions.copyLink(item.id)) setCopied(item.id); }}><Icon name="link" /></button>
                  ))}
                {item.canRename && (
                  <>
                    <button className="ghost icon-button small" title="Rename" aria-label="Rename"
                      onClick={() => void actions.rename(item.id, item.name)}><Icon name="edit" /></button>
                    <button className="ghost icon-button small" title="Move…" aria-label={`Move ${item.name}`}
                      onClick={() => actions.move(item.id, item.name, item.parentID)}><Icon name="folder" /></button>
                  </>
                )}
                {item.canDelete && (
                  <button className="ghost icon-button small danger" title="Delete" aria-label="Delete"
                    onClick={async () => { if (await actions.remove(item.id, item.name)) onRemoved(); }}><Icon name="trash" /></button>
                )}
              </span></td>
            </tr>
          ))}
        </tbody>
      </table>
      <div className="grid-view">
        {items.map((item) => (
          <Link key={item.id} className="grid-card" to={item.href}>
            <span className={`cover ${item.icon}`}><Icon name={item.icon} />{item.cover && <img src={item.cover} alt="" loading="lazy" onError={dropPicture} />}</span>
            <strong>{item.name}</strong>
            <span className="meta">{item.meta}</span>
          </Link>
        ))}
      </div>
    </>
  );
}

/// List or grid, remembered in this browser.
export function useView(): ["list" | "grid", (view: "list" | "grid") => void] {
  const [view, setView] = useState<"list" | "grid">(() => {
    try {
      return localStorage.getItem("attic-view") === "grid" ? "grid" : "list";
    } catch {
      return "list";
    }
  });
  return [view, (next) => {
    setView(next);
    try { localStorage.setItem("attic-view", next); } catch { /* storage off: just this page */ }
  }];
}

export function ViewToggle({ view, setView }: { view: "list" | "grid"; setView: (view: "list" | "grid") => void }) {
  return (
    <div className="segmented" role="group" aria-label="View">
      <button type="button" aria-pressed={view === "list"} title="List" aria-label="List" onClick={() => setView("list")}><Icon name="list" /></button>
      <button type="button" aria-pressed={view === "grid"} title="Grid" aria-label="Grid" onClick={() => setView("grid")}><Icon name="grid" /></button>
    </div>
  );
}
