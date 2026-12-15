import { type FormEvent, useEffect, useMemo, useState } from "react";
import { useSearchParams } from "react-router";
import { Mark } from "../../components/Icon";
import { errorMessage, get, post } from "../../lib/api";
import { useSession } from "../../lib/session";
import { useTitle } from "../../lib/useTitle";
import { MessageCard } from "./Message";

interface Consent {
  clientName: string;
  redirectHost: string;
  username: string;
  scopes: { name: string; title: string; detail: string; checked: boolean }[];
  proof: string;
}

/// The OAuth request's own fields, passed back with the answer.
const requestFields = ["response_type", "client_id", "redirect_uri", "code_challenge", "code_challenge_method", "state"];

/// An MCP client asking to use the signed-in person's Attic (`GET /oauth/authorize` sends
/// the browser here with the request's query). Allowing or refusing sends the browser back
/// to the client.
export function OAuthConsent() {
  useTitle("Connect an assistant");
  const { server } = useSession();
  const [params] = useSearchParams();
  const query = useMemo(() => params.toString(), [params]);
  const [consent, setConsent] = useState<Consent>();
  const [chosen, setChosen] = useState<Set<string>>(new Set());
  const [error, setError] = useState<string>();
  const [problem, setProblem] = useState<string>();
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    let current = true;
    get<Consent>(`web/oauth/consent?${query}`).then(
      (value) => {
        if (!current) return;
        setConsent(value);
        setChosen(new Set(value.scopes.filter((scope) => scope.checked || scope.name === "read").map((scope) => scope.name)));
      },
      (failed) => { if (current) setProblem(errorMessage(failed)); },
    );
    return () => { current = false; };
  }, [query]);

  if (problem) return <MessageCard heading="Can't connect this app" message={problem} />;
  if (!consent) return null;

  async function answer(decision: "allow" | "deny") {
    setBusy(true);
    setError(undefined);
    try {
      const fields = Object.fromEntries(requestFields.filter((name) => params.has(name)).map((name) => [name, params.get(name)]));
      const result = await post<{ redirect: string }>("web/oauth/consent", {
        ...fields, decision, proof: consent!.proof, scopes: [...chosen],
      });
      // Back to the app, which may be another site or an app's own scheme.
      window.location.assign(result.redirect);
    } catch (failed) {
      setError(errorMessage(failed));
      setBusy(false);
    }
  }

  function toggle(name: string, on: boolean) {
    setChosen((current) => {
      const next = new Set(current);
      if (on) next.add(name); else next.delete(name);
      return next;
    });
  }

  return (
    <main className="center">
      <form className="card consent" onSubmit={(event: FormEvent) => { event.preventDefault(); void answer("allow"); }}>
        <div className="brand"><Mark />{server.name}</div>
        <h1>Connect {consent.clientName}?</h1>
        <p className="lede">
          {consent.clientName} wants to use your Attic as <strong>{consent.username}</strong>. After you allow it, you'll go back
          to <strong>{consent.redirectHost}</strong>.
        </p>
        {error && <p className="error" role="alert">{error}</p>}
        <fieldset className="scopes">
          {consent.scopes.map((scope) => (
            <label className="scope" key={scope.name}>
              <input type="checkbox" name="scopes[]" value={scope.name} checked={chosen.has(scope.name)} disabled={scope.name === "read"}
                onChange={(event) => toggle(scope.name, event.target.checked)} />
              <span><strong>{scope.title}</strong><small>{scope.detail}</small></span>
            </label>
          ))}
        </fieldset>
        <p className="hint">You can disconnect it any time in Settings › Account › Devices.</p>
        <div className="actions">
          <button type="button" disabled={busy} onClick={() => void answer("deny")}>Don't Allow</button>
          <button className="primary" type="submit" disabled={busy}>Allow</button>
        </div>
      </form>
    </main>
  );
}
