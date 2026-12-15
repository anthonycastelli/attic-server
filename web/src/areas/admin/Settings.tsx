import { type FormEvent, type ReactNode, useState } from "react";
import { LoadError, Loading } from "../../components/Status";
import { errorMessage, get, put } from "../../lib/api";
import { useLoad } from "../../lib/useLoad";
import { useTitle } from "../../lib/useTitle";
import { AdminNav, Outcome } from "./parts";
import type { SettingsPage, SettingsValues, SignInPage } from "./types";

/// Sends a settings form and keeps what came back; shows Saved or the problem.
function useSave<T>(save: () => Promise<T>, done: (result: T) => void) {
  const [saved, setSaved] = useState(false);
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setSaved(false);
    setError(undefined);
    try {
      done(await save());
      setSaved(true);
    } catch (failure) {
      setError(errorMessage(failure));
    } finally {
      setBusy(false);
    }
  }
  return { saved, error, busy, submit };
}

function Page({ title, lede, children }: { title: string; lede: ReactNode; children: ReactNode }) {
  return (
    <>
      <AdminNav />
      <h1>{title}</h1>
      <p className="lede">{lede}</p>
      {children}
    </>
  );
}

/// Server › Settings: the choices from setup.
export function Settings() {
  useTitle("Settings – Server");
  const { data, error, reload, setData } = useLoad(() => get<SettingsPage>("web/admin/settings"), []);
  const lede = "The choices from setup, to change any time. Network and Sign-in have their own pages.";
  return (
    <Page title="Settings" lede={lede}>
      {error ? <LoadError message={error} retry={reload} /> : data ? <SettingsForm page={data} onSaved={setData} /> : <Loading />}
    </Page>
  );
}

function SettingsForm({ page, onSaved }: { page: SettingsPage; onSaved: (page: SettingsPage) => void }) {
  const [values, setValues] = useState<SettingsValues>(page.values);
  const [moveOnDefault, setMoveOnDefault] = useState(true);
  const [smtpPassword, setSMTPPassword] = useState("");
  const [removeSMTPPassword, setRemoveSMTPPassword] = useState(false);
  const set = (change: Partial<SettingsValues>) => setValues((current) => ({ ...current, ...change }));
  const number = (key: keyof SettingsValues) => ({
    type: "number" as const,
    value: String(values[key]),
    onChange: (event: { target: { value: string } }) => set({ [key]: Number(event.target.value) } as Partial<SettingsValues>),
  });
  const { saved, error, busy, submit } = useSave(
    () => put<SettingsPage>("web/admin/settings", { ...values, moveOnDefault, smtpPassword, removeSMTPPassword }),
    (result) => {
      onSaved(result);
      setValues(result.values);
      setSMTPPassword("");
      setRemoveSMTPPassword(false);
    },
  );

  return (
    <>
      <Outcome saved={saved} error={error} />
      <form className="settings" onSubmit={submit}>
        <h2>General</h2>
        <label className="field">Server name<input type="text" value={values.name} maxLength={60} required onChange={(event) => set({ name: event.target.value })} /></label>
        <p className="hint">Shown in the apps and on share pages.</p>
        <label className="field">Time zone
          <select value={values.timeZone} onChange={(event) => set({ timeZone: event.target.value })}>
            {page.timeZones.map((zone) => <option key={zone}>{zone}</option>)}
          </select>
        </label>

        <h2>Storage</h2>
        <label className="field">Default storage per person
          <input type="text" value={values.quota} placeholder="No limit" autoCapitalize="off" spellCheck={false} onChange={(event) => set({ quota: event.target.value })} />
        </label>
        <p className="hint">Like 200 GB or 1 TB; a plain number is GB. Leave empty for no limit. New people get this; anyone can still have their own limit, set on their page in People.</p>
        {page.onDefault > 0 && (
          <label className="check-row">
            <input type="checkbox" checked={moveOnDefault} onChange={(event) => setMoveOnDefault(event.target.checked)} />
            {" "}If it changes, also move the {page.onDefault === 1 ? "person" : `${page.onDefault} people`} on the current default ({page.currentDefault}) to the new one
          </label>
        )}
        <label className="field">Versions kept per file<input min={0} max={100} {...number("versions")} /></label>
        <p className="hint">0 keeps no older versions.</p>
        <label className="field">Days in the trash<input min={1} max={365} {...number("trashDays")} /></label>

        <h2>Sharing</h2>
        <label className="option"><input type="checkbox" checked={values.links} onChange={(event) => set({ links: event.target.checked })} />
          <span><strong>Share links</strong><small>Anyone with a link can open what it points to.</small></span></label>
        <label className="field">Links expire after (days)<input min={1} {...number("linkDays")} /></label>
        <label className="field">Longest a link can last (days)<input min={0} max={3650} {...number("maxLinkDays")} /></label>
        <p className="hint">0 lets people make links that never expire.</p>
        <label className="option"><input type="checkbox" checked={values.mcp} onChange={(event) => set({ mcp: event.target.checked })} />
          <span><strong>AI assistants (MCP)</strong><small>People can connect Claude and other assistants to their own files. Each assistant asks for permission first and shows in their devices.</small></span></label>

        <h2>Email</h2>
        <p className="hint">For invites and sign-in links. Leave the mail server empty to turn email off.</p>
        <label className="field">Mail server
          <input type="text" value={values.smtpHost} placeholder="smtp.fastmail.com" autoCapitalize="off" spellCheck={false} onChange={(event) => set({ smtpHost: event.target.value })} />
        </label>
        <label className="field">Port<input min={1} max={65535} {...number("smtpPort")} /></label>
        <label className="field">Username<input type="text" value={values.smtpUser} autoComplete="off" onChange={(event) => set({ smtpUser: event.target.value })} /></label>
        <label className="field">Password
          <input type="password" value={smtpPassword} autoComplete="new-password" placeholder={page.hasSMTPPassword ? "Saved. Leave blank to keep it." : undefined}
            onChange={(event) => setSMTPPassword(event.target.value)} />
        </label>
        {page.hasSMTPPassword && (
          <label className="check-row"><input type="checkbox" checked={removeSMTPPassword} onChange={(event) => setRemoveSMTPPassword(event.target.checked)} /> Remove the saved password</label>
        )}
        <label className="field">From address
          <input type="email" value={values.smtpFrom} placeholder="attic@yourdomain.com" onChange={(event) => set({ smtpFrom: event.target.value })} />
        </label>

        <div className="setup-actions"><span /><button className="primary" type="submit" disabled={busy}>Save</button></div>
      </form>
    </>
  );
}

