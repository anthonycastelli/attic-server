import { type ComponentType, type ReactNode, useCallback, useEffect, useState } from "react";
import { Navigate, useLocation, useNavigate, useParams, useSearchParams } from "react-router";
import { Icon } from "../../components/Icon";
import { NotFound } from "../../components/NotFound";
import { LoadError, Loading } from "../../components/Status";
import { APIError, errorMessage, get, post } from "../../lib/api";
import { useSession } from "../../lib/session";
import { Network } from "./Network";
import { OwnerAccount } from "./OwnerAccount";
import { Restore } from "./Restore";
import { Complete, Email, Features, InviteStep, Storage, SystemCheck, Unlock } from "./steps";
import type { StepPage, StepProps } from "./types";

const forms: Record<string, ComponentType<StepProps>> = {
  unlock: Unlock,
  "system-check": SystemCheck,
  storage: Storage,
  "home-network": Network,
  "owner-account": OwnerAccount,
  email: Email,
  features: Features,
  invite: InviteStep,
  complete: Complete,
  restore: Restore,
};

/// `/setup`: the first step, keeping the query (a `?handoff=` ticket).
export function SetupStart() {
  const { search } = useLocation();
  return <Navigate to={`/setup/unlock${search}`} replace />;
}

/// `/setup/:step` and `/setup/restore`: one page of the wizard. Its server checks the setup
/// token; without it every page but unlock goes back there, and once setup is finished the
/// wizard sends people home.
export function Wizard() {
  const { step = "unlock" } = useParams();
  const [params, setParams] = useSearchParams();
  const handoff = params.get("handoff");
  const navigate = useNavigate();
  const location = useLocation();
  const { refresh } = useSession();
  const [page, setPage] = useState<StepPage>();
  const [loadError, setLoadError] = useState<string>();
  const [missing, setMissing] = useState(false);
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const [generation, setGeneration] = useState(0);
  const reload = useCallback(() => setGeneration((n) => n + 1), []);

  /// Answers the failures every page shares: locked, finished, or not here.
  const handled = useCallback((failure: unknown): boolean => {
    if (!(failure instanceof APIError)) return false;
    if (failure.status === 401 && step !== "unlock") {
      navigate("/setup/unlock", { replace: true });
      return true;
    }
    if (failure.status === 410) {
      void refresh().then(() => navigate("/", { replace: true }));
      return true;
    }
    if (failure.status === 404) {
      setMissing(true);
      return true;
    }
    return false;
  }, [navigate, refresh, step]);

  useEffect(() => {
    let current = true;
    setError(undefined);
    setLoadError(undefined);
    setMissing(false);
    void (async () => {
      try {
        // Arriving on the HTTPS address from the plain-HTTP one: the ticket unlocks the
        // wizard here too, then the address loses it.
        if (handoff) {
          try {
            await post("web/setup/handoff", { ticket: handoff });
          } catch (failure) {
            if (!(failure instanceof APIError && failure.status === 401)) throw failure;
          }
          if (current) setParams({}, { replace: true });
          return;
        }
        const loaded = await get<StepPage>(`web/setup/${step}`);
        if (!current) return;
        setPage(loaded);
      } catch (failure) {
        if (!current || handled(failure)) return;
        setLoadError(errorMessage(failure));
      }
    })();
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [step, handoff, generation]);

  useEffect(() => {
    if (page) document.title = `${page.name} – Attic setup`;
  }, [page]);

  async function save(body: Record<string, unknown>) {
    setBusy(true);
    setError(undefined);
    try {
      if (step === "restore") {
        // A refusal comes back as the page itself, with the files check to confirm.
        const answer = await saveRestore(body);
        setPage(answer);
        setError(answer.reason);
        if (answer.reason) window.scrollTo(0, 0);
        return;
      }
      const { next } = await post<{ next: string }>(`web/setup/${step}`, body);
      if (/^https?:/.test(next)) {
        window.location.assign(next);
      } else if (next === location.pathname) {
        reload();
      } else {
        if (step === "complete") await refresh();
        navigate(next);
      }
    } catch (failure) {
      if (handled(failure)) return;
      setError(errorMessage(failure));
      window.scrollTo(0, 0);
    } finally {
      setBusy(false);
    }
  }

  if (missing || !(step in forms)) return <NotFound />;
  if (loadError) return <main className="center"><LoadError message={loadError} retry={reload} /></main>;
  if (!page || page.step !== step) return <main className="center"><Loading /></main>;
  const Form = forms[step];
  return (
    <SetupFrame page={page} error={error}>
      <Form key={generation} page={page} save={save} busy={busy} reload={reload} />
    </SetupFrame>
  );
}

/// Restoring answers the page again whether it worked or not.
async function saveRestore(body: Record<string, unknown>): Promise<StepPage> {
  const response = await fetch("/api/v1/web/setup/restore", {
    method: "POST",
    headers: { "X-Attic-Web": "1", Accept: "application/json", "Content-Type": "application/json" },
    credentials: "same-origin",
    body: JSON.stringify(body),
  });
  const json = await response.json().catch(() => undefined);
  if (json && json.step === "restore") return json as StepPage;
  throw new APIError(json?.reason || response.statusText || `Request failed (${response.status})`, response.status);
}

/// The wizard's page: the steps down the side, the heading and the step's form.
function SetupFrame({ page, error, children }: { page: StepPage; error?: string; children: ReactNode }) {
  return (
    <div className="setup">
      <aside className="setup-rail">
        <div className="brand"><img className="lockup" src="/lockup-on-dark.svg" alt="Attic" /></div>
        <p className="rail-title">Set up your server</p>
        <ol className="rail">
          {page.steps.map((s) => (
            <li key={s.id} className={s.state} aria-current={s.state === "current" ? "step" : undefined}>
              <span className="num">{s.state === "done" ? <Icon name="check" /> : s.number}</span>{s.name}
            </li>
          ))}
        </ol>
        <p className="rail-foot">Your progress is saved as you go.<span>Attic {page.version}</span></p>
      </aside>
      <main className="setup-main">
        {page.step !== "restore" && <p className="step-count">Step {page.number} of {page.total}</p>}
        <h1>{page.heading}</h1>
        {page.lede && <p className="lede">{page.lede}</p>}
        {error && <p className="error" role="alert">{error}</p>}
        {children}
      </main>
    </div>
  );
}
