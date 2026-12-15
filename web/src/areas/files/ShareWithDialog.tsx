import { type FormEvent, useEffect, useRef, useState } from "react";
import { useDialogs } from "../../components/dialogs";
import { del, errorMessage, get, post } from "../../lib/api";
import { initials } from "../../lib/format";
import type { Person, SharingInfo, SpaceMember } from "./types";

const roleNames = { editor: "Can edit", viewer: "Can view" };

/// Share with…: who has a folder, and a picker of the server's other accounts to add.
/// `onClose(changed)` says whether anyone was added or removed.
export function ShareWithDialog({ id, name, onClose }: { id: string; name: string; onClose: (changed: boolean) => void }) {
  const ref = useRef<HTMLDialogElement>(null);
  const dialogs = useDialogs();
  const [state, setState] = useState<SharingInfo>();
  const [people, setPeople] = useState<Person[]>([]);
  const [error, setError] = useState<string>();
  const [changed, setChanged] = useState(false);
  const [person, setPerson] = useState("");
  const [role, setRole] = useState<"editor" | "viewer">("editor");

  useEffect(() => {
    ref.current?.showModal();
    Promise.all([get<SharingInfo>(`items/${id}/sharing`), get<Person[]>("people")]).then(
      ([info, everyone]) => { setState(info); setPeople(everyone); },
      (failure) => setError(errorMessage(failure)),
    );
    const dialog = ref.current;
    return () => dialog?.close();
  }, [id]);

  const members = state?.members ?? [];
  const canInvite = state?.canInvite !== false;
  const memberIDs = new Set(members.map((m) => m.userID));
  const available = people.filter((p) => !memberIDs.has(p.id));
  const chosen = available.some((p) => p.username === person) ? person : available[0]?.username ?? "";

  async function invite(event: FormEvent) {
    event.preventDefault();
    if (!chosen) return;
    try {
      const info = await post<SharingInfo>(`items/${id}/share`, { username: chosen, role });
      setState((current) => ({ ...current, ...info }));
      setChanged(true);
      setError(undefined);
    } catch (failure) {
      setError(errorMessage(failure));
    }
  }

  async function remove(member: SpaceMember) {
    const sure = await dialogs.confirm({
      title: `Remove ${member.displayName}?`,
      message: `“${name}” disappears from their Attic on every device. You can add them again later.`,
      confirmTitle: "Remove",
      destructive: true,
    });
    if (!sure || !state?.spaceID) return;
    try {
      await del(`spaces/${state.spaceID}/members/${member.userID}`);
      setState({ ...state, members: state.members.filter((m) => m.userID !== member.userID) });
      setChanged(true);
      setError(undefined);
    } catch (failure) {
      setError(errorMessage(failure));
    }
  }

  return (
    <dialog ref={ref} className="share-dialog" aria-label={`Share ${name}`}
      onCancel={(event) => { event.preventDefault(); onClose(changed); }}>
      <h2>Share “{name}”</h2>
      <p className="muted small">People you add see this folder at the top of their Attic. Editors can change files; viewers can only open them.</p>
      {state && (members.length === 0
        ? <p className="muted">Only you have this folder. Add people and it appears at the top of their Attic, on every device they use.</p>
        : (
          <ul className="share-members">
            {members.map((m) => (
              <li key={m.userID}>
                <span className="avatar small">{initials(m.displayName)}</span>
                <span className="who">{m.displayName}<span className="muted">@{m.username}</span></span>
                <span className="muted role">{m.isOwner ? "Owner" : roleNames[m.role]}</span>
                {canInvite && !m.isOwner
                  ? <button className="ghost small danger" type="button" onClick={() => void remove(m)}>Remove</button>
                  : <span />}
              </li>
            ))}
          </ul>
        ))}
      {error && <p className="error">{error}</p>}
      {state && (!canInvite
        ? <p className="notice">This folder is inside a shared folder, so it's shared with the same people. Open the shared folder to change who has it.</p>
        : people.length === 0
          ? <p className="notice">No one else has an account on this server yet. An admin can invite people in Admin › People.</p>
          : available.length === 0
            ? <p className="muted">Everyone on this server already has this folder.</p>
            : (
              <form className="share-add" onSubmit={invite}>
                <select name="person" aria-label="Person" value={chosen} onChange={(event) => setPerson(event.target.value)}>
                  {available.map((p) => <option key={p.id} value={p.username}>{p.displayName} (@{p.username})</option>)}
                </select>
                <select name="role" aria-label="Access" value={role} onChange={(event) => setRole(event.target.value as "editor" | "viewer")}>
                  <option value="editor">{roleNames.editor}</option>
                  <option value="viewer">{roleNames.viewer}</option>
                </select>
                <button className="primary" type="submit">Add</button>
              </form>
            ))}
      <div className="dialog-actions"><button type="button" onClick={() => onClose(changed)}>Done</button></div>
    </dialog>
  );
}
