// What /api/v1/web/admin/... answers (AdminWebAPIController and its extensions).

export interface Stat { label: string; value: string; detail: string }
export interface Meter { percent: number; level: string }

export interface TablePage {
  heading: string;
  lede: string;
  stats: Stat[];
  notice?: string;
  columns: string[];
  rows: { id?: string; cells: string[]; meterColumn?: number; meter?: Meter }[];
  empty: string;
  shortLinks?: ShortLinkPanel;
}

export interface ShortLinkPanel {
  domains: { host: string; example: string; isDefault: boolean; managedInCloudflare: boolean; people: string }[];
  hasRemote: boolean;
  viaCloudflare: boolean;
}

export interface QuotaChoice { mode: "default" | "custom" | "none"; gb: string; defaultLabel?: string }

export interface PersonRow {
  id: string;
  name: string;
  username: string;
  initials: string;
  email?: string;
  role: string;
  roleLabel: string;
  status: string;
  statusLabel?: string;
  usage: string;
  meter?: Meter;
  devices: number;
  lastActive: string;
  isMe: boolean;
}

export interface PeoplePage {
  stats: Stat[];
  notice?: string;
  people: PersonRow[];
  counts: Record<"all" | "admins" | "invited" | "disabled", number>;
  serverName: string;
  canMakeAdmins: boolean;
  linksEnabled: boolean;
  defaultQuota: QuotaChoice;
}

export interface Invite {
  personID: string;
  personName: string;
  firstName: string;
  username: string;
  initials: string;
  email?: string;
  isNew: boolean;
  isReset: boolean;
  code: string;
  joinURL: string;
  appURL: string;
  qr?: string;
  expires: string;
  serverName: string;
  mailto?: string;
  message: string;
}

export interface Permissions {
  edit: boolean;
  changeRole: boolean;
  setPassword: boolean;
  newCode: boolean;
  turnOff: boolean;
  delete: boolean;
  isMe: boolean;
}

export interface PersonPage {
  person: PersonRow;
  joined: string;
  can: Permissions;
  form: { displayName: string; email: string; role: string; quota: QuotaChoice; canSharePublic: boolean };
  linksEnabled: boolean;
  devices: { id: string; name: string; kind: string; icon: string; lastSeen: string; added: string }[];
  methods: { name: string; detail: string; on: boolean }[];
  activity: { when: string; what: string; detail?: string }[];
  inviteExpires?: string;
  storage: { used: string; limit: string; percent?: number; level: string };
  deletion?: { files: string; sharedFolders: number; links: number; trashDays: number };
}

export interface SettingsValues {
  name: string;
  timeZone: string;
  quota: string;
  versions: number;
  trashDays: number;
  links: boolean;
  linkDays: number;
  maxLinkDays: number;
  mcp: boolean;
  smtpHost: string;
  smtpPort: number;
  smtpUser: string;
  smtpFrom: string;
}

export interface SettingsPage {
  values: SettingsValues;
  timeZones: string[];
  onDefault: number;
  currentDefault?: string;
  hasSMTPPassword: boolean;
}

export interface SignInPage {
  appleInApps: boolean;
  appleServicesID: string;
  googleClientID: string;
  hasGoogleSecret: boolean;
  baseURL?: string;
  googleRedirect?: string;
  appleRedirect?: string;
  appleDomain?: string;
}

export interface NetworkPage {
  mode: "home" | "cloudflare" | "tailscale" | "own-proxy";
  status: { title: string; detail: string; ok: boolean };
  canCheck: boolean;
  homeAddress: string;
  isLocal: boolean;
  cloudflareHost: string;
  hasCloudflareToken: boolean;
  tailnetName: string;
  hasTailscaleKey: boolean;
  proxyURL: string;
  events: { time: string; area: string; text: string; ok: boolean }[];
  helperName: string;
  helperLog: string[];
  busy: boolean;
}

export interface FileCheck {
  at: string;
  checked: number;
  found: number;
  stamped: number;
  retimed: number;
  missing: number;
  conflicts: number;
  unwritable: number;
  versionsChecked: number;
  versionsMissing: number;
  missingExamples: string[];
  missingSpaces: string[];
  ok: boolean;
}

export interface MovePage {
  isMoving: boolean;
  startedAt?: string;
  bundleName?: string;
  bundleDisplay?: string;
  bundleSize?: string;
  dataFolder: string;
  moveFolder: string;
  serverName: string;
  homeAddress: string;
  localName?: string;
  hasRemote: boolean;
  remoteAddress?: string;
  usesTailscale: boolean;
  minimumLength: number;
  check?: FileCheck;
}

export interface UpdateRun {
  /// installing, succeeded or failed.
  state: string;
  from?: string;
  to?: string;
  startedAt?: string;
  finishedAt?: string;
  log?: string;
}

export interface UpdatePage {
  currentVersion: string;
  latest?: { version: string; url?: string; publishedAt?: string; notesHTML?: string };
  updateAvailable: boolean;
  checksEnabled: boolean;
  checkedAt?: string;
  checkError?: string;
  installer: { available: boolean; reason?: string; fix?: string; containerName?: string; image?: string };
  run?: UpdateRun;
  command: string;
  docsURL: string;
}
