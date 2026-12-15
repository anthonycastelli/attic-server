import { useEffect, useRef, useState } from "react";
import { Link } from "react-router";
import { useDialogs } from "../../components/dialogs";
import { Icon } from "../../components/Icon";
import { Loading, LoadError } from "../../components/Status";
import { post } from "../../lib/api";
import { useSession } from "../../lib/session";
import { useItemActions } from "./actions";
import { useItemPage } from "./ItemPage";
import { ItemTable, useView, ViewToggle } from "./ItemTable";
import { validName } from "./names";
import { useUploads } from "./uploads";

/// A folder's page: its files and folders, Upload (or drop files anywhere on the page),
/// New Folder, and the folder's own actions.
export function FolderPage() {
  const { data, error, reload, setData } = useItemPage();
  const { refresh } = useSession();
  const dialogs = useDialogs();
  const [view, setView] = useView();
  const input = useRef<HTMLInputElement>(null);
  const [over, setOver] = useState(false);
  const changed = () => { reload(); void refresh(); };
  const actions = useItemActions(changed);
  const uploads = useUploads(changed);
  const folder = data?.kind === "folder" ? data.folder : undefined;
  const folderID = folder?.id;
  const canWrite = folder?.canWrite ?? false;

  // Dropping files anywhere on the page uploads them here.
  const startUpload = useRef(uploads.start);
  startUpload.current = uploads.start;
  useEffect(() => {
    if (!folderID || !canWrite) return;
    const hasFiles = (event: DragEvent) => event.dataTransfer?.types.includes("Files") ?? false;
    const enter = (event: DragEvent) => { if (hasFiles(event)) { event.preventDefault(); setOver(true); } };
    const leave = (event: DragEvent) => { if (!event.relatedTarget) setOver(false); };
    const drop = (event: DragEvent) => {
      if (!hasFiles(event)) return;
      event.preventDefault();
      setOver(false);
      if (event.dataTransfer?.files.length) void startUpload.current(event.dataTransfer.files, folderID);
    };
    document.addEventListener("dragenter", enter);
    document.addEventListener("dragover", enter);
    document.addEventListener("dragleave", leave);
    document.addEventListener("drop", drop);
    return () => {
      document.removeEventListener("dragenter", enter);
      document.removeEventListener("dragover", enter);
      document.removeEventListener("dragleave", leave);
      document.removeEventListener("drop", drop);
    };
  }, [folderID, canWrite]);

  if (!data) return error ? <LoadError message={error} retry={reload} /> : <Loading />;
  if (!folder) return <Loading />;

  async function newFolder() {
    const name = await dialogs.askText({
      title: "New Folder",
      label: "Name",
      value: "Untitled Folder",
      confirmTitle: "Create",
      validate: validName,
      action: (text) => post("items", { parentID: folder!.id, name: text }),
    });
    if (name) reload();
  }

  return (
    <div data-folder={folder.id} data-view={view} data-browser>
      {folder.canWrite && (
        <>
          <div className="tiles">
            <button className="tile primary" onClick={() => input.current?.click()}><Icon name="upload" />Upload</button>
            <button className="tile" onClick={() => void newFolder()}><Icon name="folder-plus" />New Folder</button>
            <Link className="tile" to="/links"><Icon name="link" />Links</Link>
            <Link className="tile" to="/trash"><Icon name="trash" />Trash</Link>
          </div>
          <input ref={input} id="upload-input" type="file" multiple hidden onChange={(event) => {
            const files = event.target.files;
            if (files?.length) void uploads.start([...files], folder.id);
            event.target.value = "";
          }} />
        </>
      )}
      <div className="page-head">
        <div>
          {data.crumbs.length > 0 && (
            <div className="crumbs">
              {data.crumbs.map((crumb) => <span key={crumb.id}><Link to={`/browse/${crumb.id}`}>{crumb.name}</Link><span className="sep">/</span></span>)}
            </div>
          )}
          <h1>{folder.name}</h1>
          <p className="lede">{folder.summary}</p>
        </div>
        <div className="grow" />
        {folder.canShareWith && (
          <button type="button" className="pill" onClick={() => actions.shareWith(folder.id, folder.name)}><Icon name="people" />Share with…</button>
        )}
        {folder.canWrite && (
          <>
            <Link className="button pill" to={`/deleted/${folder.id}`} title="Deleted items from this folder"><Icon name="trash" />Deleted</Link>
            <Link className="button pill" to={`/rewind/${folder.id}`} title="Put this folder back as it was"><Icon name="clock" />Rewind…</Link>
          </>
        )}
        {folder.canRequestFiles && (
          <button type="button" className="pill" title="Get a link anyone can use to send you files"
            onClick={() => actions.requestFiles(folder.id, folder.name)}><Icon name="upload" />Request Files…</button>
        )}
        <ViewToggle view={view} setView={setView} />
      </div>
      {folder.items.length === 0
        ? <div className="empty">This folder is empty.{folder.canWrite && " Drop files here or use Upload."}</div>
        : (
          <ItemTable items={folder.items} actions={actions} onRemoved={changed}
            onStarred={(row, starred) => setData((current) => {
              const page = current ?? data;
              if (!page?.folder) return page;
              const items = page.folder.items.map((item) => (item.id === row.id ? { ...item, isStarred: starred } : item));
              return { ...page, folder: { ...page.folder, items } };
            })} />
        )}
      {folder.canWrite && <div className={`dropzone${over ? " over" : ""}`}>Drop files here to upload to {folder.name}</div>}
      {uploads.panel}
      {actions.dialog}
    </div>
  );
}
