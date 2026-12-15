import type { FormEvent } from "react";
import { Link } from "react-router";
import { Icon } from "../../components/Icon";
import { CopyButton } from "./CopyButton";
import { fields, type StepProps } from "./types";

/// The owner's account, with two-factor from the start. The key shown here goes back with
/// the form; a refused code keeps the same key, so the authenticator app still matches.
export function OwnerAccount({ page, save, busy }: StepProps) {
  const owner = page.owner!;
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (owner.ownerExists) {
      void save({});
      return;
    }
    const f = fields(event);
    void save({
      displayName: f.displayName, username: f.username, email: f.email, password: f.password,
      code: f.code, totpSecret: owner.totpSecret,
    });
  }
  return (
    <form className="setup-form" onSubmit={submit}>
      {owner.ownerExists ? (
        <p>The owner account is created. Continue to remote access.</p>
      ) : (
        <>
          <label className="field">Full name<input type="text" name="displayName" autoComplete="name" required /></label>
          <label className="field">Username<input type="text" name="username" autoComplete="username" autoCapitalize="none" required /></label>
          <label className="field">Email<input name="email" type="email" autoComplete="email" placeholder="Optional" /></label>
          <label className="field">Password<input name="password" type="password" autoComplete="new-password" minLength={10} required /></label>
          <section className="totp">
            <h2>Two-factor sign-in</h2>
            <p className="hint">Scan the code with an authenticator app, like Apple Passwords, 1Password or Google Authenticator.</p>
            <div className="totp-body">
              {owner.totpQR && <img className="qr" src={owner.totpQR} width={168} height={168} alt="QR code for your authenticator app" />}
              <div className="totp-key">
                <span className="label">Can't scan it? Enter this key instead.</span>
                <div className="fix"><code className="key">{owner.totpKey}</code><CopyButton className="small" text={owner.totpSecret ?? ""}><Icon name="copy" />Copy</CopyButton></div>
                <a className="link" href={owner.totpURL}>Open in an authenticator on this device</a>
              </div>
            </div>
            <label className="field">6-digit code from the app<input type="text" name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9 ]{6,7}" required /></label>
          </section>
        </>
      )}
      <div className="setup-actions"><Link className="button" to="/setup/home-network">Back</Link><button className="primary" type="submit" disabled={busy}>{owner.ownerExists ? "Continue" : "Create account"}</button></div>
    </form>
  );
}
