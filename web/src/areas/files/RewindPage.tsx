import { type FormEvent, useEffect, useState } from "react";
import { Link, useParams } from "react-router";
import { useDialogs } from "../../components/dialogs";
import { Loading, LoadError } from "../../components/Status";
import { errorMessage, get, post } from "../../lib/api";
import { useSession } from "../../lib/session";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import type { Rewind, RewindEntry, RewindPlan } from "./types";

const groups: [keyof Pick<RewindPlan, "restored" | "reverted" | "removed" | "skipped">, string][] = [
  ["restored", "Come back from the trash"],
  ["reverted", "Go back to an earlier version"],
  ["removed", "Move to the trash"],
  ["skipped", "Can't be put back"],
];

/// "2026-12-14T09:30", the shape a datetime-local field takes, in this browser's time zone.
function localValue(date: Date) {
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

const changes = (plan: RewindPlan) => plan.restored.length + plan.reverted.length + plan.removed.length;

/// Picks a time to put a folder back to, previews the changes, then makes them.
export function RewindPage() {
  const { id = "" } = useParams();
  const { data, error, reload } = useLoad(() => get<Rewind>(`web/rewind/${id}`), [id]);
  useTitle(data && `Rewind ${data.name}`);
  const dialogs = useDialogs();
  const { refresh } = useSession();
  const [at, setAt] = useState(() => localValue(new Date(Date.now() - 3600 * 1000)));
  const [plan, setPlan] = useState<RewindPlan>();
  const [chosen, setChosen] = useState<Date>();
  const [failure, setFailure] = useState<string>();
  const [busy, setBusy] = useState(false);
  useEffect(() => { setPlan(undefined); setChosen(undefined); }, [id]);

  if (!data) return error ? <LoadError message={error} retry={reload} /> : <Loading />;

  async function preview(value: string) {
    setFailure(undefined);
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return;
    try {
      setPlan(await post<RewindPlan>(`items/${id}/rewind`, { date: date.toISOString(), dryRun: true }));
      setChosen(date);
    } catch (error) {
      setFailure(errorMessage(error));
    }
  }

  async function apply() {
    if (!chosen) return;
    const sure = await dialogs.confirm({
      title: "Rewind this folder?",
      message: `It goes back to how it was on ${chosen.toLocaleString()}. You can undo it: today's versions are kept, and removed items wait in the trash.`,
      confirmTitle: "Rewind",
    });
    if (!sure) return;
    setBusy(true);
    try {
      setPlan(await post<RewindPlan>(`items/${id}/rewind`, { date: chosen.toISOString(), dryRun: false }));
      void refresh();
    } catch (error) {
      setFailure(errorMessage(error));
    } finally {
      setBusy(false);
    }
  }

  const count = plan ? changes(plan) : 0;
  return (
    <>
      <div className="page-head">
        <div>
          <div className="crumbs">
            {data.crumbs.map((crumb) => <span key={crumb.id}><Link to={`/browse/${crumb.id}`}>{crumb.name}</Link><span className="sep">/</span></span>)}
          </div>
          <h1>Rewind {data.name}</h1>
          <p className="lede">Put this folder back as it was at an earlier time.</p>
        </div>
      </div>
      <section className="panel" data-rewind={data.id}>
        <form className="rewind-form" onSubmit={(event: FormEvent) => { event.preventDefault(); void preview(at); }}>
          <label htmlFor="rewind-at">Put it back as it was on</label>
          <div className="rewind-pick">
            <input id="rewind-at" type="datetime-local" required value={at} onChange={(event) => setAt(event.target.value)} />
            <div className="chips" role="group" aria-label="Quick choices">
              {[[3600, "An hour ago"], [86400, "Yesterday"], [604800, "A week ago"]].map(([seconds, label]) => (
                <button key={label} type="button" className="chip" onClick={() => {
                  const value = localValue(new Date(Date.now() - Number(seconds) * 1000));
                  setAt(value);
                  void preview(value);
                }}>{label}</button>
              ))}
            </div>
            <button type="submit">Preview</button>
          </div>
          <p className="hint">Files deleted since then come back, files edited go back to how they were, and files added since go to the trash. Nothing is lost: today's versions are kept and the trash holds what's removed for {data.trashDays} days. Renames and moves stay as they are.</p>
        </form>
        {plan && (
          <div className="rewind-plan">
            <h2 className="rewind-summary">
              {plan.applied
                ? `Done: ${count} ${count === 1 ? "item" : "items"} put back.`
                : count === 0 ? "Nothing in this folder changed since then." : `${count} ${count === 1 ? "item changes" : "items change"}`}
            </h2>
            <div className="rewind-groups">
              {groups.map(([key, title]) => plan[key].length > 0 && <Group key={key} title={title} entries={plan[key]} />)}
            </div>
            <div className="toolbar space-above">
              {!plan.applied && count > 0 && <button type="button" className="primary" disabled={busy} onClick={() => void apply()}>Rewind</button>}
              <Link className="button ghost" to={`/browse/${data.id}`}>{plan.applied ? "Open Folder" : "Cancel"}</Link>
            </div>
          </div>
        )}
        {failure && <p className="error">{failure}</p>}
      </section>
    </>
  );
}

function Group({ title, entries }: { title: string; entries: RewindEntry[] }) {
  return (
    <>
      <h3>{title} ({entries.length})</h3>
      <ul className="rewind-list">
        {entries.slice(0, 200).map((entry, i) => <li key={i}>{entry.path + (entry.kind === "folder" ? "/" : "")}</li>)}
        {entries.length > 200 && <li className="muted">and {entries.length - 200} more</li>}
      </ul>
    </>
  );
}
