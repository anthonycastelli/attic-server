import { useState } from "react";
import { Link } from "react-router";
import { Icon } from "../../components/Icon";
import { Modal } from "../../components/Modal";
import { post } from "../../lib/api";
import { initials } from "../../lib/format";
import { InviteCard } from "./Invite";
import { PasswordPair } from "./parts";
import type { Invite, PeoplePage, QuotaChoice } from "./types";

const usernamePattern = /^[a-z0-9][a-z0-9._-]{1,31}$/;

/// A username suggested from a full name, "Zoë Smith" → "zoe.smith".
export function slugify(name: string): string {
  return name.normalize("NFKD").replace(/[̀-ͯ]/g, "").toLowerCase()
    .replace(/[^a-z0-9._-]+/g, ".").replace(/^[._-]+|[._-]+$/g, "").replace(/\.{2,}/g, ".").slice(0, 32);
}

export function looksLikeEmail(text: string): boolean {
  const parts = text.split("@");
  return parts.length === 2 && parts[0] !== "" && parts[1].includes(".") && !parts[1].startsWith(".") && !parts[1].endsWith(".")
    && !text.includes(" ") && text.length <= 254;
}

/// The storage choice: the server's default, a limit of their own, or none.
export function QuotaFields({ quota, onChange, invalid, explain }: {
  quota: QuotaChoice;
  onChange: (quota: QuotaChoice) => void;
  invalid?: boolean;
  explain?: boolean;
}) {
  const option = (mode: QuotaChoice["mode"]) => (
    <input type="radio" name="quotaMode" value={mode} checked={quota.mode === mode} onChange={() => onChange({ ...quota, mode })} />
  );
  return (
    <div className="choice">
      <label className="option">{option("default")}<span><strong>Server default</strong> {quota.defaultLabel && <em>{quota.defaultLabel}</em>}
        {explain && <small>The limit everyone gets unless you choose otherwise.</small>}</span></label>
      <div className="choice">
        <label className="option">{option("custom")}<span><strong>A different limit</strong>
          {explain && <small>More or less room for this person.</small>}</span></label>
        <div className="choice-fields">
          <label className="field inline-unit">Limit
            <span className="suffixed">
              <input type="number" value={quota.gb} min="0.1" step="any" inputMode="decimal" aria-invalid={invalid || undefined}
                onChange={(event) => onChange({ ...quota, gb: event.target.value })} />
              <span>GB</span>
            </span>
          </label>
        </div>
      </div>
      <label className="option">{option("none")}<span><strong>No limit</strong>
        {explain && <small>They can fill the disk, up to the space Attic keeps free.</small>}</span></label>
    </div>
  );
}

export function quotaProblem(quota: QuotaChoice): string | undefined {
  if (quota.mode !== "custom") return undefined;
  const value = Number(quota.gb.trim().replace(",", "."));
  return value > 0 && value < 1_000_000 ? undefined : "Enter a storage limit in GB, like 50 or 0.5.";
}

