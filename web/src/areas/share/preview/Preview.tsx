import { useEffect, useRef, useState } from "react";
import type { FilePreview } from "../types";
import { clock, onMetadata } from "./media";
import { setupPlayer } from "./player";

const unsupported = "Your browser can’t play or show this file. Download it to open it on your device.";

/// The measurements only the browser can make, by probe name: "dimensions", "duration".
export type Probes = Record<string, string>;

/// A file's preview: image, player, PDF, Markdown or text, or the placeholder for files the
/// browser can't draw (also when it turns out it can't after all: HEIC in Chrome, MKV, ...).
export function Preview({ preview, onProbe }: { preview: FilePreview; onProbe: (probe: string, value: string) => void }) {
  const [failed, setFailed] = useState(false);
  const kind = failed ? "none" : preview.kind;
  return (
    <div className={`stage stage-${kind}`}>
      {kind === "image" && <StageImage preview={preview} onProbe={onProbe} onFail={() => setFailed(true)} />}
      {(kind === "video" || kind === "audio") && <Player preview={preview} onProbe={onProbe} onFail={() => setFailed(true)} />}
      {kind === "pdf" && <iframe className="stage-pdf" src={`${preview.inlineHref}#view=FitH`} title={preview.name} />}
      {kind === "markdown" && <Markdown preview={preview} />}
      {kind === "text" && (
        <div className="stage-text">
          <pre>{preview.text}</pre>
          {preview.textTruncated && <p className="stage-note">Showing the start of this file. Download it to see the rest.</p>}
        </div>
      )}
      <div className="placeholder" hidden={kind !== "none"}>
        <div className="file-glyph" aria-hidden="true"><span>{preview.ext}</span></div>
        <strong>{preview.name}</strong>
        <span className="muted">{preview.kindLabel} · {preview.size}</span>
        <p className="muted small">{failed ? unsupported : "This kind of file can’t be shown in the browser."}</p>
        {preview.downloadHref
          ? <a className="button primary" href={preview.downloadHref}>Download</a>
          : <p className="muted small">The owner turned off downloads for this link.</p>}
      </div>
    </div>
  );
}

interface StageProps {
  preview: FilePreview;
  onProbe: (probe: string, value: string) => void;
  onFail: () => void;
}

function StageImage({ preview, onProbe, onFail }: StageProps) {
  const ref = useRef<HTMLImageElement>(null);
  useEffect(() => {
    const image = ref.current;
    if (!image?.complete) return;
    if (image.naturalWidth) onProbe("dimensions", `${image.naturalWidth} × ${image.naturalHeight}`);
    else onFail();
  }, [onProbe, onFail]);
  return (
    <img ref={ref} className="stage-image" src={preview.inlineHref} alt={preview.name} onError={onFail}
      onLoad={(event) => onProbe("dimensions", `${event.currentTarget.naturalWidth} × ${event.currentTarget.naturalHeight}`)} />
  );
}

function Player({ preview, onProbe, onFail }: StageProps) {
  const ref = useRef<HTMLDivElement>(null);
  const isVideo = preview.kind === "video";
  useEffect(() => {
    const player = ref.current;
    const media = player?.querySelector<HTMLMediaElement>("video, audio");
    if (!player || !media) return;
    const teardown = setupPlayer(player);
    const controller = new AbortController();
    onMetadata(media, () => {
      onProbe("duration", clock(media.duration));
      // A video file that only carries sound (or a codec the browser can't decode) has no picture.
      if (media instanceof HTMLVideoElement) {
        if (media.videoWidth) onProbe("dimensions", `${media.videoWidth} × ${media.videoHeight}`);
        player.style.setProperty("--ratio", media.videoWidth ? `${media.videoWidth} / ${media.videoHeight}` : "16 / 9");
      }
    }, controller.signal);
    media.addEventListener("error", onFail, { signal: controller.signal });
    if (media.error) onFail();
    return () => { controller.abort(); teardown(); };
  }, [onProbe, onFail]);

  if (isVideo) {
    return (
      <div className="player player-video" tabIndex={0} aria-label="Video player" ref={ref}>
        <video src={preview.inlineHref} preload="metadata" playsInline />
      </div>
    );
  }
  return (
    <div className="player player-audio" tabIndex={0} aria-label="Audio player" ref={ref}>
      <div className="audio-head">
        <div className="audio-cover" aria-hidden="true">
          <svg viewBox="0 0 24 24"><path d="M9 18V5l12-2v13" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" /><circle cx="6" cy="18" r="3" fill="none" stroke="currentColor" strokeWidth="1.8" /><circle cx="18" cy="16" r="3" fill="none" stroke="currentColor" strokeWidth="1.8" /></svg>
        </div>
        <div className="audio-title"><strong>{preview.name}</strong><span>{preview.kindLabel} · {preview.size}</span></div>
      </div>
      <audio src={preview.inlineHref} preload="metadata" data-peaks={preview.peaksHref} data-bytes={preview.bytes} />
    </div>
  );
}

/// Markdown: the rendered page first, the source a click away.
function Markdown({ preview }: { preview: FilePreview }) {
  const [mode, setMode] = useState<"preview" | "source">("preview");
  return (
    <div className="stage-text stage-markdown" data-mode={mode}>
      <div className="md-bar">
        <div className="segmented" role="group" aria-label="Show">
          <button type="button" aria-pressed={mode === "preview"} onClick={() => setMode("preview")}>Preview</button>
          <button type="button" aria-pressed={mode === "source"} onClick={() => setMode("source")}>Source</button>
        </div>
      </div>
      {/* The server renders Markdown to safe HTML (MarkdownHTML.swift). */}
      <article className="markdown" dangerouslySetInnerHTML={{ __html: preview.html ?? "" }} />
      <pre className="md-source">{preview.text}</pre>
      {preview.textTruncated && <p className="stage-note">Showing the start of this file. Download it to see the rest.</p>}
    </div>
  );
}

/// The file's details, with the rows only the browser can measure shown once it has.
export function FileDetails({ preview, probes }: { preview: FilePreview; probes: Probes }) {
  return (
    <dl className="file-details">
      {preview.details.map((detail) => {
        const value = detail.probe ? probes[detail.probe] : detail.value;
        if (detail.probe && !value) return null;
        return <div key={detail.label}><dt>{detail.label}</dt><dd>{value}</dd></div>;
      })}
    </dl>
  );
}
