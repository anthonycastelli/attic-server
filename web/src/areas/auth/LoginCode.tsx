import { type FormEvent, useEffect, useState } from "react";
import { Link, useNavigate } from "react-router";
import { Mark } from "../../components/Icon";
import { errorMessage, get, post } from "../../lib/api";
import { isServerPath } from "../../lib/format";
import { useSession } from "../../lib/session";
import { useTitle } from "../../lib/useTitle";
import { PasskeyButton } from "./PasskeyButton";

/// The two-factor code, on a screen of its own so password managers fill it here.
export function LoginCode() {
  useTitle("Two-Factor Code");
  const { server, refresh } = useSession();
  const navigate = useNavigate();
  const [code, setCode] = useState("");
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const [ready, setReady] = useState(false);

  async function finish(next: string) {
    if (isServerPath(next)) return location.replace(next);
    await refresh();
    navigate(next, { replace: true });
  }

  useEffect(() => {
    get<{ status: string; next?: string }>("web/login/code").then(
      (state) => {
        if (state.status === "signedIn") void finish(state.next ?? "/browse");
        else if (state.status === "expired") navigate("/login", { replace: true });
        else setReady(true);
      },
      (failure) => { setError(errorMessage(failure)); setReady(true); },
    );
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError(undefined);
    try {
      const result = await post<{ next?: string }>("web/login/code", { code });
      await finish(result.next ?? "/browse");
    } catch (failure) {
      setError(errorMessage(failure));
      setBusy(false);
    }
  }

  if (!ready) return null;
  return (
    <main className="center">
      <form className="card" onSubmit={submit}>
        <div className="brand"><Mark />{server.name}</div>
        <h1>Two-Factor Code</h1>
        <p className="lede">Enter the 6-digit code from your authenticator app to finish signing in.</p>
        {error && <p className="error" role="alert">{error}</p>}
        <label className="field">Code
          <input type="text" name="code" inputMode="numeric" pattern="[0-9 ]*" maxLength={7} autoComplete="one-time-code"
            autoFocus required value={code} onChange={(e) => setCode(e.target.value)} />
        </label>
        <button className="primary" type="submit" disabled={busy}>Continue</button>
        <PasskeyButton title="Use a Passkey Instead" />
        <p className="small muted space-above"><Link to="/login">Start over</Link></p>
      </form>
    </main>
  );
}
