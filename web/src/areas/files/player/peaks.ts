// The loudness of an audio file over time, for drawing its waveform. The server measures
// the peaks once (ffmpeg) and caches them; without that, a small file is decoded here.

const decodeLimit = 40 * 1024 * 1024;
const peakColumns = 2000;

/// Peaks from 0 to 1, or null when there's no waveform to be had.
export async function loadPeaks(media: HTMLMediaElement, peaksHref: string | undefined, bytes: number): Promise<number[] | null> {
  return (await fromServer(peaksHref)) ?? (await decodeHere(media, bytes));
}

async function fromServer(href: string | undefined): Promise<number[] | null> {
  if (!href) return null;
  try {
    const response = await fetch(href, { credentials: "same-origin" });
    if (!response.ok) return null;
    const body = await response.json();
    if (Array.isArray(body.peaks) && body.peaks.length) return body.peaks.map((value: number) => value / 255);
  } catch {
    // No server peaks: decode here instead.
  }
  return null;
}

type AudioContextClass = typeof OfflineAudioContext;

async function decodeHere(media: HTMLMediaElement, bytes: number): Promise<number[] | null> {
  const Context: AudioContextClass | undefined = window.OfflineAudioContext
    ?? (window as unknown as { webkitOfflineAudioContext?: AudioContextClass }).webkitOfflineAudioContext;
  if (!Context || !bytes || bytes > decodeLimit) return null;
  try {
    const data = await (await fetch(media.currentSrc || media.src, { credentials: "same-origin" })).arrayBuffer();
    const audio = await new Promise<AudioBuffer>((resolve, reject) => {
      const result = new Context(1, 1, 44100).decodeAudioData(data, resolve, reject);
      result?.catch?.(reject);
    });
    const channels = Array.from({ length: audio.numberOfChannels }, (_, i) => audio.getChannelData(i));
    const count = Math.min(peakColumns, audio.length);
    const peaks = new Array<number>(count).fill(0);
    for (let column = 0; column < count; column++) {
      const start = Math.floor((column * audio.length) / count);
      const end = Math.max(start + 1, Math.floor(((column + 1) * audio.length) / count));
      let loudest = 0;
      for (const channel of channels) {
        for (let i = start; i < end; i++) loudest = Math.max(loudest, Math.abs(channel[i]));
      }
      peaks[column] = Math.min(1, loudest);
    }
    return peaks;
  } catch {
    return null;
  }
}
