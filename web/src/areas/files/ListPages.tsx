import type { ReactNode } from "react";
import { Link, useParams } from "react-router";
import { useDialogs } from "../../components/dialogs";
import { Loading, LoadError } from "../../components/Status";
import { useToast } from "../../components/toast";
import { del, errorMessage, get, post } from "../../lib/api";
import { useSession } from "../../lib/session";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import type { ActivityRow, Deleted, LinkRow, Trash, TrashRow } from "./types";

/// A titled table of rows with buttons, as Activity, Links, Trash and Deleted show them.
function ListTable({ heading, lede, columns, rows, empty }: {
  heading: string;
  lede: string;
  columns: string[];
  rows: { key: string; cells: ReactNode[]; actions?: ReactNode; href?: string }[];
  empty: string;
}) {
  return (
    <>
      <h1>{heading}</h1>
      <p className="lede space-below">{lede}</p>
      <table className="list">
        <thead><tr>{columns.map((column, i) => <th key={i}>{column}</th>)}<th /></tr></thead>
        <tbody>
          {rows.map((row) => (
            <tr key={row.key}>
              {row.cells.map((cell, i) => <td key={i}>{cell}</td>)}
              <td className="actions">
                {row.actions}
                {row.href && <Link className="button" to={row.href}>Open</Link>}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {rows.length === 0 && <p className="muted space-above">{empty}</p>}
    </>
  );
}

/// Runs a change from a list's button, then loads the list again; a failure is a toast.
function useRun(reload: () => void) {
  const toast = useToast();
  const { refresh } = useSession();
  return async (action: () => Promise<unknown>) => {
    try {
      await action();
      reload();
      void refresh();
    } catch (error) {
      toast(errorMessage(error), "error");
    }
  };
}

/// Notifications, newest first. Opening the page marks them read.
export function ActivityPage() {
  useTitle("Activity");
  const { data, error, reload } = useLoad(() => get<ActivityRow[]>("web/activity"), []);
  if (!data) return error ? <LoadError message={error} retry={reload} /> : <Loading />;
  return (
    <ListTable
      heading="Activity"
      lede="What others did in your shared folders, comments, and files sent through your file requests."
      columns={["", "When"]}
      rows={data.map((note) => ({
        key: note.id,
        cells: [
          <>
            {(note.unread ? "● " : "") + note.text}
            {note.path && <small className="activity-path">{note.path}</small>}
          </>,
          note.when,
        ],
        href: note.href,
      }))}
      empty="Nothing yet. When someone adds files to a folder you share, comments, or sends files to your file request, it shows up here."
    />
  );
}

export function LinksPage() {
  useTitle("Links");
  const { data, error, reload } = useLoad(() => get<LinkRow[]>("web/links"), []);
  const run = useRun(reload);
  if (!data) return error ? <LoadError message={error} retry={reload} /> : <Loading />;
  return (
    <ListTable
      heading="Links"
      lede="Links you've shared. Revoking one stops it working at once."
      columns={["Item", "Link", "Details"]}
      rows={data.map((link) => ({
        key: link.id,
        cells: [link.itemName, link.url, link.summary],
        actions: <button className="danger" onClick={() => void run(() => del(`links/${link.id}`))}>Revoke</button>,
        href: `/browse/${link.itemID}`,
      }))}
      empty="You haven't shared any links."
    />
  );
}

function trashCells(entry: TrashRow) {
  return [entry.name, entry.deleted, entry.size];
}

export function TrashPage() {
  useTitle("Trash");
  const dialogs = useDialogs();
  const { data, error, reload } = useLoad(() => get<Trash>("web/trash"), []);
  const run = useRun(reload);
  if (!data) return error ? <LoadError message={error} retry={reload} /> : <Loading />;

  async function purge(entry: TrashRow) {
    const sure = await dialogs.confirm({
      title: `Delete “${entry.name}” for good?`,
      message: "It's removed from the disk, with its older versions. This can't be undone.",
      confirmTitle: "Delete Forever",
      destructive: true,
    });
    if (sure) await run(() => del(`trash/${entry.id}`));
  }

  return (
    <ListTable
      heading="Trash"
      lede={`Deleted items stay here for ${data.trashDays} days and still count toward your storage.`}
      columns={["Name", "Deleted", "Size"]}
      rows={data.rows.map((entry) => ({
        key: entry.id,
        cells: trashCells(entry),
        actions: (
          <>
            <button onClick={() => void run(() => post(`trash/${entry.id}/restore`))}>Restore</button>
            <button className="danger" onClick={() => void purge(entry)}>Delete Now</button>
          </>
        ),
      }))}
      empty="The trash is empty."
    />
  );
}

/// What was deleted from one folder, to restore in place.
export function DeletedPage() {
  const { id = "" } = useParams();
  const { data, error, reload } = useLoad(() => get<Deleted>(`web/deleted/${id}`), [id]);
  useTitle(data && `Deleted from ${data.name}`);
  const run = useRun(reload);
  if (!data) return error ? <LoadError message={error} retry={reload} /> : <Loading />;
  return (
    <ListTable
      heading={`Deleted from ${data.name}`}
      lede={`Restore puts an item back in ${data.name}. Deleted items stay in the trash for ${data.trashDays} days.`}
      columns={["Name", "Deleted", "Size"]}
      rows={data.rows.map((entry) => ({
        key: entry.id,
        cells: trashCells(entry),
        actions: <button onClick={() => void run(() => post(`trash/${entry.id}/restore`))}>Restore</button>,
      }))}
      empty="Nothing deleted from this folder is still in the trash."
    />
  );
}
