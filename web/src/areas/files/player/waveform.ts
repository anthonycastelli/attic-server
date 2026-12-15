// The audio player's seek bar: the file's waveform, like an audio region in a DAW. Played
// sound takes the accent colour, a playhead glides with the audio, and a click or drag
// anywhere seeks. Without a waveform it's a plain bar. The canvas takes its colours from
// hidden swatches styled in player.css, so they follow the theme.
import { clock } from "./media";
import { loadPeaks } from "./peaks";

export interface Wave {
  element: HTMLDivElement;
  times: HTMLDivElement;
  /// Called by the player as the media moves, with how much of it is buffered (0...1).
  update: (bufferedFraction?: number) => void;
  animate: () => void;
  stop: () => void;
}

/// Makes the seek bar for an <audio>. Everything it listens to stops when `signal` aborts.
export function createWave(media: HTMLMediaElement, peaksHref: string | undefined, bytes: number, signal: AbortSignal): Wave {
  const element = document.createElement("div");
  element.className = "wave is-loading";
  element.tabIndex = 0;
  element.setAttribute("role", "slider");
  element.setAttribute("aria-label", "Seek");
  element.setAttribute("aria-valuemin", "0");
  element.innerHTML = `<canvas aria-hidden="true"></canvas><span class="wave-tip" aria-hidden="true" hidden></span>`
    + ["played", "rest", "head", "hover", "tint"].map((name) => `<i class="wave-swatch" data-swatch="${name}"></i>`).join("");
  const times = document.createElement("div");
  times.className = "wave-times";
  times.innerHTML = `<span class="pc-time" data-time>0:00</span><span class="pc-time" data-duration>0:00</span>`;
  const canvas = element.querySelector("canvas")!;
  const context = canvas.getContext("2d")!;
  const tip = element.querySelector<HTMLSpanElement>(".wave-tip")!;
  const on = <K extends keyof HTMLElementEventMap>(target: HTMLElement, type: K, handler: (event: HTMLElementEventMap[K]) => void) =>
    target.addEventListener(type, handler, { signal });

  let peaks: number[] | null = null; // 0...1, normalised to the loudest moment
  let mode: "loading" | "wave" | "flat" = "loading";
  const colors: Record<string, string> = {};
  let buffered = 0;
  let hoverX: number | null = null;
  let dragging = false;
  let frame = 0;
  let anchor = { media: 0, clock: 0 };

  const total = () => (Number.isFinite(media.duration) ? media.duration : 0);

  // ---------- Time ----------

  // Between the media's own (coarse) time updates, move on by the wall clock.
  function position() {
    const now = performance.now();
    const current = media.currentTime;
    if (current !== anchor.media || media.paused || dragging) anchor = { media: current, clock: now };
    if (media.paused || media.ended || dragging || media.readyState < 3) return current;
    const ahead = ((now - anchor.clock) / 1000) * media.playbackRate;
    return Math.min(current + Math.min(ahead, 0.5), total() || current);
  }

  function seekTo(seconds: number) {
    if (!total()) return;
    media.currentTime = Math.min(total(), Math.max(0, seconds));
    anchor = { media: media.currentTime, clock: performance.now() };
    update();
  }

  function timeAt(clientX: number) {
    const box = element.getBoundingClientRect();
    const fraction = Math.min(1, Math.max(0, (clientX - box.left) / box.width));
    return { fraction, x: fraction * box.width, seconds: fraction * total() };
  }

  // ---------- Drawing ----------

  function readColors() {
    for (const swatch of element.querySelectorAll<HTMLElement>("[data-swatch]")) {
      colors[swatch.dataset.swatch!] = getComputedStyle(swatch).color;
    }
  }

  function size() {
    const ratio = window.devicePixelRatio || 1;
    const width = Math.max(1, Math.round(element.clientWidth * ratio));
    const height = Math.max(1, Math.round(element.clientHeight * ratio));
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    return ratio;
  }

  // One amplitude per device-pixel column: the loudest peak it covers, or a blend
  // between neighbours when the file is short and there are fewer peaks than pixels.
  let columnCache: { width: number; peaks: number[]; values: Float32Array } | null = null;
  function columns(width: number, peaks: number[]) {
    if (columnCache?.width === width && columnCache.peaks === peaks) return columnCache.values;
    const values = new Float32Array(width);
    const n = peaks.length;
    for (let x = 0; x < width; x++) {
      if (n >= width) {
        const start = Math.floor((x * n) / width);
        const end = Math.max(start + 1, Math.floor(((x + 1) * n) / width));
        let loudest = 0;
        for (let i = start; i < end; i++) loudest = Math.max(loudest, peaks[i]);
        values[x] = loudest;
      } else {
        const at = ((x + 0.5) * n) / width - 0.5;
        const i = Math.max(0, Math.floor(at));
        const next = Math.min(n - 1, i + 1);
        const t = Math.min(1, Math.max(0, at - i));
        values[x] = peaks[i] * (1 - t) + peaks[next] * t;
      }
    }
    columnCache = { width, peaks, values };
    return values;
  }

  function draw() {
    const ratio = size();
    const { width, height } = canvas;
    const length = total();
    const playX = length ? Math.round((position() / length) * width) : 0;
    context.clearRect(0, 0, width, height);
    if (mode === "wave" && peaks) drawWave(ratio, width, height, playX, peaks);
    else drawBar(ratio, width, height, playX);
    if (hoverX !== null && !dragging) {
      context.fillStyle = colors.hover;
      context.fillRect(Math.round(hoverX * ratio) - Math.floor(ratio / 2), 0, Math.max(1, Math.round(ratio)), height);
    }
    drawPlayhead(ratio, width, height, playX, length);
  }

  // The waveform, with the played part of the region tinted, as in a DAW.
  function drawWave(ratio: number, width: number, height: number, playX: number, peaks: number[]) {
    const middle = height / 2;
    const values = columns(width, peaks);
    const reach = middle - 1.5 * ratio;
    const outline = new Path2D();
    outline.moveTo(0, middle);
    for (let x = 0; x < width; x++) outline.lineTo(x + 0.5, middle - Math.max(0.5 * ratio, values[x] * reach));
    for (let x = width - 1; x >= 0; x--) outline.lineTo(x + 0.5, middle + Math.max(0.5 * ratio, values[x] * reach));
    outline.closePath();
    context.fillStyle = colors.tint;
    context.fillRect(0, 0, playX, height);
    const fillBetween = (from: number, to: number, color: string) => {
      context.save();
      context.beginPath();
      context.rect(from, 0, to - from, height);
      context.clip();
      context.fillStyle = color;
      context.fill(outline);
      context.restore();
    };
    fillBetween(0, playX, colors.played);
    fillBetween(playX, width, colors.rest);
  }

  // Loading, or no waveform to be had: a plain rounded bar.
  function drawBar(ratio: number, width: number, height: number, playX: number) {
    const middle = height / 2;
    const thickness = 4 * ratio;
    const bar = (from: number, to: number, color: string) => {
      if (to <= from) return;
      context.fillStyle = color;
      context.beginPath();
      context.roundRect(from, middle - thickness / 2, to - from, thickness, thickness / 2);
      context.fill();
    };
    bar(0, width, colors.rest);
    if (mode === "flat") bar(0, Math.round(buffered * width), colors.hover);
    bar(0, playX, colors.played);
  }

  // The playhead: a line the full height with a small cap, or a knob on the plain bar.
  function drawPlayhead(ratio: number, width: number, height: number, playX: number, length: number) {
    context.fillStyle = colors.head;
    if (mode === "wave") {
      const line = Math.max(1, Math.round(1.5 * ratio));
      const x = Math.min(width - line, Math.max(0, playX - Math.floor(line / 2)));
      context.fillRect(x, 0, line, height);
      const cap = 5 * ratio;
      const center = Math.min(width - cap, Math.max(cap, playX));
      context.beginPath();
      context.moveTo(center - cap, 0);
      context.lineTo(center + cap, 0);
      context.lineTo(center, cap * 1.1);
      context.closePath();
      context.fill();
    } else if (mode === "flat" && length) {
      const knob = 6 * ratio;
      context.beginPath();
      context.arc(Math.min(width - knob, Math.max(knob, playX)), height / 2, knob, 0, Math.PI * 2);
      context.fill();
    }
  }

  function tick() {
    frame = 0;
    if (signal.aborted) return;
    draw();
    if (!media.paused && !media.ended) frame = requestAnimationFrame(tick);
  }

  function animate() {
    if (!frame && !signal.aborted) frame = requestAnimationFrame(tick);
  }

  function update(bufferedFraction = buffered) {
    buffered = bufferedFraction;
    const length = total();
    element.setAttribute("aria-valuemax", String(Math.round(length)));
    element.setAttribute("aria-valuenow", String(Math.round(media.currentTime)));
    element.setAttribute("aria-valuetext", `${clock(media.currentTime)} of ${clock(length)}`);
    if (media.paused || media.ended || dragging) draw();
    else animate();
  }

  // ---------- Pointer and keyboard ----------

  function showTip(clientX: number) {
    const { x, seconds } = timeAt(clientX);
    hoverX = x;
    if (!total()) { tip.hidden = true; return; }
    tip.textContent = clock(seconds);
    tip.hidden = false;
    const half = tip.offsetWidth / 2;
    tip.style.left = `${Math.min(element.clientWidth - half, Math.max(half, x))}px`;
  }

  function hideTip() {
    hoverX = null;
    tip.hidden = true;
  }

  function stopDragging() {
    dragging = false;
    element.classList.remove("is-dragging");
    draw();
  }

  on(element, "pointerdown", (event) => {
    if (event.button !== 0 || !total()) return;
    dragging = true;
    element.setPointerCapture(event.pointerId);
    element.classList.add("is-dragging");
    seekTo(timeAt(event.clientX).seconds);
    showTip(event.clientX);
    event.preventDefault();
    element.focus({ preventScroll: true });
  });
  on(element, "pointermove", (event) => {
    if (event.pointerType === "touch" && !dragging) return;
    showTip(event.clientX);
    if (dragging) seekTo(timeAt(event.clientX).seconds);
    else draw();
  });
  on(element, "pointerup", stopDragging);
  on(element, "pointercancel", stopDragging);
  on(element, "pointerleave", () => {
    if (dragging) return;
    hideTip();
    draw();
  });
  on(element, "lostpointercapture", () => {
    if (!element.matches(":hover")) hideTip();
    stopDragging();
  });

  on(element, "keydown", (event) => {
    const length = total();
    if (!length) return;
    const step = event.shiftKey ? 1 : 5;
    const targets: Record<string, number> = {
      ArrowLeft: media.currentTime - step, ArrowDown: media.currentTime - step,
      ArrowRight: media.currentTime + step, ArrowUp: media.currentTime + step,
      PageDown: media.currentTime - length / 10, PageUp: media.currentTime + length / 10,
      Home: 0, End: length,
    };
    const target = targets[event.key];
    if (target === undefined) return;
    event.preventDefault();
    event.stopPropagation();
    seekTo(target);
  });

  // ---------- Theme, size and the peaks arriving ----------

  const repaint = () => { if (!signal.aborted) { readColors(); draw(); } };
  const resize = new ResizeObserver(() => draw());
  resize.observe(element);
  const theme = new MutationObserver(repaint);
  theme.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme", "class"] });
  window.matchMedia("(prefers-color-scheme: dark)").addEventListener?.("change", repaint, { signal });
  // Let the element settle into the page before reading its colours.
  requestAnimationFrame(repaint);

  void loadPeaks(media, peaksHref, bytes).then((values) => {
    if (signal.aborted) return;
    if (values) {
      const loudest = values.reduce((a, b) => Math.max(a, b), 0);
      const scale = 1 / Math.max(loudest, 0.1);
      peaks = values.map((value) => Math.min(1, value * scale));
      mode = "wave";
    } else {
      mode = "flat";
    }
    element.classList.remove("is-loading");
    element.classList.add(mode === "wave" ? "is-wave" : "is-flat");
    repaint();
  });

  const stop = () => {
    resize.disconnect();
    theme.disconnect();
    if (frame) cancelAnimationFrame(frame);
    frame = 0;
  };
  return { element, times, update, animate, stop };
}
