import { type FormEvent, useEffect, useState } from "react";
import { useSearchParams } from "react-router";
import { LoadError, Loading } from "../../components/Status";
import { del, errorMessage, get, put } from "../../lib/api";
import { addPasskey, isQuiet, passkeysAvailable, removePasskey } from "../../lib/passkeys";
import { useUser } from "../../lib/session";
import { currentTheme, setTheme, type Theme } from "../../lib/theme";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { AppleLogo, GoogleLogo } from "../auth/ProviderLogos";

/// `GET /api/v1/web/account` (AccountAPI.swift).
interface AccountData {
  identities: { id: string; provider: string; email: string; connected: string; lastUsed: string }[];
  canConnectApple: boolean;
  canConnectGoogle: boolean;
  setUpHint: boolean;
  passkeys: { id: string; name: string; address: string; added: string; lastUsed: string }[];
  passkeysAvailable: boolean;
  shortLinks: { value: string; title: string; example: string; selected: boolean }[];
  linkExpiry: { value: number; title: string; selected: boolean; disabled: boolean }[];
  linkExpiryLimit: number;
}

const providerNames: Record<string, string> = { google: "Google", apple: "Apple" };

/// What the address says happened before this page opened: a provider connected (from its
/// callback), a passkey added, or something that went wrong.
function noticeFrom(params: URLSearchParams): string | undefined {
  const connected = providerNames[params.get("connected") ?? ""];
  if (connected) return `${connected} is connected. You can use it to sign in from now on.`;
  if (params.has("saved")) return "Saved. Your links use it from now on, old ones included.";
  if (params.has("expirySaved")) return "Saved. New public links use it; links you've already made keep their dates.";
  if (params.get("passkey") === "added") return "Passkey added. Use it to sign in at this address, with no authenticator code.";
  if (params.get("passkey") === "removed") return "Passkey removed.";
  return undefined;
}

/// Settings › Account: sign-in methods, passkeys, appearance and links.
export function Account() {
  useTitle("Account");
  const user = useUser();
  const [params] = useSearchParams();
  const [notice, setNotice] = useState(noticeFrom(params));
  const [error, setError] = useState(params.get("error") ?? undefined);
  const account = useLoad(() => get<AccountData>("web/account"), []);

  /// Runs a change, then shows `done` and loads the page again; or shows why it failed.
  async function change(action: () => Promise<unknown>, done?: string) {
    setError(undefined);
    setNotice(undefined);
    try {
      await action();
      setNotice(done);
      account.reload();
    } catch (failed) {
      if (!isQuiet(failed)) setError(errorMessage(failed));
    }
  }

  return (
    <>
      <div className="page-head">
        <div className="identity">
          <span className="avatar large">{user.initials}</span>
          <div><h1>{user.displayName}</h1><p className="lede">{user.username}</p></div>
        </div>
      </div>
      {notice && <p className="notice">{notice}</p>}
      {error && <p className="error">{error}</p>}
      {account.data ? <Sections data={account.data} change={change} />
        : account.error ? <LoadError message={account.error} retry={account.reload} /> : <Loading />}
    </>
  );
}

type Change = (action: () => Promise<unknown>, done?: string) => Promise<void>;

function Sections({ data, change }: { data: AccountData; change: Change }) {
  return (
    <>
      <SignInMethods data={data} change={change} />
      <Passkeys data={data} change={change} />
      <Appearance />
      <LinkExpiry data={data} change={change} />
      {data.shortLinks.length > 0 && <ShortLinks data={data} change={change} />}
    </>
  );
}

