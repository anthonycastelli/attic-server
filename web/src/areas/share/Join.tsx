import { type FormEvent, useEffect, useRef, useState } from "react";
import { useNavigate, useParams } from "react-router";
import { Mark } from "../../components/Icon";
import { useToast } from "../../components/toast";
import { APIError, errorMessage, get, post } from "../../lib/api";
import { initials } from "../../lib/format";
import { useSession } from "../../lib/session";
import { useTitle } from "../../lib/useTitle";
import { MessageCard } from "./Message";

interface Invite {
  isReset: boolean;
  username: string;
  displayName: string;
  email: string;
  expires: string;
  appURL: string;
}

type Field = "displayName" | "email" | "password" | "confirm";

/// An invite or a new sign-in code opened in a browser (`/join/<code>`): the person checks
/// their name and email, picks a password, and lands in their Attic signed in.
export function Join() {
  const { code = "" } = useParams();
  const { server } = useSession();
  const [invite, setInvite] = useState<Invite>();
  const [problem, setProblem] = useState<{ heading: string; message: string }>();
  useTitle(problem ? undefined : `Join ${server.name}`);

  useEffect(() => {
    let current = true;
    get<Invite>(`web/join/${encodeURIComponent(code)}`).then(
      (value) => { if (current) setInvite(value); },
      (failed) => {
        if (!current) return;
        const expired = failed instanceof APIError && failed.code === "inviteExpired";
        setProblem({ heading: expired ? "This invite has expired" : "Something went wrong", message: errorMessage(failed) });
      },
    );
    return () => { current = false; };
  }, [code]);

  if (problem) {
    return <MessageCard heading={problem.heading} message={problem.message} action={{ href: "/login", title: "Go to Sign In" }} />;
  }
  if (!invite) return null;
  return <JoinForm code={code} invite={invite} />;
}

function JoinForm({ code, invite }: { code: string; invite: Invite }) {
  const { server, refresh } = useSession();
  const navigate = useNavigate();
  const toast = useToast();
  const [displayName, setDisplayName] = useState(invite.displayName);
  const [email, setEmail] = useState(invite.email);
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [reveal, setReveal] = useState(false);
  const [error, setError] = useState<{ message: string; field?: Field }>();
  const [busy, setBusy] = useState(false);
  const confirmRef = useRef<HTMLInputElement>(null);
  const [level, label] = strength(password);

  useEffect(() => {
    confirmRef.current?.setCustomValidity(confirm && confirm !== password ? "The passwords don't match." : "");
  }, [confirm, password]);

  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError(undefined);
    try {
      const result = await post<{ next: string }>(`web/join/${encodeURIComponent(code)}`, { displayName, email, password, confirm });
      await refresh();
      toast("Welcome to Attic. Your space is ready.");
      navigate(result.next, { replace: true });
    } catch (failed) {
      const field = failed instanceof APIError && ["displayName", "email", "password", "confirm"].includes(failed.code ?? "")
        ? failed.code as Field : undefined;
      setError({ message: errorMessage(failed), field });
      setBusy(false);
    }
  }

  const invalid = (field: Field) => (error?.field === field ? true : undefined);
  return (
    <main className="center join">
      <form className="card join-card" onSubmit={submit} noValidate>
        <div className="brand"><Mark />{server.name}</div>
        {invite.isReset ? (
          <>
            <h1>Choose a New Password</h1>
            <p className="lede">For <strong>{invite.username}</strong> on {server.name}. Your files and folders stay just as they are.</p>
          </>
        ) : (
          <>
            <h1>Welcome to {server.name}</h1>
            <p className="lede">You've been invited to your own space on this Attic. Check your details and pick a password to get started.</p>
          </>
        )}
        {error && <p className="error" role="alert">{error.message}</p>}
        <div className="join-user">
          <span className="avatar-lg">{initials(displayName || invite.displayName)}</span>
          <div><div className="small muted">Username</div><strong>{invite.username}</strong></div>
        </div>
        <label className="field">Your name
          <input type="text" name="displayName" value={displayName} onChange={(e) => setDisplayName(e.target.value)} autoComplete="name"
            required maxLength={80} aria-invalid={invalid("displayName")} autoFocus={error?.field === "displayName"} />
        </label>
        <label className="field"><span className="label-row">Email <span className="optional">Optional</span></span>
          <input type="email" name="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="email"
            placeholder="you@example.com" aria-invalid={invalid("email")} />
        </label>
        <p className="hint">Only the people who run this Attic see it.</p>
        <label className="field">Password
          <span className="password-wrap">
            <input type={reveal ? "text" : "password"} name="password" value={password} onChange={(e) => setPassword(e.target.value)}
              autoComplete="new-password" minLength={10} required aria-invalid={invalid("password")} autoFocus={!error} />
            <button type="button" className="ghost reveal" aria-label={reveal ? "Hide password" : "Show password"}
              onClick={() => setReveal(!reveal)}>{reveal ? "Hide" : "Show"}</button>
          </span>
        </label>
        <div className="strength" data-level={level} aria-live="polite"><span /><span /><span /><span /><em>{label}</em></div>
        <label className="field">Confirm password
          <input ref={confirmRef} type="password" name="confirm" value={confirm} onChange={(e) => setConfirm(e.target.value)}
            autoComplete="new-password" minLength={10} required aria-invalid={invalid("confirm")} />
        </label>
        <button className="primary" type="submit" disabled={busy}>{invite.isReset ? "Save Password and Sign In" : "Create My Account"}</button>
        <p className="card-foot">
          Have the Attic app? <a className="link" href={invite.appURL}>Open this invite in the app</a> instead.<br />
          This link works once, until {invite.expires}.
        </p>
      </form>
    </main>
  );
}

/// A level from 0 (empty) to 4 (very strong), with a label for the meter.
export function strength(password: string): [number, string] {
  if (!password) return [0, "At least 10 characters"];
  if (password.length < 10) {
    const more = 10 - password.length;
    return [1, `${more} more character${more === 1 ? "" : "s"}`];
  }
  const kinds = [/[a-z]/, /[A-Z]/, /\d/, /[^A-Za-z0-9]/].filter((pattern) => pattern.test(password)).length;
  let score = 2;
  if (password.length >= 14 || kinds >= 3) score = 3;
  if (password.length >= 16 && kinds >= 2) score = 4;
  return [score, ["", "Too short", "Okay", "Strong", "Very strong"][score]];
}
