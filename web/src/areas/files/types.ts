// What the files pages get from /api/v1/web/... (FilesWebModels.swift). Dates and sizes
// arrive formatted in the server's time zone.

export interface Crumb {
  id?: string;
  name: string;
}

/// One file or folder in a folder, a search, Starred or Recent.
export interface Row {
  id: string;
  parentID?: string;
  name: string;
  href: string;
  icon: string;
  thumb?: string;
  cover?: string;
  meta: string;
  modified: string;
  size: string;
  isFile: boolean;
  isShared: boolean;
  hasLink: boolean;
  canShare: boolean;
  canShareWith: boolean;
  canRename: boolean;
  canDelete: boolean;
  isStarred: boolean;
}

export interface Folder {
  id: string;
  name: string;
  canWrite: boolean;
  canShareWith: boolean;
  canRequestFiles: boolean;
  summary: string;
  items: Row[];
}

export interface PreviewDetail {
  label: string;
  value: string;
  /// "dimensions" or "duration": filled in once the browser has loaded the file.
  probe?: string;
}

/// FilePreview.swift: what the browser can draw of a file.
export interface Preview {
  /// image, video, audio, pdf, text, markdown or none.
  kind: string;
  name: string;
  ext: string;
  kindLabel: string;
  size: string;
  inlineHref?: string;
  downloadHref?: string;
  peaksHref?: string;
  bytes: number;
  text?: string;
  textTruncated: boolean;
  html?: string;
  details: PreviewDetail[];
}

export interface FileItem {
  id: string;
  parentID?: string;
  name: string;
  size: string;
  modified: string;
  canShare: boolean;
  canRename: boolean;
  canDelete: boolean;
  canWrite: boolean;
  isStarred: boolean;
}

export interface FilePage {
  item: FileItem;
  preview: Preview;
  links: { id: string; url: string; summary: string }[];
  comments: { id: string; author: string; initials: string; when: string; body: string; canDelete: boolean }[];
  versions: { number: number; date: string; size: string }[];
  backHref: string;
}

export interface ItemPage {
  kind: "folder" | "file";
  title: string;
  crumbs: Crumb[];
  folder?: Folder;
  file?: FilePage;
}

export interface ItemList {
  heading: string;
  summary: string;
  items: Row[];
  rootID?: string;
}

export interface ActivityRow {
  id: string;
  text: string;
  unread: boolean;
  when: string;
  href?: string;
}

export interface LinkRow {
  id: string;
  itemID: string;
  itemName: string;
  url: string;
  summary: string;
}

export interface TrashRow {
  id: string;
  name: string;
  deleted: string;
  size: string;
}

export interface Trash {
  trashDays: number;
  rows: TrashRow[];
}

export interface Deleted extends Trash {
  id: string;
  name: string;
}

export interface Rewind {
  id: string;
  name: string;
  crumbs: Crumb[];
  trashDays: number;
}

export interface StorageRow {
  id: string;
  name: string;
  folder: string;
  size: string;
  modified: string;
  href: string;
  folderHref?: string;
  icon: string;
  thumb?: string;
}

export interface Storage {
  summary: string;
  segments: { label: string; size: string; percent: number; style: string }[];
  largest: StorageRow[];
  duplicates: { size: string; extra: string; files: StorageRow[] }[];
  duplicateTotal: string;
  oldVideos: StorageRow[];
  trash?: string;
  versions?: string;
  trashDays: number;
}

/// The apps' API: a share link (ShareLinkDTO), as much as the pages use.
export interface ShareLink {
  id: string;
  url: string;
}

export interface SpaceMember {
  userID: string;
  username: string;
  displayName: string;
  role: "editor" | "viewer";
  isOwner: boolean;
}

export interface SharingInfo {
  spaceID?: string;
  members: SpaceMember[];
  canInvite?: boolean;
}

export interface Person {
  id: string;
  username: string;
  displayName: string;
}

export interface RewindEntry {
  path: string;
  kind: string;
}

export interface RewindPlan {
  restored: RewindEntry[];
  reverted: RewindEntry[];
  removed: RewindEntry[];
  skipped: RewindEntry[];
  applied: boolean;
}
