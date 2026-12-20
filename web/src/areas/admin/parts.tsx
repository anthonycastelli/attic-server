import { type ReactNode, useState } from "react";
import { NavLink, useLocation } from "react-router";
import { Icon } from "../../components/Icon";
import { useToast } from "../../components/toast";
import type { Meter, Stat } from "./types";

// Pieces every Server page shares: the tabs, the numbers along the top, quota bars, copying
// and password fields.

const tabs = [
  { to: "/server", icon: "people", title: "People" },
  { to: "/server/settings", icon: "sliders", title: "Settings" },
  { to: "/server/storage", icon: "drive", title: "Storage" },
  { to: "/server/links", icon: "link", title: "Links" },
  { to: "/server/health", icon: "pulse", title: "Health" },
  { to: "/server/network", icon: "home", title: "Network" },
  { to: "/server/sign-in", icon: "key", title: "Sign-in" },
  { to: "/server/move", icon: "upload", title: "Move" },
  { to: "/server/update", icon: "download", title: "Update" },
];

/// The Server tabs. People is current on /server and on /server/people/….
export function AdminNav() {
  const { pathname } = useLocation();
  const people = pathname === "/server" || pathname.startsWith("/server/people");
  return (
    <nav className="chips" aria-label="Server">
      {tabs.map((tab) => (
        <NavLink key={tab.to} to={tab.to} end={tab.to !== "/server"}
          className={({ isActive }) => `chip${(tab.to === "/server" ? people : isActive) ? " current" : ""}`}>
          <Icon name={tab.icon} />{tab.title}
        </NavLink>
      ))}
    </nav>
  );
}

export function Stats({ stats, className = "stats" }: { stats: Stat[]; className?: string }) {
  return (
    <div className={className}>
      {stats.map((stat) => (
        <div className="stat" key={stat.label}>
          <div className="small muted">{stat.label}</div>
          <div className="value">{stat.value}</div>
          <div className="small muted">{stat.detail}</div>
        </div>
      ))}
    </div>
  );
}

export function QuotaBar({ meter, wide }: { meter: Meter; wide?: boolean }) {
  const label = `${meter.percent}% of quota used`;
  return (
    <div className={`quota-bar${wide ? " wide" : ""} ${meter.level}`} role="meter" aria-valuemin={0} aria-valuemax={100}
      aria-valuenow={meter.percent} aria-label={label} title={label}>
      <span style={{ width: `${meter.percent}%` }} />
    </div>
  );
}

/// A notice that a change was saved or what went wrong, above a form.
export function Outcome({ saved, error }: { saved?: boolean; error?: string }) {
  return (
    <>
      {saved && <p className="notice space-above" role="status">Saved.</p>}
      {error && <p className="error" role="alert">{error}</p>}
    </>
  );
}

/// Copies text. The Clipboard API needs a secure page (HTTPS or localhost); at home over
/// plain http://<nas>:8080 this falls back to copying from a hidden, selected text field.
export async function copyText(text: string): Promise<void> {
  if (navigator.clipboard && window.isSecureContext) {
    await navigator.clipboard.writeText(text);
    return;
  }
  const field = document.createElement("textarea");
  field.value = text;
  field.setAttribute("readonly", "");
  field.style.position = "fixed";
  field.style.opacity = "0";
  document.body.append(field);
  field.select();
  const copied = document.execCommand("copy");
  field.remove();
  if (!copied) throw new Error("Couldn't copy. Select the text and copy it instead.");
}

/// A button that copies `text` and says "Copied" for a moment.
export function CopyButton({ text, className, children }: { text: string; className?: string; children: ReactNode }) {
  const [copied, setCopied] = useState(false);
  const toast = useToast();
  return (
    <button type="button" className={className} onClick={async () => {
      try {
        await copyText(text);
        setCopied(true);
        setTimeout(() => setCopied(false), 1600);
      } catch (failure) {
        toast(failure instanceof Error ? failure.message : String(failure), "error");
      }
    }}>
      {copied ? "Copied" : children}
    </button>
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

const words = ["amber", "attic", "birch", "cedar", "comet", "delta", "ember", "fable", "harbor", "indigo", "juniper", "lantern",
  "maple", "meadow", "nimbus", "orbit", "pebble", "quartz", "river", "saffron", "summit", "thistle", "velvet", "willow"];

/// Three words and a number, easy to read out: "cedar-orbit-maple-42".
export function suggestPassword(): string {
  const random = () => crypto.getRandomValues(new Uint32Array(1))[0];
  const pick = () => words[random() % words.length];
  return `${pick()}-${pick()}-${pick()}-${random() % 90 + 10}`;
}

/// A new password and its confirmation: Show/Hide, a strength meter and Suggest.
export function PasswordPair({ password, confirm, onChange, labels = ["Password", "Confirm"], autoFocus, invalid }: {
  password: string;
  confirm: string;
  onChange: (password: string, confirm: string) => void;
  labels?: [string, string];
  autoFocus?: boolean;
  /// Which field to mark: "password" or "confirm".
  invalid?: string;
}) {
  const [shown, setShown] = useState(false);
  const toast = useToast();
  const [level, label] = strength(password);
  const mismatch = confirm !== "" && confirm !== password;
  return (
    <>
      <div className="pair">
        <label className="field">{labels[0]}
          <span className="password-wrap">
            <input type={shown ? "text" : "password"} value={password} autoComplete="new-password" minLength={10} autoFocus={autoFocus}
              aria-invalid={invalid === "password" || undefined} onChange={(event) => onChange(event.target.value, confirm)} />
            <button type="button" className="ghost reveal" aria-label={shown ? "Hide password" : "Show password"}
              onClick={() => setShown(!shown)}>{shown ? "Hide" : "Show"}</button>
          </span>
        </label>
        <label className="field">{labels[1]}
          <input type={shown ? "text" : "password"} value={confirm} autoComplete="new-password" minLength={10}
            aria-invalid={mismatch || invalid === "confirm" || undefined} onChange={(event) => onChange(password, event.target.value)} />
        </label>
      </div>
      <div className="strength" data-level={level} aria-live="polite"><span /><span /><span /><span /><em>{label}</em></div>
      <button type="button" className="small ghost generate" onClick={() => {
        const suggested = suggestPassword();
        onChange(suggested, suggested);
        setShown(true);
        copyText(suggested).then(() => toast("Password suggested and copied. Keep it somewhere safe to pass along."), () => {});
      }}>
        <Icon name="key" />Suggest a strong password
      </button>
    </>
  );
}
