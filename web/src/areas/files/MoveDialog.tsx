import { useState } from "react";
import { Modal } from "../../components/Modal";
import { Icon } from "../../components/Icon";
import { get, patch } from "../../lib/api";
import { useLoad } from "../../lib/useLoad";
import type { ItemPage } from "./types";

/// Move…: pick the folder to move an item into, starting where it is now.
export function MoveDialog({ id, name, from, onMoved, onClose }: {
  id: string; name: string; from?: string; onMoved: () => void; onClose: () => void;
}) {
  const [at, setAt] = useState<string | undefined>(from);
  const { data, error } = useLoad(() => get<ItemPage>(at ? `web/browse/${at}` : "web/browse"), [at]);
  const folder = data?.kind === "folder" ? data.folder : undefined;
  const folders = folder?.items.filter((row) => !row.isFile && row.id !== id) ?? [];
  const here = folder?.id;

  return (
    <Modal
      title={`Move “${name}”`}
      confirmTitle="Move Here"
      onClose={onClose}
      onConfirm={async () => {
        if (!folder) return false;
        if (!folder.canWrite) throw new Error(`You can't add files to ${folder.name}.`);
        if (here === from) return undefined;
        await patch(`items/${id}`, { parentID: here });
        onMoved();
      }}
    >
      <div className="crumbs">
        {data?.crumbs.map((crumb) => (
          <span key={crumb.id}><a href="#" onClick={(event) => { event.preventDefault(); setAt(crumb.id); }}>{crumb.name}</a><span className="sep">/</span></span>
        ))}
        <strong>{folder?.name ?? "…"}</strong>
      </div>
      {error && <p className="error">{error}</p>}
      <div className="side-list">
        {folder && folders.length === 0 && <p className="muted small">No folders in here.</p>}
        {folders.map((row) => (
          <button key={row.id} type="button" className="ghost item" onClick={() => setAt(row.id)}>
            <Icon name="folder" />{row.name}
          </button>
        ))}
      </div>
    </Modal>
  );
}
