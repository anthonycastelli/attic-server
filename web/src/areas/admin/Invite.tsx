import { Link } from "react-router";
import { Icon } from "../../components/Icon";
import { Modal } from "../../components/Modal";
import { CopyButton } from "./parts";
import type { Invite } from "./types";

/// An invite or sign-in link, with its QR code and ways to pass it on. The code exists only
/// here: closing the sheet loses it (a new one can be made from the person's page).
export function InviteCard({ invite }: { invite: Invite }) {
  const share = typeof navigator.share === "function";
  return (
    <>
      <div className="invite-hero">
        <span className="success-mark"><Icon name="check" /></span>
        {invite.isNew ? (
          <>
            <h2>{invite.personName} is added</h2>
            <p className="lede">Send {invite.firstName} this invite. They open it in any browser, pick a password and they're in. No app needed.</p>
          </>
        ) : invite.isReset ? (
          <>
            <h2>New sign-in link for {invite.firstName}</h2>
            <p className="lede">They open it, choose a new password and they're signed in. Their files don't change. Any older link stops working.</p>
          </>
        ) : (
          <>
            <h2>New invite for {invite.firstName}</h2>
            <p className="lede">Any earlier invite link for {invite.firstName} stops working. Send them this one instead.</p>
          </>
        )}
      </div>

      <div className="invite-card">
        <div className="invite-qr">
          {invite.qr && <img className="qr" src={invite.qr} alt="QR code for the invite link" width={184} height={184} />}
          <small>Scan with a phone camera</small>
        </div>
        <div className="invite-body">
          <div className="invite-person">
            <span className="avatar-sm">{invite.initials}</span>
            <div><strong>{invite.personName}</strong><small>@{invite.username}{invite.email && <> · {invite.email}</>}</small></div>
          </div>
          <label className="field">Invite link
            <span className="copy-field">
              <input type="text" value={invite.joinURL} readOnly onFocus={(event) => event.target.select()} />
              <CopyButton className="primary" text={invite.joinURL}><Icon name="copy" />Copy Link</CopyButton>
            </span>
          </label>
          <div className="invite-meta">
            <span><Icon name="clock" />Works once, until {invite.expires}</span>
            <span><Icon name="key" />Code <code className="code-chip">{invite.code}</code> <CopyButton className="small ghost" text={invite.code}>Copy</CopyButton></span>
          </div>
          <div className="invite-actions">
            {invite.mailto && <a className="button" href={invite.mailto}><Icon name="mail" />Email {invite.firstName}</a>}
            <CopyButton className="button" text={invite.message}><Icon name="copy" />Copy as Message</CopyButton>
            {share && (
              <button type="button" className="button"
                onClick={() => navigator.share({ title: invite.serverName, text: invite.message }).catch(() => {})}>
                <Icon name="share" />Share…
              </button>
            )}
          </div>
        </div>
      </div>

      <section className="invite-help">
        <h3>What {invite.firstName} sees</h3>
        <ol className="steps">
          <li><strong>Opens the link</strong><span>On a phone, tablet or computer. Any browser works.</span></li>
          <li><strong>Checks their name and email</strong><span>And picks a password of at least 10 characters.</span></li>
          <li><strong>Lands in their Attic</strong><span>Signed in on the web. They can add the Mac or iPhone app any time, and the link opens there too if they have it.</span></li>
        </ol>
        <p className="small muted">This is the only place the code is shown. If you lose it, make a new one from {invite.firstName}'s page.</p>
      </section>
    </>
  );
}

/// The invite in a sheet of its own, from a person's page.
export function InviteModal({ invite, onClose }: { invite: Invite; onClose: () => void }) {
  return (
    <Modal title={invite.isReset ? "Sign-in link" : "Invite"} className="app-dialog invite-dialog" confirmTitle="Done" cancelTitle={null}
      onConfirm={() => undefined} onClose={onClose}>
      <InviteCard invite={invite} />
      {invite.isNew && <p className="small"><Link to={`/server/people/${invite.personID}`} onClick={onClose}>View {invite.firstName}'s account</Link></p>}
    </Modal>
  );
}