/// Add Person, over the People list. After an invite is made the same sheet shows it, with
/// its link and QR code, so the admin never leaves the list.
export function NewPersonModal({ page, onClose, onCreated }: {
  page: PeoplePage;
  onClose: () => void;
  /// Called once someone is added, so the list can load again.
  onCreated: () => void;
}) {
  const blank = {
    displayName: "", username: "", email: "", role: "member", quota: page.defaultQuota,
    canSharePublic: true, access: "invite", password: "", confirm: "",
  };
  const [form, setForm] = useState(blank);
  const [usernameTouched, setUsernameTouched] = useState(false);
  const [invalid, setInvalid] = useState<string>();
  const [invite, setInvite] = useState<Invite>();
  const [createdID, setCreatedID] = useState<string>();
  const set = (change: Partial<typeof blank>) => { setForm((current) => ({ ...current, ...change })); setInvalid(undefined); };

  if (invite) {
    return (
      <Modal title={`Invite for ${invite.personName}`} className="app-dialog invite-dialog" confirmTitle="Done" cancelTitle={null}
        onConfirm={() => undefined} onClose={onClose}>
        <InviteCard invite={invite} />
        <div className="form-actions plain">
          <Link className="button" to={`/server/people/${invite.personID}`} onClick={onClose}>View {invite.firstName}'s Account</Link>
          <button type="button" className="button" onClick={() => { setInvite(undefined); setForm(blank); setUsernameTouched(false); }}>
            <Icon name="plus" />Add Another
          </button>
        </div>
      </Modal>
    );
  }
  if (createdID) {
    return (
      <Modal title={`${form.displayName} is set up`} confirmTitle="Done" cancelTitle={null} onConfirm={() => undefined} onClose={onClose}
        message={`They can sign in now as ${form.username} with the password you chose.`}>
        <p><Link to={`/server/people/${createdID}`} onClick={onClose}>View their account</Link></p>
      </Modal>
    );
  }

  const name = form.displayName.trim();
  const username = form.username.trim();
  const badUsername = username !== "" && !usernamePattern.test(username);
  const quotaLabel = form.quota.mode === "none" ? "No limit"
    : form.quota.mode === "custom" ? (form.quota.gb ? `${form.quota.gb} GB` : "—")
      : form.quota.defaultLabel ?? "Server default";
  const withPassword = form.access === "password";

  function check(): [string, string] | undefined {
    if (!name) return ["displayName", "Enter their name."];
    if (!usernamePattern.test(username)) {
      return ["username", "Usernames use 2 to 32 lowercase letters, digits, dots, dashes or underscores, and start with a letter or digit."];
    }
    if (form.email.trim() && !looksLikeEmail(form.email.trim())) return ["email", "That email address doesn't look right."];
    const quota = quotaProblem(form.quota);
    if (quota) return ["quotaGB", quota];
    if (withPassword) {
      if (form.password.length < 10) return ["password", "Use at least 10 characters for the password."];
      if (form.password !== form.confirm) return ["confirm", "The two passwords don't match."];
    }
    return undefined;
  }

  async function submit() {
    const problem = check();
    if (problem) {
      setInvalid(problem[0]);
      throw new Error(problem[1]);
    }
    try {
      const created = await post<{ id: string; invite?: Invite }>("web/admin/people", {
        displayName: name, username, email: form.email.trim(), role: form.role, quotaMode: form.quota.mode, quotaGB: form.quota.gb,
        canSharePublic: form.canSharePublic, access: form.access,
        ...(withPassword ? { password: form.password, confirm: form.confirm } : {}),
      });
      onCreated();
      if (created.invite) setInvite(created.invite);
      else setCreatedID(created.id);
      return false;
    } catch (failure) {
      if (failure instanceof Error && failure.message.includes("is taken")) setInvalid("username");
      throw failure;
    }
  }

  return (
    <Modal title="Add a Person" className="app-dialog person-dialog" confirmTitle={withPassword ? "Add Person" : "Add and Make Invite"}
      message={`They get their own private space on ${page.serverName}, with its own storage limit.`}
      onConfirm={submit} onClose={onClose}>
      <div className="form-layout">
        <div className="sheet">
          <section className="form-section">
            <header><h2>Who they are</h2><p>Their name shows across Attic. The username is how they sign in, and names their folder on disk.</p></header>
            <div className="fields">
              <label className="field">Full name
                <input type="text" value={form.displayName} placeholder="Sam Rivera" autoComplete="off" maxLength={80} required autoFocus
                  aria-invalid={invalid === "displayName" || undefined}
                  onChange={(event) => set({ displayName: event.target.value, ...(usernameTouched ? {} : { username: slugify(event.target.value) }) })} />
              </label>
              <label className="field">Username
                <span className="prefixed"><span>@</span>
                  <input type="text" value={form.username} placeholder="sam" autoCapitalize="none" autoComplete="off" spellCheck={false}
                    maxLength={32} required aria-invalid={badUsername || invalid === "username" || undefined}
                    onChange={(event) => {
                      setUsernameTouched(event.target.value !== "");
                      set({ username: event.target.value.toLowerCase().replace(/\s+/g, ".") });
                    }} />
                </span>
              </label>
              <p className={`hint${badUsername ? " bad" : ""}`}>2 to 32 lowercase letters, digits, dots, dashes or underscores. It can't be changed later.</p>
              <label className="field"><span className="label-row">Email <span className="optional">Optional</span></span>
                <input type="email" value={form.email} placeholder="sam@example.com" autoComplete="off"
                  aria-invalid={invalid === "email" || undefined} onChange={(event) => set({ email: event.target.value })} />
              </label>
              <p className="hint">For your records, and so you can email them their invite.</p>
            </div>
          </section>

          <section className="form-section">
            <header><h2>Role</h2><p>What they can do on this server.</p></header>
            <div className="choice-grid">
              <label className="option">
                <input type="radio" name="role" value="member" checked={form.role !== "admin"} onChange={() => set({ role: "member" })} />
                <span><strong>Member</strong><small>Their own files, plus folders people share with them.</small></span>
              </label>
              <label className={`option${page.canMakeAdmins ? "" : " disabled"}`}>
                <input type="radio" name="role" value="admin" checked={form.role === "admin"} disabled={!page.canMakeAdmins}
                  onChange={() => set({ role: "admin" })} />
                <span><strong>Admin</strong><small>{page.canMakeAdmins
                  ? "Everything a member can, plus the Server pages: people, storage, links and settings."
                  : "Only the owner can make admins."}</small></span>
              </label>
            </div>
          </section>

          <section className="form-section">
            <header><h2>Storage</h2><p>Files, trash and older versions all count toward it.</p></header>
            <QuotaFields quota={form.quota} onChange={(quota) => set({ quota })} invalid={invalid === "quotaGB"} explain />
          </section>

          <section className="form-section">
            <header><h2>Sharing</h2><p>Sharing with other people on this server is always allowed.</p></header>
            <label className="toggle-row">
              <span><strong>Public share links</strong><small>{page.linksEnabled
                ? "Links anyone can open, with optional passwords and expiry."
                : "Share links are turned off for the whole server right now."}</small></span>
              <input type="checkbox" role="switch" checked={form.canSharePublic} onChange={(event) => set({ canSharePublic: event.target.checked })} />
            </label>
          </section>

          <section className="form-section">
            <header><h2>Getting in</h2><p>How they set up their account.</p></header>
            <div className="choice">
              <label className="option">
                <input type="radio" name="access" value="invite" checked={!withPassword} onChange={() => set({ access: "invite" })} />
                <span><strong>Send them an invite link</strong> <em>Recommended</em><small>They open it in any browser, check their details and pick their own password. Works once, for 14 days.</small></span>
              </label>
              <div className="choice">
                <label className="option">
                  <input type="radio" name="access" value="password" checked={withPassword} onChange={() => set({ access: "password" })} />
                  <span><strong>Set a password for them now</strong><small>They can sign in right away. Tell them the password; they can change it from Account.</small></span>
                </label>
                <div className="choice-fields">
                  {withPassword && (
                    <PasswordPair password={form.password} confirm={form.confirm} invalid={invalid}
                      onChange={(password, confirm) => set({ password, confirm })} />
                  )}
                </div>
              </div>
            </div>
          </section>
        </div>

        <aside className="summary-card" aria-label="Preview">
          <div className="summary-head">
            <span className="avatar-lg">{name ? initials(name) : "?"}</span>
            <div><strong>{name || "New person"}</strong><small>@{username || "username"}</small></div>
          </div>
          <dl>
            <div><dt>Role</dt><dd>{form.role === "admin" ? "Admin" : "Member"}</dd></div>
            <div><dt>Storage</dt><dd>{quotaLabel}</dd></div>
            <div><dt>Share links</dt><dd>{form.canSharePublic ? "Allowed" : "Off"}</dd></div>
            <div><dt>Folder</dt><dd><code>{username || "username"}</code></dd></div>
            <div><dt>Getting in</dt><dd>{withPassword ? "Password set now" : "Invite link"}</dd></div>
          </dl>
          <p className="small muted">Nothing is sent automatically. After you add them, you'll get a link and QR code to pass along.</p>
        </aside>
      </div>
    </Modal>
  );
}
