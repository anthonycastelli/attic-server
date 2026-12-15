// What `GET /api/v1/web/links/:token` (and `/items/:id`) answers: see ShareLinkAPI.swift.

export interface PreviewDetail {
  label: string;
  value: string;
  /// Filled in once the browser has loaded the file: "dimensions" or "duration".
  probe?: string;
}

/// A file's preview and details (FilePreview.swift).
export interface FilePreview {
  /// image, video, audio, pdf, markdown, text or none.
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
  /// Markdown, rendered (and made safe) by the server.
  html?: string;
  details: PreviewDetail[];
}

export interface ShareRow {
  name: string;
  href: string;
  icon: string;
  thumb?: string;
  cover?: string;
  isVideo: boolean;
  meta: string;
  modified: string;
  size: string;
  downloadHref?: string;
}

export interface SharePageData {
  kind: "folder" | "file" | "request";
  token: string;
  name: string;
  crumbs: { name: string; href: string }[];
  expires?: string;
  sharedBy: string;
  sharerInitials: string;
  sharedAt: string;
  access: string;
  canDownload: boolean;
  downloadsUsedUp: boolean;
  summary?: string;
  items?: ShareRow[];
  isGallery: boolean;
  zipHref?: string;
  preview?: FilePreview;
  request?: { askedBy: string; folderName: string; expires?: string };
}
