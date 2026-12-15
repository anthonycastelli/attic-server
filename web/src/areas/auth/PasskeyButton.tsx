import { useEffect, useRef, useState } from "react";
import { errorMessage } from "../../lib/api";
import { isQuiet, passkeysAvailable, signInWithPasskey } from "../../lib/passkeys";

interface Props {
  title: string;
  next?: string;
  remember?: () => boolean | undefined;
  codeChallenge?: string;
  primary?: boolean;
  /// Offer saved passkeys in the username field's autofill.
  autofill?: boolean;
  /// Ask at once (the apps' browser sheet); the button is there if the browser wants a tap.
  autoStart?: boolean;
}

/// Signs in with a passkey, then goes where the server says (a full load, so the new session
/// cookie is picked up from the start).
export function PasskeyButton({ title, next, remember, codeChallenge, primary, autofill, autoStart }: Props) {
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const pendingAutofill = useRef<AbortController | null>(null);
  const available = passkeysAvailable();

  async function run(mediation: CredentialMediationRequirement) {
    pendingAutofill.current?.abort();
    const controller = new AbortController();
    if (mediation === "conditional") pendingAutofill.current = controller;
    const redirect = await signInWithPasskey({ next, remember: remember?.(), codeChallenge, mediation, signal: controller.signal });
    if (redirect) location.assign(redirect);
  }

  async function offerAutofill() {
    if (!autofill || !(await PublicKeyCredential.isConditionalMediationAvailable?.())) return;
    try {
      await run("conditional");
    } catch (failure) {
      if (!isQuiet(failure)) setError(errorMessage(failure));
    }
  }

  async function start() {
    setBusy(true);
    setError(undefined);
    try {
      await run("optional");
    } catch (failure) {
      if (!isQuiet(failure)) setError(errorMessage(failure));
      void offerAutofill();
    } finally {
      setBusy(false);
    }
  }

  useEffect(() => {
    if (!available) return;
    if (autoStart) void start();
    else void offerAutofill();
    return () => pendingAutofill.current?.abort();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  if (!available) return null;
  return (
    <div className="passkey-choice">
      {error && <p className="error">{error}</p>}
      <button className={primary ? "primary" : undefined} type="button" disabled={busy} onClick={() => void start()}>{title}</button>
    </div>
  );
}
