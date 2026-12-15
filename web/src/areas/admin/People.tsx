import { useState } from "react";
import { Link, useNavigate, useSearchParams } from "react-router";
import { Icon } from "../../components/Icon";
import { LoadError, Loading } from "../../components/Status";
import { get } from "../../lib/api";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { NewPersonModal } from "./NewPerson";
import { AdminNav, QuotaBar, Stats } from "./parts";
import type { PeoplePage, PersonRow } from "./types";

type Filter = "all" | "admins" | "invited" | "disabled";

/// Server › People, the console's first page. Add Person opens over it (also at ?new=1,
/// where the old /server/people/new lands).
export function People() {
  useTitle("People – Server");
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const { data, error, reload } = useLoad(() => get<PeoplePage>("web/admin/people"), []);
  const [text, setText] = useState("");
  const [filter, setFilter] = useState<Filter>("all");
  const adding = params.has("new");
  const deleted = params.get("deleted");

  const setAdding = (open: boolean) => setParams((current) => {
    const next = new URLSearchParams(current);
    if (open) next.set("new", "1"); else next.delete("new");
    return next;
  }, { replace: !open });

  if (error) return <><AdminNav /><LoadError message={error} retry={reload} /></>;
  if (!data) return <><AdminNav /><Loading /></>;

  const matches = (person: PersonRow) => {
    const kind = filter === "all"
      || (filter === "admins" && (person.role === "admin" || person.role === "owner"))
      || person.status === filter;
    const query = text.trim().toLowerCase();
    return kind && (!query || `${person.name} ${person.username} ${person.email ?? ""}`.toLowerCase().includes(query));
  };
  const shown = data.people.filter(matches);
  const notice = deleted ? `${deleted}'s account is deleted. Their files are kept for 30 days.` : data.notice;

  const segment = (key: Filter, title: string) => (
    <button type="button" aria-pressed={filter === key} onClick={() => setFilter(key)}>{title} <span>{data.counts[key]}</span></button>
  );

  return (
    <>
      <AdminNav />
      <div className="page-head">
        <div><h1>People</h1><p className="lede">Accounts, storage and devices for everyone on this server.</p></div>
        <div className="grow" />
        <button type="button" className="button primary" onClick={() => setAdding(true)}><Icon name="plus" />Add Person</button>
      </div>
      <Stats stats={data.stats} />
      {notice && <p className="notice" role="status">{notice}</p>}
      <div className="people-tools">
        <label className="filter-search">
          <Icon name="search" />
          <input type="search" placeholder="Find a person" aria-label="Find a person" value={text} onChange={(event) => setText(event.target.value)} />
        </label>
        <div className="segmented text" role="group" aria-label="Show">
          {segment("all", "All")}
          {segment("admins", "Admins")}
          {data.counts.invited > 0 && segment("invited", "Invited")}
          {data.counts.disabled > 0 && segment("disabled", "Turned off")}
        </div>
      </div>
      <table className="list people">
        <thead><tr><th>Name</th><th>Role</th><th>Storage</th><th className="hide-narrow">Devices</th><th className="hide-narrow">Last active</th><th /></tr></thead>
        <tbody>
          {shown.map((person) => (
            <tr key={person.id} onClick={(event) => {
              if (!(event.target as HTMLElement).closest("a, button")) navigate(`/server/people/${person.id}`);
            }}>
              <td className="person-cell">
                <Link to={`/server/people/${person.id}`}>
                  <span className={`avatar-sm ${person.status}`}>{person.initials}</span>
                  <span>
                    <strong>{person.name}{person.isMe && <> <span className="you">You</span></>}</strong>
                    <small>{person.username}{person.email && <> · {person.email}</>}</small>
                  </span>
                </Link>
              </td>
              <td>
                <span className={`badge role-${person.role}`}>{person.roleLabel}</span>
                {person.statusLabel && <span className={`badge status-${person.status}`}>{person.statusLabel}</span>}
              </td>
              <td><span className="small">{person.usage}</span>{person.meter && <QuotaBar meter={person.meter} />}</td>
              <td className="hide-narrow">{person.devices}</td>
              <td className="hide-narrow muted">{person.lastActive}</td>
              <td className="actions"><Icon name="chevron" className="i chevron" /></td>
            </tr>
          ))}
        </tbody>
      </table>
      {shown.length === 0 && <p className="muted empty-filter">No one matches.</p>}
      {adding && <NewPersonModal page={data} onClose={() => setAdding(false)} onCreated={reload} />}
    </>
  );
}
