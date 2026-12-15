import { useEffect, useRef, useState } from "react";
import { clock, onMetadata } from "./player/media";
import { setupPlayer } from "./player/player";
import type { Preview as PreviewData, PreviewDetail } from "./types";

const unsupported = "Your browser can’t play or show this file. Download it to open it on your device.";
const noPreview = "This kind of file can’t be shown in the browser.";

/// Details only the browser can measure once it has the file: "dimensions" and "duration".
export type Probes = Record<string, string>;

/// A file's preview: the image, the players, the PDF, text or Markdown, or a placeholder
/// when the browser can't draw the file (after all: HEIC in Chrome, MKV, ...).
export function Preview({ preview, onProbe }: { preview: PreviewData; onProbe: (probe: string, value: string) => void }) {
  const [failed, setFailed] = useState(false);
  useEffect(() => setFailed(false), [preview.inlineHref]);
  const kind = failed ? "none" : preview.kind;
  return (
    <div className={`stage stage-${kind}`} data-stage>
      {kind === "image" && <ImageStage preview={preview} onProbe={onProbe} onFail={() => setFailed(true)} />}
      {(kind === "video" || kind === "audio") && <MediaStage preview={preview} onProbe={onProbe} onFail={() => setFailed(true)} />}
      {kind === "pdf" && <iframe className="stage-pdf" src={`${preview.inlineHref}#view=FitH`} title={preview.name} data-media />}
      {kind === "markdown" && <MarkdownStage preview={preview} />}
      {kind === "text" && (
        <div className="stage-text">
          <pre>{preview.text}</pre>
          {preview.textTruncated && <p className="stage-note">Showing the start of this file. Download it to see the rest.</p>}
        </div>
      )}
      <div className="placeholder" data-placeholder hidden={kind !== "none"}>
        <div className="file-glyph" aria-hidden="true"><span>{preview.ext}</span></div>
        <strong>{preview.name}</strong>
        <span className="muted">{preview.kindLabel} · {preview.size}</span>
        <p className="muted small" data-placeholder-reason>{failed ? unsupported : noPreview}</p>
        {preview.downloadHref
          ? <a className="button primary" href={preview.downloadHref}>Download</a>
          : <p className="muted small">The owner turned off downloads for this link.</p>}
      </div>
    </div>
  );
}

function ImageStage({ preview, onProbe, onFail }: { preview: PreviewData; onProbe: (probe: string, value: string) => void; onFail: () => void }) {
  const ref = useRef<HTMLImageElement>(null);
  useEffect(() => {
    const image = ref.current;
    if (image?.complete) {
      if (image.naturalWidth) onProbe("dimensions", `${image.naturalWidth} × ${image.naturalHeight}`);
      else onFail();
    }
    // Only on mount: load and error below handle the rest.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  return (
    <img ref={ref} className="stage-image" src={preview.inlineHref} alt={preview.name} data-media
      onLoad={(event) => onProbe("dimensions", `${event.currentTarget.naturalWidth} × ${event.currentTarget.naturalHeight}`)}
      onError={onFail} />
  );
}

function MediaStage({ preview, onProbe, onFail }: { preview: PreviewData; onProbe: (probe: string, value: string) => void; onFail: () => void }) {
  const ref = useRef<HTMLDivElement>(null);
  const isVideo = preview.kind === "video";
  const probe = useRef(onProbe);
  probe.current = onProbe;
  const fail = useRef(onFail);
  fail.current = onFail;

  useEffect(() => {
    const player = ref.current;
    const media = player?.querySelector<HTMLMediaElement>("video, audio");
    if (!player || !media) return;
    const teardown = setupPlayer(player, preview.peaksHref, preview.bytes);
    const abort = new AbortController();
    onMetadata(media, () => {
      probe.current("duration", clock(media.duration));
      // A video file that only carries sound (or a codec the browser can't decode) has no picture.
      if (media instanceof HTMLVideoElement) {
        if (media.videoWidth) probe.current("dimensions", `${media.videoWidth} × ${media.videoHeight}`);
        player.style.setProperty("--ratio", media.videoWidth ? `${media.videoWidth} / ${media.videoHeight}` : "16 / 9");
      }
    }, abort.signal);
    media.addEventListener("error", () => fail.current(), { signal: abort.signal });
    if (media.error) fail.current();
    return () => { abort.abort(); teardown(); };
  }, [preview.inlineHref, preview.peaksHref, preview.bytes]);

  if (isVideo) {
    return (
      <div ref={ref} className="player player-video" data-player="video" tabIndex={0} aria-label="Video player">
        <video src={preview.inlineHref} preload="metadata" playsInline data-media />
      </div>
    );
  }
  return (
    <div ref={ref} className="player player-audio" data-player="audio" tabIndex={0} aria-label="Audio player">
      <div className="audio-head">
        <div className="audio-cover" aria-hidden="true">
          <svg viewBox="0 0 24 24"><path d="M9 18V5l12-2v13" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" /><circle cx="6" cy="18" r="3" fill="none" stroke="currentColor" strokeWidth="1.8" /><circle cx="18" cy="16" r="3" fill="none" stroke="currentColor" strokeWidth="1.8" /></svg>
        </div>
        <div className="audio-title"><strong>{preview.name}</strong><span>{preview.kindLabel} · {preview.size}</span></div>
      </div>
      <audio src={preview.inlineHref} preload="metadata" data-media />
    </div>
  );
}

/// Markdown: the rendered page first (the server's sanitised HTML), the source a click away.
function MarkdownStage({ preview }: { preview: PreviewData }) {
  const [mode, setMode] = useState<"preview" | "source">("preview");
  return (
    <div className="stage-text stage-markdown" data-markdown data-mode={mode}>
      <div className="md-bar">
        <div className="segmented" role="group" aria-label="Show">
          <button type="button" aria-pressed={mode === "preview"} onClick={() => setMode("preview")}>Preview</button>
          <button type="button" aria-pressed={mode === "source"} onClick={() => setMode("source")}>Source</button>
        </div>
      </div>
      <article className="markdown" dangerouslySetInnerHTML={{ __html: preview.html ?? "" }} />
      <pre className="md-source">{preview.text}</pre>
      {preview.textTruncated && <p className="stage-note">Showing the start of this file. Download it to see the rest.</p>}
    </div>
  );
}

/// The file's details, with the rows only the browser can measure filled in once it has.
export function FileDetails({ details, probes }: { details: PreviewDetail[]; probes: Probes }) {
  return (
    <dl className="file-details">
      {details.map((detail) => {
        const value = detail.probe ? probes[detail.probe] : detail.value;
        if (detail.probe && !value) return null;
        return <div key={detail.label}><dt>{detail.label}</dt><dd>{value}</dd></div>;
      })}
    </dl>
  );
}
