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
    back: '<path d="M12 5a7 7 0 1 1-6.6 4.7" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><path d="M4 4.5v5h5" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
    forward: '<path d="M12 5a7 7 0 1 0 6.6 4.7" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><path d="M20 4.5v5h-5" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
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

  function setupPlayer(player) {
    const media = player.querySelector("video, audio");
    const isVideo = media.tagName === "VIDEO";
    const bar = document.createElement("div");
    bar.className = "player-controls";
    bar.innerHTML = [
      button("play", "Play", "pc-play"),
      isVideo ? "" : button("back", "Back 10 seconds"),
      isVideo ? "" : button("forward", "Forward 10 seconds"),
      `<span class="pc-time" data-time>0:00</span>`,
      `<input class="pc-seek" type="range" min="0" max="1000" step="1" value="0" aria-label="Seek" data-seek>`,
      `<span class="pc-time" data-duration>0:00</span>`,
      `<div class="pc-volume">${button("mute", "Mute")}<input type="range" min="0" max="1" step="0.05" value="1" aria-label="Volume" data-volume></div>`,
      `<button type="button" class="pc pc-speed" data-control="speed" aria-label="Playback speed" title="Playback speed">1×</button>`,
      isVideo && supportsPiP(media) ? button("pip", "Picture in Picture") : "",
      isVideo ? button("fullscreen", "Full Screen") : "",
    ].join("");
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
    const time = bar.querySelector("[data-time]");
    const duration = bar.querySelector("[data-duration]");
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

    seek.addEventListener("input", () => { scrubbing = true; paintSeek(); });
    seek.addEventListener("change", () => {
      scrubbing = false;
      if (media.duration) media.currentTime = (seek.value / 1000) * media.duration;
      paintSeek();
    });
    volume.addEventListener("input", () => { media.volume = Number(volume.value); media.muted = media.volume === 0; });

    media.addEventListener("play", paintPlay);
    media.addEventListener("pause", paintPlay);
    media.addEventListener("ended", paintPlay);
    media.addEventListener("timeupdate", paintSeek);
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