/// Server › Sign-in: Sign in with Apple and Google.
export function SignIn() {
  useTitle("Sign-in – Server");
  const { data, error, reload, setData } = useLoad(() => get<SignInPage>("web/admin/sign-in"), []);
  const lede = "Let people sign in with Google or Apple. They connect their account first, from Account; a Google or Apple account never creates an Attic account by itself.";
  return (
    <Page title="Sign-in" lede={lede}>
      {error ? <LoadError message={error} retry={reload} /> : data ? <SignInForm page={data} onSaved={setData} /> : <Loading />}
    </Page>
  );
}

function SignInForm({ page, onSaved }: { page: SignInPage; onSaved: (page: SignInPage) => void }) {
  const [appleInApps, setAppleInApps] = useState(page.appleInApps);
  const [appleServicesID, setAppleServicesID] = useState(page.appleServicesID);
  const [googleClientID, setGoogleClientID] = useState(page.googleClientID);
  const [googleClientSecret, setGoogleClientSecret] = useState("");
  const [removeGoogleSecret, setRemoveGoogleSecret] = useState(false);
  const { saved, error, busy, submit } = useSave(
    () => put<SignInPage>("web/admin/sign-in", { appleInApps, appleServicesID, googleClientID, googleClientSecret, removeGoogleSecret }),
    (result) => {
      onSaved(result);
      setGoogleClientSecret("");
      setRemoveGoogleSecret(false);
    },
  );
  return (
    <>
      <Outcome saved={saved} error={error} />
      {!page.baseURL && (
        <p className="notice space-above">Google, and Sign in with Apple on the web, need a public https address to send people back to. Set up remote access first (a Cloudflare Tunnel or your own domain).</p>
      )}
      <form className="settings" onSubmit={submit}>
        <h2>Sign in with Apple</h2>
        <label className="check-row"><input type="checkbox" checked={appleInApps} onChange={(event) => setAppleInApps(event.target.checked)} /> Allow Sign in with Apple in the Mac and iPhone apps</label>
        <p className="hint">Works without any setup: the apps get the sign-in from the system.</p>
        <label className="field">Services ID, for the web pages (optional)
          <input type="text" value={appleServicesID} placeholder="com.example.attic.web" onChange={(event) => setAppleServicesID(event.target.value)} />
        </label>
        {page.baseURL && (
          <p className="hint">In Certificates, Identifiers &amp; Profiles, create a Services ID with Sign in with Apple turned on. Domain: <code>{page.appleDomain}</code>. Return URL: <code>{page.appleRedirect}</code>.</p>
        )}

        <h2>Google</h2>
        <label className="field">Client ID
          <input type="text" value={googleClientID} placeholder="1234-abc.apps.googleusercontent.com" onChange={(event) => setGoogleClientID(event.target.value)} />
        </label>
        <label className="field">Client secret
          <input type="password" value={googleClientSecret} autoComplete="off"
            placeholder={page.hasGoogleSecret ? "Saved. Leave blank to keep it." : "From the Google Cloud console"}
            onChange={(event) => setGoogleClientSecret(event.target.value)} />
        </label>
        {page.hasGoogleSecret && (
          <label className="check-row"><input type="checkbox" checked={removeGoogleSecret} onChange={(event) => setRemoveGoogleSecret(event.target.checked)} /> Remove the saved secret</label>
        )}
        {page.baseURL && (
          <p className="hint">In the Google Cloud console, create an OAuth client of type Web application. Authorized redirect URI: <code>{page.googleRedirect}</code>.</p>
        )}

        <div className="setup-actions"><span /><button className="primary" type="submit" disabled={busy}>Save</button></div>
      </form>
    </>
  );
}
