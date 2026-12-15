import { Navigate, useSearchParams } from "react-router";
import { Mark } from "../../components/Icon";
import { passkeysAvailable } from "../../lib/passkeys";
import { useSession } from "../../lib/session";
import { useTitle } from "../../lib/useTitle";
import { PasskeyButton } from "./PasskeyButton";

/// What the apps open in their browser sheet: one button that signs in with a passkey and
/// sends the browser back to the app with a one-time code.
export function PasskeyApp() {
  useTitle("Sign In With a Passkey");
  const { server } = useSession();
  const [params] = useSearchParams();
  const challenge = params.get("code_challenge") ?? "";
  if (params.get("intent") !== "app" || challenge.length < 43) return <Navigate to="/login" replace />;

  const secureName = window.isSecureContext && !/^[0-9.]+$/.test(location.hostname) && !location.hostname.includes(":");
  return (
    <main className="center">
      <div className="card">
        <div className="brand"><Mark />{server.name}</div>
        <h1>Sign In With a Passkey</h1>
        {!secureName ? (
          <p className="error">Passkeys work only on an https address with a name. Sign in with your password instead.</p>
        ) : passkeysAvailable() ? (
          <>
            <p className="lede">Use the passkey you added for this server in Account. You won't need your authenticator code.</p>
            <PasskeyButton title="Continue With a Passkey" codeChallenge={challenge} primary autoStart />
          </>
        ) : (
          <p className="error">This browser can't use passkeys.</p>
        )}
        <p className="small muted space-above"><a href="attic://auth?cancelled=1">Cancel</a></p>
      </div>
    </main>
  );
}
