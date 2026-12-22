// Formatting shared by every page, in step with the server's own (Web.size, Web.relative).

export function size(bytes: number): string {
  if (bytes === 0) return "0 bytes";
  const units = ["bytes", "KB", "MB", "GB", "TB", "PB"];
  let value = bytes;
  let unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000;
    unit += 1;
  }
  if (unit === 0) return `${bytes} ${bytes === 1 ? "byte" : "bytes"}`;
  const digits = value < 10 ? 1 : 0;
  return `${value.toFixed(digits).replace(/\.0$/, "")} ${units[unit]}`;
}

export function date(value: string | Date): string {
  return new Date(value).toLocaleString("en-US", { dateStyle: "medium", timeStyle: "short" });
}

export function day(value: string | Date): string {
  return new Date(value).toLocaleDateString("en-US", { dateStyle: "medium" });
}

/// "just now", "5 minutes ago", "3 hours ago", "2 days ago", then the day.
export function relative(value: string | Date, now = new Date()): string {
  const seconds = Math.floor((now.getTime() - new Date(value).getTime()) / 1000);
  const ago = (n: number, unit: string) => `${n} ${unit}${n === 1 ? "" : "s"} ago`;
  if (seconds < 60) return "just now";
  if (seconds < 3600) return ago(Math.floor(seconds / 60), "minute");
  if (seconds < 86400) return ago(Math.floor(seconds / 3600), "hour");
  if (seconds < 7 * 86400) return ago(Math.floor(seconds / 86400), "day");
  return "on " + day(value);
}

export function initials(name: string): string {
  const letters = name.split(" ").filter(Boolean).slice(0, 2).map((part) => part[0]);
  return letters.length ? letters.join("").toUpperCase() : "?";
}

/// Only same-site paths, so a `next` parameter can't bounce people elsewhere.
export function safeNext(next: string | null | undefined, fallback = "/browse"): string {
  // Browsers drop control characters, so "/<tab>/elsewhere.com" would lead away.
  // eslint-disable-next-line no-control-regex
  if (!next || !next.startsWith("/") || next.startsWith("//") || /[\\\u0000-\u001f]/.test(next)) return fallback;
  return next;
}

/// Whether the server answers this path itself, with a file, rather than a page of this app:
/// going there takes a real page load.
export function isServerPath(path: string): boolean {
  return /^\/(download|view|thumb|peaks)\/|^\/files\/[^/]+\/(download|zip|view)\b|^\/server\/move\/file\b/.test(path);
}
