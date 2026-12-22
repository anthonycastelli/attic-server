// What `GET /api/v1/web/setup/:step` answers (SetupWebAPIController.StepPage).
import type { FormEvent } from "react";

export interface StepLink {
  id: string;
  name: string;
  number: number;
  state: "current" | "done" | "todo";
}

export interface CheckItem {
  id: string;
  title: string;
  status: "pass" | "attention" | "fail";
  meta: string;
  detail: string;
  fix?: string;
  fixHelp?: string;
}

export interface SystemReport {
  platform: string;
  platformDetail: string;
  checks: CheckItem[];
  passed: number;
  attention: number;
  failed: number;
  summary: string;
  canContinue: boolean;
}

export interface NetworkEvent {
  time: string;
  area: string;
  text: string;
  ok: boolean;
}

export interface Invite {
  name: string;
  username: string;
  code: string;
  link: string;
}

export interface MoveFile {
  path: string;
  display: string;
  serverName?: string;
  createdAt?: string;
  problem?: string;
}

export interface FilesCheck {
  checked: number;
  found: number;
  stamped: number;
  versionsChecked: number;
  versionsMissing: number;
  missingExamples: string[];
  missingSpaces: string[];
}

export interface RestoreView {
  bundles: MoveFile[];
  selected?: string;
  dataFolder: string;
  moveFolder: string;
  localName: string;
  check?: FilesCheck;
  needsConfirm: boolean;
  done: boolean;
  restoredName?: string;
  restoredCounts?: { people: number; devices: number; shareLinks: number };
  oldLocalName?: string;
}

export interface StepPage {
  step: string;
  /// 1-based; 0 on the restore page.
  number: number;
  total: number;
  name: string;
  heading: string;
  lede: string;
  serverName: string;
  version: string;
  steps: StepLink[];
  unlock?: { name: string; timeZones: string[]; selectedZone: string; suggestsZone: boolean };
  systemCheck?: SystemReport;
  storage?: { folders: { name: string; path: string; holds: string }[]; versions: number; trashDays: number; quotaGB: string };
  network?: {
    mode: string;
    events: NetworkEvent[];
    remoteResult?: string;
    httpsHandoff?: string;
    httpsAddress?: string;
    homeHTTPAddress: string;
    lanAddress?: string;
    localName: string;
    /// What's saved, so saving the step again doesn't undo it.
    homeHost?: string;
    homeProxyURL?: string;
    remoteMode: "home" | "cloudflare" | "tailscale" | "own-proxy";
    remoteHost?: string;
    remoteProxyURL?: string;
    port: { port: number; reason: "free" | "taken" | "chosen" | "fixed" };
  };
  owner?: { ownerExists: boolean; totpSecret?: string; totpKey?: string; totpURL?: string; totpQR?: string };
  features?: { links: boolean; linkDays: number; mcp: boolean };
  invite?: { invites: Invite[] };
  complete?: { endpoints: { label: string; value: string }[] };
  restore?: RestoreView;
  /// Why the last change was refused (restore only).
  reason?: string;
}

/// Saves a step's form: the fields as the server reads them.
export type Save = (body: Record<string, unknown>) => Promise<void>;

/// What each step's form gets.
export interface StepProps {
  page: StepPage;
  save: Save;
  busy: boolean;
  reload: () => void;
}

/// A form's fields as strings, with the button that sent it (Skip, Unlock and restore).
export function fields(event: FormEvent<HTMLFormElement>): Record<string, string> {
  const submitter = (event.nativeEvent as SubmitEvent).submitter;
  const data = new FormData(event.currentTarget, submitter);
  const result: Record<string, string> = {};
  data.forEach((value, key) => {
    if (typeof value === "string") result[key] = value;
  });
  return result;
}

/// A number field's value, or nothing when it's empty or not a number.
export function number(value: string | undefined): number | undefined {
  if (value === undefined || value.trim() === "") return undefined;
  const parsed = Number(value);
  return Number.isFinite(parsed) ? Math.trunc(parsed) : undefined;
}
