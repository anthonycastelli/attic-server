import { Link } from "react-router";
import { useDialogs } from "../../components/dialogs";
import { Icon } from "../../components/Icon";
import { Loading, LoadError } from "../../components/Status";
import { useToast } from "../../components/toast";
import { del, errorMessage, get } from "../../lib/api";
import { useSession } from "../../lib/session";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { dropPicture } from "./ItemTable";
import type { Storage, StorageRow } from "./types";

/// `/storage`: where someone's space went, and what they could clear out.
export function StoragePage() {
  useTitle("Storage");
  const { data, error, reload } = useLoad(() => get<Storage>("web/storage"), []);
  const dialogs = useDialogs();
  const toast = useToast();
  const { refresh } = useSession();
  if (!data) return error ? <LoadError message={error} retry={reload} /> : <Loading />;

  async function trash(file: StorageRow) {
    try {
      const sure = await dialogs.confirm({
        title: `Move “${file.name}” to the trash?`,
        message: "You can restore it from Trash for 30 days. Anyone it's shared with loses it too.",
        confirmTitle: "Move to Trash",
        destructive: true,
        action: () => del(`items/${file.id}`),
      });
      if (sure) { reload(); void refresh(); }
    } catch (failure) {
      toast(errorMessage(failure), "error");
    }
  }

  const row = (file: StorageRow) => (
    <tr key={file.id}>
      <td className="name"><Link to={file.href}>
        <span className={`thumb ${file.icon}`}>{file.thumb ? <img src={file.thumb} alt="" loading="lazy" onError={dropPicture} /> : <Icon name={file.icon} />}</span>
        <span className="item-name"><span>{file.name}</span><span className="meta">{file.size} · {file.modified}</span></span>
      </Link></td>
      <td className="hide-narrow muted">{file.folderHref ? <Link className="quiet" to={file.folderHref}>{file.folder}</Link> : file.folder}</td>
      <td className="actions"><button className="ghost small" type="button" onClick={() => void trash(file)}>Move to Trash</button></td>
    </tr>
  );

  return (
    <>
      <h1>Storage</h1>
      <p className="lede space-below">{data.summary}. Everything in your own folders counts, including earlier versions and the trash. Shared folders count toward the person who owns them.</p>
      <div className="space-bar" role="img" aria-label={data.summary}>
        {data.segments.map((segment) => (
          <span key={segment.style} className={segment.style} style={{ width: `${segment.percent}%` }} title={`${segment.label}: ${segment.size}`} />
        ))}
      </div>
      <ul className="space-legend">
        {data.segments.map((segment) => <li key={segment.style}><span className={`dot ${segment.style}`} />{segment.label}<span className="muted">{segment.size}</span></li>)}
      </ul>

      {data.trash && (
        <div className="space-tip">
          <div><strong>{data.trash} in the trash</strong><p className="muted small">Deleted files still count until the trash is emptied, which happens on its own after {data.trashDays} days.</p></div>
          <Link className="button" to="/trash">Review Trash</Link>
        </div>
      )}

      {data.duplicates.length > 0 && (
        <>
          <h2 className="space-heading">Duplicates <span className="muted">{data.duplicateTotal} in extra copies</span></h2>
          <p className="muted small">The same file in more than one place. The oldest copy is listed first.</p>
          {data.duplicates.map((group) => (
            <table className="list space-group" key={group.files[0]?.id}>
              <thead><tr><th>{group.size} each · {group.extra} in extra copies</th><th className="hide-narrow">Folder</th><th /></tr></thead>
              <tbody>{group.files.map(row)}</tbody>
            </table>
          ))}
        </>
      )}

      {data.oldVideos.length > 0 && (
        <>
          <h2 className="space-heading">Old videos</h2>
          <p className="muted small">Videos nobody has changed in over a year, largest first.</p>
          <table className="list"><tbody>{data.oldVideos.map(row)}</tbody></table>
        </>
      )}

      <h2 className="space-heading">Largest files</h2>
      {data.largest.length === 0
        ? <p className="muted">Nothing here yet.</p>
        : <table className="list"><tbody>{data.largest.map(row)}</tbody></table>}
    </>
  );
}
