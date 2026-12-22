import { type FormEvent, useEffect, useState } from "react";
import { Navigate, useNavigate, useSearchParams } from "react-router";
import { Mark } from "../../components/Icon";
import { errorMessage, post } from "../../lib/api";
import { isServerPath, safeNext } from "../../lib/format";
import { useSession } from "../../lib/session";
import { useTitle } from "../../lib/useTitle";
import { PasskeyButton } from "./PasskeyButton";
import { AppleLogo, GoogleLogo } from "./ProviderLogos";

/// On to where they were going: a page of the app, or a file the server sends.
function GoTo({ path }: { path: string }) {
  const leaves = isServerPath(path);
  useEffect(() => { if (leaves) location.replace(path); }, [leaves, path]);
  return leaves ? null : <Navigate to={path} replace />;
}

export function Login() {
  useTitle("Sign In");
  const { server, user, refresh } = useSession();
  const navigate = useNavigate();
  const [params] = useSearchParams();
  const next = safeNext(params.get("next"));
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [remember, setRemember] = useState(true);
  const [error, setError] = useState(params.get("error") ?? undefined);
  const [busy, setBusy] = useState(false);

  if (server.needsSetup) return <Navigate to="/setup" replace />;
  if (user) return <GoTo path={next} />;

  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError(undefined);
    try {
      const result = await post<{ status: string; next?: string }>("web/login", { username, password, next, remember });
      if (result.status === "needsCode") {
        navigate("/login/code");
      } else {
        const to = safeNext(result.next ?? next);
        if (isServerPath(to)) return location.replace(to);
        await refresh();
        navigate(to, { replace: true });
      }
    } catch (failure) {
      setError(errorMessage(failure));
      setBusy(false);
    }
  }

  const nextQuery = encodeURIComponent(next);
  const { appleOnWeb, google } = server.signIn;
  return (
    <main className="center">
      <form className="card" onSubmit={submit}>
        <div className="brand"><Mark />{server.name}</div>
        <h1>Sign In</h1>
        <p className="lede">Your password goes only to this server.</p>
        {error && <p className="error" role="alert">{error}</p>}
        <label className="field">Username
          <input type="text" name="username" value={username} onChange={(e) => setUsername(e.target.value)}
            autoComplete="username webauthn" autoFocus required />
        </label>
        <label className="field">Password
          <input type="password" name="password" value={password} onChange={(e) => setPassword(e.target.value)}
            autoComplete="current-password" required />
        </label>
        <label className="remember">
          <input type="checkbox" name="remember" checked={remember} onChange={(e) => setRemember(e.target.checked)} /> Remember me
        </label>
        <button className="primary" type="submit" disabled={busy}>Sign In</button>
        <PasskeyButton title="Sign In With a Passkey" next={next} remember={() => remember} autofill />
        {(appleOnWeb || google) && (
          <>
            <div className="divider"><span>or</span></div>
            <div className="providers">
              {appleOnWeb && <a className="button provider apple" href={`/auth/apple/start?next=${nextQuery}`}><AppleLogo />Sign in with Apple</a>}
              {google && <a className="button provider google" href={`/auth/google/start?next=${nextQuery}`}><GoogleLogo />Sign in with Google</a>}
            </div>
            <p className="small muted space-above">Connect Google or Apple to your account first, from Account after you sign in.</p>
          </>
        )}
      </form>
    </main>
  );
}
