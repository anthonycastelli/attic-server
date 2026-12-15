import type { AreaRoutes } from "../../lib/areas";
import { Shell } from "../../components/Shell";
import { FolderPage } from "./FolderPage";
import { ItemListPage } from "./ItemListPage";
import { ItemPage } from "./ItemPage";
import { ActivityPage, DeletedPage, LinksPage, TrashPage } from "./ListPages";
import { RewindPage } from "./RewindPage";
import { StoragePage } from "./StoragePage";

/// A folder shows in the shell; a file in its own full window. ItemPage loads the item and
/// picks, so these sit outside the shell and bring it in for folders.
const item = (path: string) => ({
  path,
  element: <ItemPage />,
  children: [{ element: <Shell />, children: [{ index: true, element: <FolderPage /> }] }],
});

export const routes: AreaRoutes = {
  signedIn: [item("browse"), item("browse/:id"), item("item/:id")],
  shell: [
    { path: "search", element: <ItemListPage key="search" kind="search" /> },
    { path: "starred", element: <ItemListPage key="starred" kind="starred" /> },
    { path: "recent", element: <ItemListPage key="recent" kind="recent" /> },
    { path: "activity", element: <ActivityPage /> },
    { path: "links", element: <LinksPage /> },
    { path: "trash", element: <TrashPage /> },
    { path: "deleted/:id", element: <DeletedPage /> },
    { path: "rewind/:id", element: <RewindPage /> },
    { path: "storage", element: <StoragePage /> },
  ],
};
