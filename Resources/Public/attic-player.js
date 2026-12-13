// File previews: the audio and video players, the placeholder for files the browser can't
// draw, and the details (dimensions, duration) only the browser can measure.
(() => {
  const icons = {
    play: '<path d="M8 5.5v13a1 1 0 0 0 1.5.86l10.5-6.5a1 1 0 0 0 0-1.72L9.5 4.64A1 1 0 0 0 8 5.5Z" fill="currentColor"/>',
    pause: '<rect x="6.5" y="5" width="4" height="14" rx="1.2" fill="currentColor"/><rect x="13.5" y="5" width="4" height="14" rx="1.2" fill="currentColor"/>',
    volume: '<path d="M4 9.5v5h3.5L12 18.5v-13L7.5 9.5H4Z" fill="currentColor"/><path d="M15.5 9a4 4 0 0 1 0 6M18 6.5a7.5 7.5 0 0 1 0 11" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
    muted: '<path d="M4 9.5v5h3.5L12 18.5v-13L7.5 9.5H4Z" fill="currentColor"/><path d="m16 9.5 5 5m0-5-5 5" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
    pip: '<rect x="3" y="5" width="18" height="14" rx="2" fill="none" stroke="currentColor" stroke-width="1.8"/><rect x="11.5" y="11" width="7" height="5.5" rx="1" fill="currentColor"/>',
    fullscreen: '<path d="M4 9V5.5A1.5 1.5 0 0 1 5.5 4H9M15 4h3.5A1.5 1.5 0 0 1 20 5.5V9M20 15v3.5a1.5 1.5 0 0 1-1.5 1.5H15M9 20H5.5A1.5 1.5 0 0 1 4 18.5V15" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
    exitFullscreen: '<path d="M9 4v3.5A1.5 1.5 0 0 1 7.5 9H4M20 9h-3.5A1.5 1.5 0 0 1 15 7.5V4M15 20v-3.5a1.5 1.5 0 0 1 1.5-1.5H20M4 15h3.5A1.5 1.5 0 0 1 9 16.5V20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
    back: '<path d="M12 4a8 8 0 1 1-6.93 4" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/><path d="M14.5 1.5 12 4l2.5 2.5" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/><text x="12" y="15.3" text-anchor="middle" font-size="7" font-weight="700" font-family="inherit" fill="currentColor">10</text>',
    forward: '<path d="M12 4a8 8 0 1 0 6.93 4" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/><path d="M9.5 1.5 12 4 9.5 6.5" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/><text x="12" y="15.3" text-anchor="middle" font-size="7" font-weight="700" font-family="inherit" fill="currentColor">10</text>',
  };
  const svg = (name) => `<svg viewBox="0 0 24 24" aria-hidden="true">${icons[name]}</svg>`;
  const speeds = [1, 1.25, 1.5, 2, 0.5, 0.75];

  function clock(seconds) {
    if (!Number.isFinite(seconds)) return "0:00";
    const s = Math.floor(seconds % 60).toString().padStart(2, "0");
    const m = Math.floor(seconds / 60) % 60;
    const h = Math.floor(seconds / 3600);
    return h ? `${h}:${m.toString().padStart(2, "0")}:${s}` : `${m}:${s}`;
  }

  function button(name, label, extra = "") {
    return `<button type="button" class="pc ${extra}" data-control="${name}" aria-label="${label}" title="${label}">${svg(name === "mute" ? "volume" : name)}</button>`;
  }

  function supportsPiP(video) {
    if (document.pictureInPictureEnabled && !video.disablePictureInPicture) return true;
    return typeof video.webkitSupportsPresentationMode === "function" && video.webkitSupportsPresentationMode("picture-in-picture");
  }

  // The audio player's seek bar: the file's waveform, like an audio region in a DAW. The
  // server measures the peaks once (ffmpeg) and caches them; without that, a small file is
  // decoded here, and anything else gets a plain bar. Played sound takes the accent colour,
  // a playhead glides with the audio, and a click or drag anywhere seeks.
  const decodeLimit = 40 * 1024 * 1024;
  const peakColumns = 2000;

  async function loadPeaks(media) {
    if (media.dataset.peaks) {
      try {
        const response = await fetch(media.dataset.peaks, { credentials: "same-origin" });
        if (response.ok) {
          const body = await response.json();
          if (Array.isArray(body.peaks) && body.peaks.length) return body.peaks.map((value) => value / 255);
        }
      } catch {}
    }
    const bytes = Number(media.dataset.bytes);
    const Context = window.OfflineAudioContext || window.webkitOfflineAudioContext;
    if (!Context || !bytes || bytes > decodeLimit) return null;
    try {
      const data = await (await fetch(media.currentSrc || media.src, { credentials: "same-origin" })).arrayBuffer();
      const audio = await new Promise((resolve, reject) => {
        const result = new Context(1, 1, 44100).decodeAudioData(data, resolve, reject);
        result?.catch?.(reject);
      });
      const channels = Array.from({ length: audio.numberOfChannels }, (_, i) => audio.getChannelData(i));
      const count = Math.min(peakColumns, audio.length);
      const peaks = new Array(count).fill(0);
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

  function createWave(media) {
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
    const canvas = element.querySelector("canvas");
    const context = canvas.getContext("2d");
    const tip = element.querySelector(".wave-tip");

    let peaks = null; // 0...1, normalised to the loudest moment
    let mode = "loading"; // loading, wave or flat
    let colors = {};
    let buffered = 0;
    let hoverX = null;
    let dragging = false;
    let frame = 0;
    let anchor = { media: 0, clock: 0 };

    const total = () => (Number.isFinite(media.duration) ? media.duration : 0);

    // Between the media's own (coarse) time updates, move on by the wall clock.
    function position() {
      const now = performance.now();
      const current = media.currentTime;
      if (current !== anchor.media || media.paused || dragging) anchor = { media: current, clock: now };
      if (media.paused || media.ended || dragging || media.readyState < 3) return current;
      const ahead = ((now - anchor.clock) / 1000) * media.playbackRate;
      return Math.min(current + Math.min(ahead, 0.5), total() || current);
    }

    function readColors() {
      for (const swatch of element.querySelectorAll("[data-swatch]")) {
        colors[swatch.dataset.swatch] = getComputedStyle(swatch).color;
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
    let columnCache = null;
    function columns(width) {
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
      const time = position();
      const length = total();
      const playX = length ? Math.round((time / length) * width) : 0;
      context.clearRect(0, 0, width, height);
      const middle = height / 2;

      if (mode === "wave") {
        const values = columns(width);
        const reach = middle - 1.5 * ratio;
        const outline = new Path2D();
        outline.moveTo(0, middle);
        for (let x = 0; x < width; x++) outline.lineTo(x + 0.5, middle - Math.max(0.5 * ratio, values[x] * reach));
        for (let x = width - 1; x >= 0; x--) outline.lineTo(x + 0.5, middle + Math.max(0.5 * ratio, values[x] * reach));
        outline.closePath();
        // The played part of the region is tinted, as in a DAW.
        context.fillStyle = colors.tint;
        context.fillRect(0, 0, playX, height);
        context.save();
        context.beginPath();
        context.rect(0, 0, playX, height);
        context.clip();
        context.fillStyle = colors.played;
        context.fill(outline);
        context.restore();
        context.save();
        context.beginPath();
        context.rect(playX, 0, width - playX, height);
        context.clip();
        context.fillStyle = colors.rest;
        context.fill(outline);
        context.restore();
      } else {
        // Loading, or no waveform to be had: a plain rounded bar.
        const thickness = 4 * ratio;
        const bar = (from, to, color) => {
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

      if (hoverX !== null && !dragging) {
        context.fillStyle = colors.hover;
        context.fillRect(Math.round(hoverX * ratio) - Math.floor(ratio / 2), 0, Math.max(1, Math.round(ratio)), height);
      }

      // The playhead: a line the full height with a small cap, or a knob on the plain bar.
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
        context.arc(Math.min(width - knob, Math.max(knob, playX)), middle, knob, 0, Math.PI * 2);
        context.fill();
      }
    }

    function tick() {
      frame = 0;
      draw();
      if (!media.paused && !media.ended) frame = requestAnimationFrame(tick);
    }

    function animate() {
      if (!frame) frame = requestAnimationFrame(tick);
    }

    function timeAt(clientX) {
      const box = element.getBoundingClientRect();
      const fraction = Math.min(1, Math.max(0, (clientX - box.left) / box.width));
      return { fraction, x: fraction * box.width, seconds: fraction * total() };
    }

    function showTip(clientX) {
      const { x, seconds } = timeAt(clientX);
      hoverX = x;
      if (!total()) { tip.hidden = true; return; }
      tip.textContent = clock(seconds);
      tip.hidden = false;
      const half = tip.offsetWidth / 2;
      tip.style.left = `${Math.min(element.clientWidth - half, Math.max(half, x))}px`;
    }

    function seekTo(seconds) {
      if (!total()) return;
      media.currentTime = Math.min(total(), Math.max(0, seconds));
      anchor = { media: media.currentTime, clock: performance.now() };
      update();
    }

    element.addEventListener("pointerdown", (event) => {
      if (event.button !== 0 || !total()) return;
      dragging = true;
      element.setPointerCapture(event.pointerId);
      element.classList.add("is-dragging");
      seekTo(timeAt(event.clientX).seconds);
      showTip(event.clientX);
      event.preventDefault();
      element.focus({ preventScroll: true });
    });
    element.addEventListener("pointermove", (event) => {
      if (event.pointerType === "touch" && !dragging) return;
      showTip(event.clientX);
      if (dragging) seekTo(timeAt(event.clientX).seconds);
      else draw();
    });
    const stop = () => {
      dragging = false;
      element.classList.remove("is-dragging");
      draw();
    };
    element.addEventListener("pointerup", stop);
    element.addEventListener("pointercancel", stop);
    element.addEventListener("pointerleave", () => {
      if (dragging) return;
      hoverX = null;
      tip.hidden = true;
      draw();
    });
    element.addEventListener("lostpointercapture", () => {
      if (!element.matches(":hover")) { hoverX = null; tip.hidden = true; }
      stop();
    });

    element.addEventListener("keydown", (event) => {
      const length = total();
      if (!length) return;
      const step = event.shiftKey ? 1 : 5;
      const target = {
        ArrowLeft: media.currentTime - step, ArrowDown: media.currentTime - step,
        ArrowRight: media.currentTime + step, ArrowUp: media.currentTime + step,
        PageDown: media.currentTime - length / 10, PageUp: media.currentTime + length / 10,
        Home: 0, End: length,
      }[event.key];
      if (target === undefined) return;
      event.preventDefault();
      event.stopPropagation();
      seekTo(target);
    });

    function update(bufferedFraction = buffered) {
      buffered = bufferedFraction;
      const length = total();
      element.setAttribute("aria-valuemax", String(Math.round(length)));
      element.setAttribute("aria-valuenow", String(Math.round(media.currentTime)));
      element.setAttribute("aria-valuetext", `${clock(media.currentTime)} of ${clock(length)}`);
      if (media.paused || media.ended || dragging) draw();
      else animate();
    }

    const repaint = () => { readColors(); draw(); };
    new ResizeObserver(() => draw()).observe(element);
    new MutationObserver(repaint).observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme", "class"] });
    window.matchMedia("(prefers-color-scheme: dark)").addEventListener?.("change", repaint);
    // Let the element settle into the page before reading its colours.
    requestAnimationFrame(repaint);

    loadPeaks(media).then((values) => {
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
      readColors();
      draw();
    });

    return { element, times, update, animate };
  }

  function setupPlayer(player) {
    const media = player.querySelector("video, audio");
    const isVideo = media.tagName === "VIDEO";
    const bar = document.createElement("div");
    bar.className = "player-controls";
    const speed = `<button type="button" class="pc pc-speed" data-control="speed" aria-label="Playback speed" title="Playback speed">1×</button>`;
    const volumeControl = `<div class="pc-volume">${button("mute", "Mute")}<input type="range" min="0" max="1" step="0.05" value="1" aria-label="Volume" data-volume></div>`;
    bar.innerHTML = isVideo ? [
      button("play", "Play", "pc-play"),
      `<span class="pc-time" data-time>0:00</span>`,
      `<input class="pc-seek" type="range" min="0" max="1000" step="1" value="0" aria-label="Seek" data-seek>`,
      `<span class="pc-time" data-duration>0:00</span>`,
      volumeControl,
      speed,
      supportsPiP(media) ? button("pip", "Picture in Picture") : "",
      button("fullscreen", "Full Screen"),
    ].join("") : [
      // Audio: the waveform is the seek bar, with the transport centred under it.
      `<div class="pc-group pc-left">${speed}</div>`,
      `<div class="pc-group pc-center">${button("back", "Back 10 seconds")}${button("play", "Play", "pc-play")}${button("forward", "Forward 10 seconds")}</div>`,
      `<div class="pc-group pc-right">${volumeControl}</div>`,
    ].join("");
    const wave = isVideo ? null : createWave(media);
    if (wave) player.append(wave.element, wave.times);
    player.append(bar);

    if (isVideo) {
      const big = document.createElement("button");
      big.type = "button";
      big.className = "player-big";
      big.setAttribute("aria-label", "Play");
      big.innerHTML = svg("play");
      big.addEventListener("click", () => toggle());
      player.append(big);
      media.addEventListener("click", () => toggle());
      media.addEventListener("dblclick", () => fullscreen());
    }

    const playButton = bar.querySelector("[data-control=play]");
    const seek = bar.querySelector("[data-seek]");
    const volume = bar.querySelector("[data-volume]");
    const muteButton = bar.querySelector("[data-control=mute]");
    const speedButton = bar.querySelector("[data-control=speed]");
    const time = player.querySelector("[data-time]");
    const duration = player.querySelector("[data-duration]");
    let scrubbing = false;

    const toggle = () => (media.paused || media.ended ? media.play() : media.pause());
    const skip = (seconds) => { media.currentTime = Math.min(Math.max(0, media.currentTime + seconds), media.duration || 0); };

    function paintSeek() {
      const total = media.duration || 0;
      const played = total ? media.currentTime / total : 0;
      let buffered = 0;
      for (let i = 0; i < media.buffered.length; i++) {
        if (media.buffered.start(i) <= media.currentTime) buffered = Math.max(buffered, media.buffered.end(i));
      }
      if (wave) {
        wave.update(total ? buffered / total : 0);
        time.textContent = clock(media.currentTime);
        return;
      }
      if (!scrubbing) seek.value = Math.round(played * 1000);
      seek.style.setProperty("--played", `${(seek.value / 10).toFixed(2)}%`);
      seek.style.setProperty("--buffered", `${total ? ((buffered / total) * 100).toFixed(2) : 0}%`);
      time.textContent = clock(scrubbing ? (seek.value / 1000) * total : media.currentTime);
      seek.setAttribute("aria-valuetext", `${clock(media.currentTime)} of ${clock(total)}`);
    }

    function paintPlay() {
      const playing = !media.paused && !media.ended;
      player.classList.toggle("playing", playing);
      playButton.innerHTML = svg(playing ? "pause" : "play");
      playButton.setAttribute("aria-label", playing ? "Pause" : "Play");
      playButton.title = playing ? "Pause" : "Play";
    }

    function paintVolume() {
      const level = media.muted ? 0 : media.volume;
      volume.value = level;
      volume.style.setProperty("--played", `${level * 100}%`);
      muteButton.innerHTML = svg(level === 0 ? "muted" : "volume");
      muteButton.setAttribute("aria-label", level === 0 ? "Unmute" : "Mute");
    }

    function fullscreen() {
      if (document.fullscreenElement) return document.exitFullscreen();
      if (player.requestFullscreen) return player.requestFullscreen();
      if (media.webkitEnterFullscreen) return media.webkitEnterFullscreen(); // iPhone
    }

    async function pictureInPicture() {
      try {
        if (document.pictureInPictureEnabled) {
          if (document.pictureInPictureElement === media) await document.exitPictureInPicture();
          else await media.requestPictureInPicture();
        } else {
          const mode = media.webkitPresentationMode === "picture-in-picture" ? "inline" : "picture-in-picture";
          media.webkitSetPresentationMode(mode);
        }
      } catch {}
    }

    bar.addEventListener("click", (event) => {
      const control = event.target.closest("[data-control]")?.dataset.control;
      if (control === "play") toggle();
      if (control === "back") skip(-10);
      if (control === "forward") skip(10);
      if (control === "mute") { media.muted = !media.muted; if (!media.muted && media.volume === 0) media.volume = 1; }
      if (control === "speed") {
        const next = speeds[(speeds.indexOf(media.playbackRate) + 1) % speeds.length];
        media.playbackRate = next;
        speedButton.textContent = `${next}×`;
      }
      if (control === "pip") pictureInPicture();
      if (control === "fullscreen") fullscreen();
    });

    seek?.addEventListener("input", () => { scrubbing = true; paintSeek(); });
    seek?.addEventListener("change", () => {
      scrubbing = false;
      if (media.duration) media.currentTime = (seek.value / 1000) * media.duration;
      paintSeek();
    });
    volume.addEventListener("input", () => { media.volume = Number(volume.value); media.muted = media.volume === 0; });

    media.addEventListener("play", paintPlay);
    if (wave) {
      media.addEventListener("play", wave.animate);
      media.addEventListener("ratechange", wave.animate);
    }
    media.addEventListener("pause", paintPlay);
    media.addEventListener("ended", paintPlay);
    media.addEventListener("timeupdate", paintSeek);
    media.addEventListener("seeking", paintSeek);
    media.addEventListener("progress", paintSeek);
    media.addEventListener("volumechange", paintVolume);
    media.addEventListener("loadedmetadata", () => { duration.textContent = clock(media.duration); paintSeek(); });
    media.addEventListener("enterpictureinpicture", () => player.classList.add("in-pip"));
    media.addEventListener("leavepictureinpicture", () => player.classList.remove("in-pip"));
    document.addEventListener("fullscreenchange", () => {
      const on = document.fullscreenElement === player;
      player.classList.toggle("fullscreen", on);
      const control = bar.querySelector("[data-control=fullscreen]");
      if (control) control.innerHTML = svg(on ? "exitFullscreen" : "fullscreen");
    });

    // Video controls fade out while playing and the pointer is still.
    if (isVideo) {
      let timer;
      const wake = () => {
        player.classList.add("awake");
        clearTimeout(timer);
        timer = setTimeout(() => player.classList.remove("awake"), 2500);
      };
      player.addEventListener("pointermove", wake);
      player.addEventListener("focusin", wake);
      media.addEventListener("pause", wake);
    }

    player.addEventListener("keydown", (event) => {
      if (event.target.matches("input[type=range]") && event.key.startsWith("Arrow")) return;
      const key = event.key.toLowerCase();
      const handled = {
        " ": toggle, k: toggle,
        arrowleft: () => skip(-5), arrowright: () => skip(5), j: () => skip(-10), l: () => skip(10),
        arrowup: () => { media.volume = Math.min(1, media.volume + 0.1); media.muted = false; },
        arrowdown: () => { media.volume = Math.max(0, media.volume - 0.1); },
        m: () => { media.muted = !media.muted; },
        f: isVideo ? fullscreen : null,
        p: isVideo && supportsPiP(media) ? pictureInPicture : null,
      }[key];
      if (handled && !(event.target.tagName === "BUTTON" && (key === " " || key === "enter"))) {
        event.preventDefault();
        handled();
      }
    });

    paintPlay();
    paintVolume();
    paintSeek();
  }

  // Show the placeholder when the browser can't draw the file after all.
  function fallBack(stage, reason) {
    stage.querySelectorAll("[data-media]").forEach((element) => (element.closest(".player") ?? element).remove());
    stage.querySelector(".stage-text")?.remove();
    stage.className = "stage stage-none";
    const placeholder = stage.querySelector("[data-placeholder]");
    placeholder.hidden = false;
    if (reason) placeholder.querySelector("[data-placeholder-reason]").textContent = reason;
  }

  function reveal(probe, value) {
    const row = document.querySelector(`[data-probe=${probe}]`);
    if (!row || !value) return;
    row.querySelector("dd").textContent = value;
    row.hidden = false;
  }

  document.addEventListener("DOMContentLoaded", () => {
    const stage = document.querySelector("[data-stage]");
    if (!stage) return;
    const media = stage.querySelector("[data-media]");
    if (!media) return;
    const unsupported = "Your browser can’t play or show this file. Download it to open it on your device.";

    if (media.tagName === "IMG") {
      const measure = () => reveal("dimensions", `${media.naturalWidth} × ${media.naturalHeight}`);
      if (media.complete && media.naturalWidth) measure();
      else media.addEventListener("load", measure);
      media.addEventListener("error", () => fallBack(stage, unsupported));
      if (media.complete && !media.naturalWidth) fallBack(stage, unsupported);
    }

    if (media.tagName === "VIDEO" || media.tagName === "AUDIO") {
      setupPlayer(media.closest(".player"));
      media.addEventListener("loadedmetadata", () => {
        reveal("duration", clock(media.duration));
        // A video file that only carries sound (or a codec the browser can't decode) has no picture.
        if (media.tagName === "VIDEO") {
          if (media.videoWidth) reveal("dimensions", `${media.videoWidth} × ${media.videoHeight}`);
          media.closest(".player").style.setProperty("--ratio", media.videoWidth ? `${media.videoWidth} / ${media.videoHeight}` : "16 / 9");
        }
      });
      media.addEventListener("error", () => fallBack(stage, unsupported));
      if (media.error) fallBack(stage, unsupported);
    }
  });
})();

// Markdown previews: switch between the rendered page and its source.
document.addEventListener("click", (event) => {
  const button = event.target.closest("[data-md-mode]");
  if (!button) return;
  const box = button.closest("[data-markdown]");
  box.dataset.mode = button.dataset.mdMode;
  box.querySelectorAll("[data-md-mode]").forEach((b) => b.setAttribute("aria-pressed", String(b === button)));
});
