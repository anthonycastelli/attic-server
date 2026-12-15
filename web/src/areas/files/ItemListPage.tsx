import { useSearchParams } from "react-router";
import { Loading, LoadError } from "../../components/Status";
import { get } from "../../lib/api";
import { useSession } from "../../lib/session";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { useItemActions } from "./actions";
import { ItemTable, useView } from "./ItemTable";
import type { ItemList } from "./types";

/// Search results, Starred and Recent: lists of items with a heading.
export function ItemListPage({ kind }: { kind: "search" | "starred" | "recent" }) {
  const [params] = useSearchParams();
  const query = params.get("q") ?? "";
  const path = kind === "search" ? `web/search?q=${encodeURIComponent(query)}` : `web/${kind}`;
  const { data, error, reload, setData } = useLoad(() => get<ItemList>(path), [path]);
  const { refresh } = useSession();
  const [view] = useView();
  const changed = () => { reload(); void refresh(); };
  const actions = useItemActions(changed);
  useTitle(kind === "search" ? "Search" : kind === "starred" ? "Starred" : "Recent");

  if (!data) return error ? <LoadError message={error} retry={reload} /> : <Loading />;
  return (
    <div data-view={view} data-browser>
      <div className="page-head"><div><h1>{data.heading}</h1><p className="lede">{data.summary}</p></div></div>
      {data.items.length === 0
        ? <div className="empty">Nothing matches that.</div>
        : (
          <ItemTable items={data.items} actions={actions} onRemoved={changed}
            onStarred={(row, starred) => setData((current) => {
              const list = current ?? data;
              // On Starred, an unstarred row goes away.
              const items = kind === "starred" && !starred
                ? list.items.filter((item) => item.id !== row.id)
                : list.items.map((item) => (item.id === row.id ? { ...item, isStarred: starred } : item));
              return { ...list, items };
            })} />
        )}
      {actions.dialog}
    </div>
  );
}
