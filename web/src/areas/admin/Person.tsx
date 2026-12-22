import { type FormEvent, useState } from "react";
import { Link, useNavigate, useParams, useSearchParams } from "react-router";
import { useDialogs } from "../../components/dialogs";
import { Icon } from "../../components/Icon";
import { Modal } from "../../components/Modal";
import { LoadError, Loading } from "../../components/Status";
import { useToast } from "../../components/toast";
import { del, errorMessage, get, patch, post } from "../../lib/api";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { InviteModal } from "./Invite";
import { looksLikeEmail, QuotaFields, quotaProblem } from "./NewPerson";
import { PasswordPair } from "./parts";
import type { Invite, PersonPage } from "./types";

/// One person: their profile, storage limit and sharing, devices, activity and sign-in
/// methods. Setting a password (?password=1), a new sign-in link and deleting them
/// (?delete=1) open in sheets over the page; turning them off and signing out devices ask
/// first.
export function Person() {
  const { id = "" } = useParams();
  const navigate = useNavigate();
  const [params, setParams] = useSearchParams();
  const { confirm } = useDialogs();
  const toast = useToast();
  const { data, error, reload, setData } = useLoad(() => get<PersonPage>(`web/admin/people/${id}`), [id]);
  const [invite, setInvite] = useState<Invite>();
  const [notice, setNotice] = useState<string>();
  useTitle(data ? `${data.person.name} – Server` : "Server");

  const sheet = params.has("password") ? "password" : params.has("delete") ? "delete" : undefined;
  const openSheet = (name?: "password" | "delete") => setParams(name ? { [name]: "1" } : {}, { replace: !name });

  if (error) return <LoadError message={error} retry={reload} />;
  if (!data) return <Loading />;
  const { person, can } = data;

  async function newCode() {
    try {
      setInvite(await post<Invite>(`web/admin/people/${id}/invite`));
      reload();
    } catch (failure) {
      toast(errorMessage(failure), "error");
    }
  }

  async function setStatus(on: boolean) {
    const change = () => post(`web/admin/people/${id}/status`, { status: on ? "on" : "off" });
    if (on) {
      try { await change(); } catch (failure) { toast(errorMessage(failure), "error"); return; }
    } else if (!await confirm({
      title: `Turn off ${person.name}'s account?`,
      message: "Every device is signed out right away and they can't sign in. Their files, shares and links stay, and you can turn it back on any time.",
      confirmTitle: "Turn Off",
      destructive: true,
      action: change,
    })) return;
    setNotice(on ? `${person.name}'s account is on again. They can sign in.`
      : `${person.name}'s account is off. Their devices are signed out and their files are kept.`);
    reload();
  }

  async function signOut(device?: { id: string; name: string }) {
    const done = await confirm(device
      ? { title: `Sign out ${device.name}?`, message: `${person.name} will need to sign in again on it.`, confirmTitle: "Sign Out",
          action: () => del(`web/admin/people/${id}/devices/${device.id}`) }
      : { title: `Sign out ${person.name} everywhere?`, message: "Every app and browser they use is signed out at once.",
          confirmTitle: "Sign Out Everywhere", destructive: true, action: () => del(`web/admin/people/${id}/devices`) });
    if (!done) return;
    setNotice(device ? "That device is signed out." : "Every device is signed out.");
    reload();
  }

  return (
    <>
      <nav className="crumbs" aria-label="Breadcrumb">
        <Link to="/server">People</Link><Icon name="chevron" /><span>{person.name}</span>
      </nav>
      <header className="person-head">
        <span className={`avatar-xl ${person.status}`}>{person.initials}</span>
        <div className="person-id">
          <h1>{person.name}{person.isMe && <> <span className="you">You</span></>}</h1>
          <p className="lede">@{person.username}{person.email && <> · {person.email}</>}</p>
          <p className="badges">
            <span className={`badge role-${person.role}`}>{person.roleLabel}</span>
            {person.statusLabel && <span className={`badge status-${person.status}`}>{person.statusLabel}</span>}
            <span className="muted small">Joined {data.joined}</span>
          </p>
        </div>
        <div className="grow" />
        <div className="head-actions">
          {can.newCode && (
            <button type="button" onClick={() => void newCode()}>
              <Icon name="link" />{person.status === "invited" ? "New Invite Link" : "Send Sign-In Link"}
            </button>
          )}
          {can.setPassword && <button type="button" onClick={() => openSheet("password")}><Icon name="key" />Set Password</button>}
        </div>
      </header>
      {notice && <p className="notice success" role="status"><Icon name="check" />{notice}</p>}
      {data.inviteExpires && (
        <p className="notice warn-note"><Icon name="clock" />{person.name} hasn't joined yet. Their invite works until {data.inviteExpires}.</p>
      )}

      <div className="stats compact">
        <div className="stat">
          <div className="small muted">Storage</div><div className="value">{data.storage.used}</div>
          <div className="small muted">{data.storage.percent !== undefined ? `${data.storage.percent}% of ${data.storage.limit}` : data.storage.limit}</div>
          {data.storage.percent !== undefined && (
            <div className={`quota-bar wide ${data.storage.level}`}><span style={{ width: `${data.storage.percent}%` }} /></div>
          )}
        </div>
        <div className="stat"><div className="small muted">Devices</div><div className="value">{person.devices}</div><div className="small muted">Apps signed in</div></div>
        <div className="stat"><div className="small muted">Last active</div><div className="value small-value">{person.lastActive}</div><div className="small muted">Any device or browser</div></div>
      </div>

      <div className="detail-layout">
        <div className="detail-main">
          <ProfileForm key={JSON.stringify(data.form)} page={data} id={id}
            onSaved={(page) => { setData(page); setNotice("Changes saved."); }} />

          <section className="panel" id="devices">
            <div className="panel-head">
              <h2>Devices and sessions</h2>
              {data.devices.length > 1 && can.edit && !can.isMe && (
                <button type="button" className="small danger" onClick={() => void signOut()}>Sign Out Everywhere</button>
              )}
            </div>
            {data.devices.length === 0 ? <p className="muted">Not signed in anywhere.</p> : (
              <ul className="device-list">
                {data.devices.map((device) => (
                  <li key={device.id}>
                    <span className="device-icon"><Icon name={device.icon} /></span>
                    <div><strong>{device.name}</strong><small>{device.kind} · Last seen {device.lastSeen} · Added {device.added}</small></div>
                    {can.edit && <button type="button" className="small" onClick={() => void signOut(device)}>Sign Out</button>}
                  </li>
                ))}
              </ul>
            )}
          </section>

          <section className="panel">
            <h2>Recent activity</h2>
            {data.activity.length === 0 ? <p className="muted">Nothing yet.</p> : (
              <ul className="activity">
                {data.activity.map((event, index) => (
                  <li key={index}><span className="dot" /><div><strong>{event.what}</strong><small>{event.when}{event.detail && <> · {event.detail}</>}</small></div></li>
                ))}
              </ul>
            )}
          </section>
        </div>

        <aside className="detail-side">
          <section className="panel">
            <h2>Sign-in methods</h2>
            <ul className="methods">
              {data.methods.map((method) => (
                <li key={method.name} className={method.on ? "on" : undefined}>
                  <span className="state" /><div><strong>{method.name}</strong><small>{method.detail}</small></div>
                </li>
              ))}
            </ul>
          </section>
          {can.turnOff && (
            <section className="panel danger-zone">
              <h2>Account</h2>
              {person.status === "disabled" ? (
                <>
                  <p className="small muted">{person.name} can't sign in or sync. Their files are kept.</p>
                  <button type="button" className="full" onClick={() => void setStatus(true)}><Icon name="power" />Turn Account On</button>
                </>
              ) : (
                <>
                  <p className="small muted">Turning off signs out every device at once and blocks sign-in. Files, shares and links stay.</p>
                  <button type="button" className="full" onClick={() => void setStatus(false)}><Icon name="power" />Turn Account Off</button>
                </>
              )}
              {can.delete && (
                <button type="button" className="button danger full" onClick={() => openSheet("delete")}><Icon name="trash" />Delete Account…</button>
              )}
            </section>
          )}
        </aside>
      </div>

      {invite && <InviteModal invite={invite} onClose={() => setInvite(undefined)} />}
      {sheet === "password" && can.setPassword && (
        <PasswordModal page={data} id={id} onClose={() => openSheet()}
          onDone={() => { setNotice(`${person.name}'s password is set. Let them know the new one.`); reload(); }} />
      )}
      {sheet === "delete" && can.delete && (
        <DeleteModal page={data} id={id} onClose={() => openSheet()}
          onDeleted={() => navigate(`/server?deleted=${encodeURIComponent(person.name)}`, { replace: true })} />
      )}
    </>
  );
}

