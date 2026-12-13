// The audio and video players: Attic's own controls in place of the browser's.
// Video gets a floating pill over the picture; audio gets its waveform as the seek bar,
// with the transport centred under it.
import { clock, onMetadata } from "./media.js";
import { icon } from "./icons.js";
import { createWave } from "./waveform.js";

const speeds = [1, 1.25, 1.5, 2, 0.5, 0.75];

function controlButton(name, label, extra = "") {
  return `<button type="button" class="pc ${extra}" data-control="${name}" aria-label="${label}" title="${label}">${icon(name === "mute" ? "volume" : name)}</button>`;
}

function supportsPiP(video) {
  if (document.pictureInPictureEnabled && !video.disablePictureInPicture) return true;
  return typeof video.webkitSupportsPresentationMode === "function" && video.webkitSupportsPresentationMode("picture-in-picture");
}

function controlsMarkup(isVideo, media) {
  const speed = `<button type="button" class="pc pc-speed" data-control="speed" aria-label="Playback speed" title="Playback speed">1×</button>`;
  const volume = `<div class="pc-volume">${controlButton("mute", "Mute")}<input type="range" min="0" max="1" step="0.05" value="1" aria-label="Volume" data-volume></div>`;
  if (isVideo) {
    return [
      controlButton("play", "Play", "pc-play"),
      `<span class="pc-time" data-time>0:00</span>`,
      `<input class="pc-seek" type="range" min="0" max="1000" step="1" value="0" aria-label="Seek" data-seek>`,
      `<span class="pc-time" data-duration>0:00</span>`,
      volume,
      speed,
      supportsPiP(media) ? controlButton("pip", "Picture in Picture") : "",
      controlButton("fullscreen", "Full Screen"),
    ].join("");
  }
  return [
    `<div class="pc-group pc-left">${speed}</div>`,
    `<div class="pc-group pc-center">${controlButton("back", "Back 10 seconds")}${controlButton("play", "Play", "pc-play")}${controlButton("forward", "Forward 10 seconds")}</div>`,
    `<div class="pc-group pc-right">${volume}</div>`,
  ].join("");
}

/// Builds the controls for the <video> or <audio> inside `player` and wires them up.
export function setupPlayer(player) {
  const media = player.querySelector("video, audio");
  const isVideo = media.tagName === "VIDEO";
  const bar = document.createElement("div");
  bar.className = "player-controls";
  bar.innerHTML = controlsMarkup(isVideo, media);
  const wave = isVideo ? null : createWave(media);
  if (wave) player.append(wave.element, wave.times);
  player.append(bar);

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

  // ---------- Painting the controls from the media's state ----------

  function paintSeek() {
    const total = media.duration || 0;
    let buffered = 0;
    for (let i = 0; i < media.buffered.length; i++) {
      if (media.buffered.start(i) <= media.currentTime) buffered = Math.max(buffered, media.buffered.end(i));
    }
    if (wave) {
      wave.update(total ? buffered / total : 0);
      time.textContent = clock(media.currentTime);
      return;
    }
    if (!scrubbing) seek.value = Math.round((total ? media.currentTime / total : 0) * 1000);
    seek.style.setProperty("--played", `${(seek.value / 10).toFixed(2)}%`);
    seek.style.setProperty("--buffered", `${total ? ((buffered / total) * 100).toFixed(2) : 0}%`);
    time.textContent = clock(scrubbing ? (seek.value / 1000) * total : media.currentTime);
    seek.setAttribute("aria-valuetext", `${clock(media.currentTime)} of ${clock(total)}`);
  }

  function paintPlay() {
    const playing = !media.paused && !media.ended;
    const label = playing ? "Pause" : "Play";
    player.classList.toggle("playing", playing);
    playButton.innerHTML = icon(playing ? "pause" : "play");
    playButton.setAttribute("aria-label", label);
    playButton.title = label;
  }

  function paintVolume() {
    const level = media.muted ? 0 : media.volume;
    volume.value = level;
    volume.style.setProperty("--played", `${level * 100}%`);
    muteButton.innerHTML = icon(level === 0 ? "muted" : "volume");
    muteButton.setAttribute("aria-label", level === 0 ? "Unmute" : "Mute");
  }

  // ---------- Full screen and Picture in Picture ----------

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

  // ---------- Input ----------

  if (isVideo) {
    const big = document.createElement("button");
    big.type = "button";
    big.className = "player-big";
    big.setAttribute("aria-label", "Play");
    big.innerHTML = icon("play");
    big.addEventListener("click", toggle);
    player.append(big);
    media.addEventListener("click", toggle);
    media.addEventListener("dblclick", fullscreen);
  }

  const controls = {
    play: toggle,
    back: () => skip(-10),
    forward: () => skip(10),
    mute: () => { media.muted = !media.muted; if (!media.muted && media.volume === 0) media.volume = 1; },
    speed: () => {
      const next = speeds[(speeds.indexOf(media.playbackRate) + 1) % speeds.length];
      media.playbackRate = next;
      speedButton.textContent = `${next}×`;
    },
    pip: pictureInPicture,
    fullscreen,
  };
  bar.addEventListener("click", (event) => {
    const control = event.target.closest("[data-control]")?.dataset.control;
    if (control && Object.hasOwn(controls, control)) controls[control]();
  });

  seek?.addEventListener("input", () => { scrubbing = true; paintSeek(); });
  seek?.addEventListener("change", () => {
    scrubbing = false;
    if (media.duration) media.currentTime = (seek.value / 1000) * media.duration;
    paintSeek();
  });
  volume.addEventListener("input", () => { media.volume = Number(volume.value); media.muted = media.volume === 0; });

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

  // ---------- The media's events ----------

  media.addEventListener("play", paintPlay);
  media.addEventListener("pause", paintPlay);
  media.addEventListener("ended", paintPlay);
  if (wave) {
    media.addEventListener("play", wave.animate);
    media.addEventListener("ratechange", wave.animate);
  }
  media.addEventListener("timeupdate", paintSeek);
  media.addEventListener("seeking", paintSeek);
  media.addEventListener("progress", paintSeek);
  media.addEventListener("volumechange", paintVolume);
  onMetadata(media, () => { duration.textContent = clock(media.duration); paintSeek(); });
  media.addEventListener("enterpictureinpicture", () => player.classList.add("in-pip"));
  media.addEventListener("leavepictureinpicture", () => player.classList.remove("in-pip"));
  document.addEventListener("fullscreenchange", () => {
    const on = document.fullscreenElement === player;
    player.classList.toggle("fullscreen", on);
    const control = bar.querySelector("[data-control=fullscreen]");
    if (control) control.innerHTML = icon(on ? "exitFullscreen" : "fullscreen");
  });

  paintPlay();
  paintVolume();
  paintSeek();
}
