import { createContext, useContext } from "react";
import { Outlet, useParams } from "react-router";
import { NotFound } from "../../components/NotFound";
import { APIError, get } from "../../lib/api";
import { type Loaded, useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { FileViewer } from "./FileViewer";
import type { ItemPage as ItemPageData } from "./types";

/// The page's data, or null when the item isn't there (or isn't this person's to see).
type Item = Loaded<ItemPageData | null>;

const ItemContext = createContext<Item | null>(null);

/// The loaded folder, for the FolderPage inside the shell.
export function useItemPage(): Item {
  const loaded = useContext(ItemContext);
  if (!loaded) throw new Error("useItemPage outside ItemPage");
  return loaded;
}

/// Loads `/api/v1/web/browse[/:id]`; a missing item is null rather than an error.
export function loadItem(id: string | undefined): Promise<ItemPageData | null> {
  return get<ItemPageData>(id ? `web/browse/${id}` : "web/browse").catch((error) => {
    if (error instanceof APIError && (error.status === 404 || error.status === 403)) return null;
    throw error;
  });
}

/// `/browse`, `/browse/:id` and `/item/:id`: a folder opens in the shell, a file in its
/// own full-window viewer. Which one it is comes with the data, so this loads it first.
export function ItemPage() {
  const { id } = useParams();
  const loaded = useLoad(() => loadItem(id), [id]);
  const { data } = loaded;
  useTitle(data === null ? "Not Found" : data?.title);
  if (data === null) return <NotFound message="This file or folder isn't here. It may have been moved or deleted, or it isn't shared with you." />;
  if (data?.kind === "file" && data.file) return <FileViewer page={data} file={data.file} reload={loaded.reload} />;
  return <ItemContext.Provider value={loaded}><Outlet /></ItemContext.Provider>;
}
