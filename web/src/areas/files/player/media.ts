// Small helpers for <audio> and <video>.

/// Runs `handler` once the media knows its duration and size, straight away if it already
/// does: a small file can finish loading its metadata before the page's code runs.
export function onMetadata(media: HTMLMediaElement, handler: () => void, signal?: AbortSignal) {
  media.addEventListener("loadedmetadata", handler, { signal });
  if (media.readyState >= HTMLMediaElement.HAVE_METADATA) handler();
}

/// A time as the players show it: "4:07", or "1:02:09" past the hour.
export function clock(seconds: number): string {
  if (!Number.isFinite(seconds)) return "0:00";
  const s = Math.floor(seconds % 60).toString().padStart(2, "0");
  const m = Math.floor(seconds / 60) % 60;
  const h = Math.floor(seconds / 3600);
  return h ? `${h}:${m.toString().padStart(2, "0")}:${s}` : `${m}:${s}`;
}
