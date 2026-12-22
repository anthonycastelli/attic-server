import { createContext, type ReactNode, useCallback, useContext, useEffect, useState } from "react";
import { get, post, signedOutEvent } from "./api";

/// The signed-in person as the sidebar and menus show them (`GET /api/v1/web/session`).
export interface SessionUser {
  id: string;
  username: string;
  displayName: string;
  initials: string;
  isAdmin: boolean;
  /// "2.1 GB of 50 GB", or "2.1 GB used" without a limit.
  usage: string;
  hasMeter: boolean;
  storagePercent: number;
  /// normal, warning, critical or full: the meter's colour.
  storageLevel: string;
  storageWarning?: string;
}

export interface ServerInfo {
  name: string;
  version: string;
  /// Setup hasn't finished: every page goes to the wizard.
  needsSetup: boolean;
  signIn: { google: boolean; appleOnWeb: boolean };
  /// The newest release, when it's newer than this server's version.
  update?: string;
}

export interface SessionState {
  server: ServerInfo;
  user: SessionUser | null;
}

interface Session extends SessionState {
  /// Asks the server again, after signing in or a change to the person's details.
  refresh: () => Promise<void>;
  signOut: () => Promise<void>;
}

const SessionContext = createContext<Session | null>(null);

export function useSession(): Session {
  const session = useContext(SessionContext);
  if (!session) throw new Error("useSession outside SessionProvider");
  return session;
}

/// The signed-in person, or a redirect to sign in. Only for pages under RequireUser.
export function useUser(): SessionUser {
  const { user } = useSession();
  if (!user) throw new Error("useUser outside a signed-in page");
  return user;
}

export function SessionProvider({ children }: { children: ReactNode }) {
  const [state, setState] = useState<SessionState>();
  const [error, setError] = useState<string>();

  const refresh = useCallback(async () => {
    try {
      setState(await get<SessionState>("web/session"));
      setError(undefined);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    }
  }, []);

  /// Signs out and starts the app over on the sign-in screen, so nothing of the last
  /// person's pages stays in memory.
  const signOut = useCallback(async () => {
    await post("web/logout");
    location.assign("/login");
  }, []);

  useEffect(() => { void refresh(); }, [refresh]);

  // A session that ended (signed out from another device, or expired) shows up as a refused
  // request. Ask again who's signed in: if it's nobody, the pages lead to sign-in and back.
  // A wrong password is refused the same way, and then this changes nothing.
  const signedIn = Boolean(state?.user);
  useEffect(() => {
    if (!signedIn) return;
    const check = () => void refresh();
    window.addEventListener(signedOutEvent, check);
    return () => window.removeEventListener(signedOutEvent, check);
  }, [refresh, signedIn]);

  if (!state) {
    return error
      ? <main className="center"><div className="card"><h1>Attic isn't answering</h1><p className="error">{error}</p><button className="primary" onClick={() => void refresh()}>Try Again</button></div></main>
      : null;
  }
  return <SessionContext.Provider value={{ ...state, refresh, signOut }}>{children}</SessionContext.Provider>;
}
