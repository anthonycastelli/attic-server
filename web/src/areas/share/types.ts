// What `GET /api/v1/web/links/:token` (and `/items/:id`) answers: see ShareLinkAPI.swift.

import type { Preview } from "../../components/preview/types";

export type { PreviewDetail } from "../../components/preview/types";
/// A file's preview and details (FilePreview.swift), shared with the files pages.
export type FilePreview = Preview;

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