function SignInMethods({ data, change }: { data: AccountData; change: Change }) {
  return (
    <section className="panel">
      <h2>Sign-in methods</h2>
      <p className="muted small space-below">Your password always works. Connect Google or Apple to sign in with them too, here and in the Attic apps.</p>
      <table className="list">
        <thead><tr><th>Method</th><th>Email</th><th className="hide-narrow">Connected</th><th className="hide-narrow">Last used</th><th /></tr></thead>
        <tbody>
          <tr><td>Password</td><td className="muted">—</td><td className="hide-narrow muted">—</td><td className="hide-narrow muted">—</td><td /></tr>
          {data.identities.map((identity) => (
            <tr key={identity.id}>
              <td>{identity.provider}</td>
              <td>{identity.email}</td>
              <td className="hide-narrow">{identity.connected}</td>
              <td className="hide-narrow">{identity.lastUsed}</td>
              <td className="actions">
                <button className="danger" type="button" onClick={() => void change(() => del(`me/identities/${identity.id}`))}>Remove</button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {(data.canConnectApple || data.canConnectGoogle) && (
        <div className="providers inline space-above">
          {data.canConnectApple && <a className="button provider apple" href="/auth/apple/start?intent=link"><AppleLogo />Connect Apple</a>}
          {data.canConnectGoogle && <a className="button provider google" href="/auth/google/start?intent=link"><GoogleLogo />Connect Google</a>}
        </div>
      )}
      {data.setUpHint && (
        <p className="muted small space-above">
          Google and Apple sign-in on the web aren't set up on this server. An admin can turn them on in Server › Sign-in. Sign in
          with Apple still works in the Attic apps.
        </p>
      )}
    </section>
  );
}

function Passkeys({ data, change }: { data: AccountData; change: Change }) {
  const [busy, setBusy] = useState(false);
  const browserCan = passkeysAvailable();
  async function add() {
    setBusy(true);
    await change(addPasskey, "Passkey added. Use it to sign in at this address, with no authenticator code.");
    setBusy(false);
  }
  return (
    <section className="panel">
      <h2>Passkeys</h2>
      <p className="muted small space-below">
        Sign in with Face ID, Touch ID or your device's PIN instead of your password. A passkey also stands in for the authenticator
        code. Each one works at the address you add it on.
      </p>
      {data.passkeys.length > 0 && (
        <table className="list">
          <thead><tr><th>Added from</th><th>Address</th><th className="hide-narrow">Added</th><th className="hide-narrow">Last used</th><th /></tr></thead>
          <tbody>
            {data.passkeys.map((passkey) => (
              <tr key={passkey.id}>
                <td>{passkey.name}</td>
                <td>{passkey.address}</td>
                <td className="hide-narrow">{passkey.added}</td>
                <td className="hide-narrow">{passkey.lastUsed}</td>
                <td className="actions">
                  <button className="danger" type="button" onClick={() => void change(() => removePasskey(passkey.id), "Passkey removed.")}>Remove</button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {!data.passkeysAvailable ? (
        <p className="muted small space-above">
          Passkeys need a secure address with a name. Open Attic at its https address, such as your remote access address, to add one.
        </p>
      ) : browserCan ? (
        <div className="space-above"><button className="primary" type="button" disabled={busy} onClick={() => void add()}>Add a Passkey</button></div>
      ) : (
        <p className="muted small space-above">This browser can't make passkeys.</p>
      )}
    </section>
  );
}

const themeChoices: { theme: Theme; title: string }[] = [
  { theme: "auto", title: "Match System" }, { theme: "light", title: "Light" }, { theme: "dark", title: "Dark" },
];

function Appearance() {
  const [theme, setCurrent] = useState(currentTheme());
  useEffect(() => {
    const update = () => setCurrent(currentTheme());
    window.addEventListener("attic-theme", update);
    return () => window.removeEventListener("attic-theme", update);
  }, []);
  return (
    <section className="panel">
      <h2>Appearance</h2>
      <p className="muted small space-below">Choose how Attic looks in this browser.</p>
      <div className="segmented appearance-choice" role="group" aria-label="Appearance">
        {themeChoices.map((choice) => (
          <button key={choice.theme} type="button" aria-pressed={theme === choice.theme} onClick={() => setTheme(choice.theme)}>{choice.title}</button>
        ))}
      </div>
    </section>
  );
}

function LinkExpiry({ data, change }: { data: AccountData; change: Change }) {
  const [days, setDays] = useState(data.linkExpiry.find((option) => option.selected)?.value ?? 30);
  function save(event: FormEvent) {
    event.preventDefault();
    void change(() => put("me/link-preferences", { publicLinkExpiryDays: days }),
      "Saved. New public links use it; links you've already made keep their dates.");
  }
  return (
    <section className="panel">
      <h2>Links</h2>
      <form onSubmit={save}>
        <label className="field">Public links expire
          <select name="days" value={days} onChange={(event) => setDays(Number(event.target.value))}>
            {data.linkExpiry.map((option) => (
              <option key={option.value} value={option.value} disabled={option.disabled}>{option.title}</option>
            ))}
          </select>
        </label>
        <p className="hint">
          Applies to new links you copy, here and in the Attic apps. Links you've already made keep their dates.
          {data.linkExpiryLimit > 0 && ` This server allows links up to ${data.linkExpiryLimit} days.`}
        </p>
        <button className="primary" type="submit">Save</button>
      </form>
    </section>
  );
}

function ShortLinks({ data, change }: { data: AccountData; change: Change }) {
  const [choice, setChoice] = useState(data.shortLinks.find((option) => option.selected)?.value ?? "");
  function save(event: FormEvent) {
    event.preventDefault();
    void change(() => put("web/account/short-link", { choice }), "Saved. Your links use it from now on, old ones included.");
  }
  return (
    <section className="panel">
      <h2>Short links</h2>
      <p className="muted small">
        Pick the address your share links use when you copy them. Changing it changes your existing links too; links already sent keep working.
      </p>
      <form onSubmit={save}>
        <div className="short-choices">
          {data.shortLinks.map((option) => (
            <label key={option.value}>
              <input type="radio" name="choice" value={option.value} checked={choice === option.value} onChange={() => setChoice(option.value)} />
              <span>{option.title}<span className="muted"><code>{option.example}</code></span></span>
            </label>
          ))}
        </div>
        <button className="primary" type="submit">Save</button>
      </form>
    </section>
  );
}