function ProfileForm({ page, id, onSaved }: { page: PersonPage; id: string; onSaved: (page: PersonPage) => void }) {
  const { can } = page;
  const [form, setForm] = useState(page.form);
  const [error, setError] = useState<string>();
  const [invalid, setInvalid] = useState<string>();
  const [busy, setBusy] = useState(false);
  const set = (change: Partial<PersonPage["form"]>) => { setForm((current) => ({ ...current, ...change })); setInvalid(undefined); };

  async function save(event: FormEvent) {
    event.preventDefault();
    const fail = (field: string, message: string) => { setInvalid(field); setError(message); };
    if (!form.displayName.trim()) return fail("displayName", "Enter their name.");
    if (form.email.trim() && !looksLikeEmail(form.email.trim())) return fail("email", "That email address doesn't look right.");
    const quota = quotaProblem(form.quota);
    if (quota) return fail("quotaGB", quota);
    setBusy(true);
    setError(undefined);
    try {
      onSaved(await patch<PersonPage>(`web/admin/people/${id}`, {
        displayName: form.displayName, email: form.email, role: form.role,
        quotaMode: form.quota.mode, quotaGB: form.quota.gb, canSharePublic: form.canSharePublic,
      }));
    } catch (failure) {
      setError(errorMessage(failure));
    } finally {
      setBusy(false);
    }
  }

  return (
    <form className="sheet" onSubmit={save} noValidate>
      {error && <p className="error" role="alert">{error}</p>}
      <fieldset disabled={!can.edit || busy}>
        <section className="form-section">
          <header><h2>Profile</h2></header>
          <div className="fields">
            <div className="pair">
              <label className="field">Full name
                <input type="text" value={form.displayName} maxLength={80} required aria-invalid={invalid === "displayName" || undefined}
                  onChange={(event) => set({ displayName: event.target.value })} />
              </label>
              <label className="field">Username<input type="text" value={page.person.username} disabled /></label>
            </div>
            <label className="field"><span className="label-row">Email <span className="optional">Optional</span></span>
              <input type="email" value={form.email} aria-invalid={invalid === "email" || undefined} onChange={(event) => set({ email: event.target.value })} />
            </label>
          </div>
        </section>
        {can.changeRole && (
          <section className="form-section">
            <header><h2>Role</h2></header>
            <div className="choice-grid">
              <label className="option">
                <input type="radio" name="role" value="member" checked={form.role !== "admin"} onChange={() => set({ role: "member" })} />
                <span><strong>Member</strong><small>Their own files and shared folders.</small></span>
              </label>
              <label className="option">
                <input type="radio" name="role" value="admin" checked={form.role === "admin"} onChange={() => set({ role: "admin" })} />
                <span><strong>Admin</strong><small>Also manages people, storage and settings.</small></span>
              </label>
            </div>
          </section>
        )}
        <section className="form-section">
          <header><h2>Storage limit</h2></header>
          <QuotaFields quota={form.quota} onChange={(quota) => set({ quota })} invalid={invalid === "quotaGB"} />
        </section>
        <section className="form-section">
          <header><h2>Sharing</h2></header>
          <label className="toggle-row">
            <span><strong>Public share links</strong><small>{page.linksEnabled
              ? "Links anyone can open. Turning this off doesn't revoke links they already made."
              : "Share links are off for the whole server right now."}</small></span>
            <input type="checkbox" role="switch" checked={form.canSharePublic} onChange={(event) => set({ canSharePublic: event.target.checked })} />
          </label>
        </section>
      </fieldset>
      {can.edit ? (
        <div className="form-actions">
          <Link className="button" to="/server">Cancel</Link>
          <button className="primary" type="submit" disabled={busy}>Save Changes</button>
        </div>
      ) : <p className="small muted">Only the owner can change the owner's account.</p>}
    </form>
  );
}

function PasswordModal({ page, id, onClose, onDone }: { page: PersonPage; id: string; onClose: () => void; onDone: () => void }) {
  const [password, setPassword] = useState("");
  const [confirmation, setConfirmation] = useState("");
  const [signOut, setSignOut] = useState(true);
  const devices = page.devices.length;
  return (
    <Modal title="Set Password" wide confirmTitle="Set Password" onClose={onClose}
      message={`A new password for ${page.person.name} (${page.person.username}). Tell them what it is; they can change it later.`}
      onConfirm={async () => {
        if (password.length < 10) throw new Error("Use at least 10 characters for the password.");
        if (password !== confirmation) throw new Error("The two passwords don't match.");
        await post(`web/admin/people/${id}/password`, { password, confirm: confirmation, signOutDevices: signOut });
        onDone();
      }}>
      <PasswordPair password={password} confirm={confirmation} autoFocus labels={["New password", "Confirm password"]}
        onChange={(next, again) => { setPassword(next); setConfirmation(again); }} />
      <label className="check-row space-above">
        <input type="checkbox" checked={signOut} onChange={(event) => setSignOut(event.target.checked)} />
        Sign out their {devices === 1 ? "device" : `${devices} devices`}
      </label>
      <p className="hint">They'll sign in again with the new password. Leave this on if someone else might know the old one. Two-factor and connected Google or Apple accounts don't change.</p>
    </Modal>
  );
}

function DeleteModal({ page, id, onClose, onDeleted }: { page: PersonPage; id: string; onClose: () => void; onDeleted: () => void }) {
  const [typed, setTyped] = useState("");
  const { person } = page;
  const deletion = page.deletion;
  const matches = typed.trim().toLowerCase() === person.username;
  return (
    <Modal title={`Delete ${person.name}'s account?`} wide confirmTitle="Delete Account" destructive
      onClose={onClose}
      message="They're signed out everywhere and can't sign in again. To keep the account but block it, turn it off instead."
      onConfirm={async () => {
        if (!matches) throw new Error(`Type ${person.username} to confirm.`);
        await post(`web/admin/people/${id}/delete`, { confirmUsername: typed });
        onDeleted();
        return false; // Closing would lead back to the page of someone who's gone.
      }}>
      {deletion && (
        <ul className="consequences">
          <li><Icon name="drive" /><div><strong>{deletion.files} of files</strong><small>Kept in the admin trash for {deletion.trashDays} days, then removed for good.</small></div></li>
          <li><Icon name="people" /><div><strong>{deletion.sharedFolders === 1 ? "1 shared folder" : `${deletion.sharedFolders} shared folders`}</strong><small>Folders they own disappear for everyone they shared with.</small></div></li>
          <li><Icon name="link" /><div><strong>{deletion.links === 1 ? "1 active share link" : `${deletion.links} active share links`}</strong><small>Stop working right away.</small></div></li>
        </ul>
      )}
      <label className="field"><span>Type <strong>{person.username}</strong> to confirm</span>
        <input type="text" value={typed} onChange={(event) => setTyped(event.target.value)} autoComplete="off" autoCapitalize="none" spellCheck={false} autoFocus />
      </label>
    </Modal>
  );
}
