// What the server sends for a file the browser can show (FilePreview.swift), on the files
// pages and share links alike.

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
