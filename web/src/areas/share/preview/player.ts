// The audio and video players: Attic's own controls in place of the browser's.
// Video gets a floating pill over the picture; audio gets its waveform as the seek bar,
// with the transport centred under it. The controls are built around the <video> or
// <audio> React renders, and taken down again by the cleanup `setupPlayer` returns.
import { icon } from "./icons";
import { clock, onMetadata } from "./media";
import { createWave } from "./waveform";

const speeds = [1, 1.25, 1.5, 2, 0.5, 0.75];

// Safari's own names for Picture in Picture and full screen on iPhone.
interface WebKitVideo extends HTMLVideoElement {
  webkitSupportsPresentationMode?: (mode: string) => boolean;
  webkitPresentationMode?: string;
  webkitSetPresentationMode?: (mode: string) => void;
  webkitEnterFullscreen?: () => void;
}

function controlButton(name: "play" | "mute" | "pip" | "fullscreen" | "back" | "forward", label: string, extra = "") {
  return `<button type="button" class="pc ${extra}" data-control="${name}" aria-label="${label}" title="${label}">${icon(name === "mute" ? "volume" : name)}</button>`;
}

function supportsPiP(media: HTMLMediaElement) {
  const video = media as WebKitVideo;
  if (document.pictureInPictureEnabled && !video.disablePictureInPicture) return true;
  return typeof video.webkitSupportsPresentationMode === "function" && video.webkitSupportsPresentationMode("picture-in-picture");
}

function controlsMarkup(isVideo: boolean, media: HTMLMediaElement) {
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
/// Returns a cleanup that removes them and stops listening.
export function setupPlayer(player: HTMLElement): () => void {
  const media = player.querySelector<HTMLMediaElement>("video, audio")!;
  const controller = new AbortController();
  const on = { signal: controller.signal };
  const added: Element[] = [];
  const isVideo = media.tagName === "VIDEO";
  const bar = document.createElement("div");
  bar.className = "player-controls";
  bar.innerHTML = controlsMarkup(isVideo, media);
  const wave = isVideo ? null : createWave(media, controller.signal);
  if (wave) { player.append(wave.element, wave.times); added.push(wave.element, wave.times); }
  player.append(bar);
  added.push(bar);

  const playButton = bar.querySelector<HTMLButtonElement>("[data-control=play]")!;
  const seek = bar.querySelector<HTMLInputElement>("[data-seek]");
  const volume = bar.querySelector<HTMLInputElement>("[data-volume]")!;
  const muteButton = bar.querySelector<HTMLButtonElement>("[data-control=mute]")!;
  const speedButton = bar.querySelector<HTMLButtonElement>("[data-control=speed]")!;
  const time = player.querySelector<HTMLElement>("[data-time]")!;
  const duration = player.querySelector<HTMLElement>("[data-duration]")!;
  let scrubbing = false;

  const toggle = () => { if (media.paused || media.ended) void media.play().catch(() => {}); else media.pause(); };
  const skip = (seconds: number) => { media.currentTime = Math.min(Math.max(0, media.currentTime + seconds), media.duration || 0); };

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
    if (!seek) return;
    if (!scrubbing) seek.value = String(Math.round((total ? media.currentTime / total : 0) * 1000));
    seek.style.setProperty("--played", `${(Number(seek.value) / 10).toFixed(2)}%`);
    seek.style.setProperty("--buffered", `${total ? ((buffered / total) * 100).toFixed(2) : 0}%`);
    time.textContent = clock(scrubbing ? (Number(seek.value) / 1000) * total : media.currentTime);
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
    volume.value = String(level);
    volume.style.setProperty("--played", `${level * 100}%`);
    muteButton.innerHTML = icon(level === 0 ? "muted" : "volume");
    muteButton.setAttribute("aria-label", level === 0 ? "Unmute" : "Mute");
  }

  // ---------- Full screen and Picture in Picture ----------

  function fullscreen() {
    if (document.fullscreenElement) return void document.exitFullscreen();
    if (player.requestFullscreen) return void player.requestFullscreen();
    (media as WebKitVideo).webkitEnterFullscreen?.(); // iPhone
  }

  async function pictureInPicture() {
    const video = media as WebKitVideo;
    try {
      if (document.pictureInPictureEnabled) {
        if (document.pictureInPictureElement === video) await document.exitPictureInPicture();
        else await video.requestPictureInPicture();
      } else {
        const mode = video.webkitPresentationMode === "picture-in-picture" ? "inline" : "picture-in-picture";
        video.webkitSetPresentationMode?.(mode);
      }
    } catch {
      // Refused (no user gesture, or the video has no picture): nothing to say.
    }
  }

  // ---------- Input ----------

  if (isVideo) {
    const big = document.createElement("button");
    big.type = "button";
    big.className = "player-big";
    big.setAttribute("aria-label", "Play");
    big.innerHTML = icon("play");
    big.addEventListener("click", toggle, on);
    player.append(big);
    added.push(big);
    media.addEventListener("click", toggle, on);
    media.addEventListener("dblclick", fullscreen, on);
  }

  const controls: Record<string, () => void> = {
    play: toggle,
    back: () => skip(-10),
    forward: () => skip(10),
    mute: () => { media.muted = !media.muted; if (!media.muted && media.volume === 0) media.volume = 1; },
    speed: () => {
      const next = speeds[(speeds.indexOf(media.playbackRate) + 1) % speeds.length];
      media.playbackRate = next;
      speedButton.textContent = `${next}×`;
    },
    pip: () => void pictureInPicture(),
    fullscreen,
  };
  bar.addEventListener("click", (event) => {
    const control = (event.target as Element).closest<HTMLElement>("[data-control]")?.dataset.control;
    if (control && Object.hasOwn(controls, control)) controls[control]();
  }, on);

  seek?.addEventListener("input", () => { scrubbing = true; paintSeek(); }, on);
  seek?.addEventListener("change", () => {
    scrubbing = false;
    if (media.duration) media.currentTime = (Number(seek.value) / 1000) * media.duration;
    paintSeek();
  }, on);
  volume.addEventListener("input", () => { media.volume = Number(volume.value); media.muted = media.volume === 0; }, on);

  player.addEventListener("keydown", (event) => {
    const target = event.target as HTMLElement;
    if (target.matches("input[type=range]") && event.key.startsWith("Arrow")) return;
    const key = event.key.toLowerCase();
    const keys: Record<string, (() => void) | null> = {
      " ": toggle, k: toggle,
      arrowleft: () => skip(-5), arrowright: () => skip(5), j: () => skip(-10), l: () => skip(10),
      arrowup: () => { media.volume = Math.min(1, media.volume + 0.1); media.muted = false; },
      arrowdown: () => { media.volume = Math.max(0, media.volume - 0.1); },
      m: () => { media.muted = !media.muted; },
      f: isVideo ? fullscreen : null,
      p: isVideo && supportsPiP(media) ? () => void pictureInPicture() : null,
    };
    const handled = keys[key];
    if (handled && !(target.tagName === "BUTTON" && (key === " " || key === "enter"))) {
      event.preventDefault();
      handled();
    }
  }, on);

  // Video controls fade out while playing and the pointer is still.
  let timer: ReturnType<typeof setTimeout> | undefined;
  if (isVideo) {
    const wake = () => {
      player.classList.add("awake");
      clearTimeout(timer);
      timer = setTimeout(() => player.classList.remove("awake"), 2500);
    };
    player.addEventListener("pointermove", wake, on);
    player.addEventListener("focusin", wake, on);
    media.addEventListener("pause", wake, on);
  }

  // ---------- The media's events ----------

  media.addEventListener("play", paintPlay, on);
  media.addEventListener("pause", paintPlay, on);
  media.addEventListener("ended", paintPlay, on);
  if (wave) {
    media.addEventListener("play", wave.animate, on);
    media.addEventListener("ratechange", wave.animate, on);
  }
  media.addEventListener("timeupdate", paintSeek, on);
  media.addEventListener("seeking", paintSeek, on);
  media.addEventListener("progress", paintSeek, on);
  media.addEventListener("volumechange", paintVolume, on);
  onMetadata(media, () => { duration.textContent = clock(media.duration); paintSeek(); }, controller.signal);
  media.addEventListener("enterpictureinpicture", () => player.classList.add("in-pip"), on);
  media.addEventListener("leavepictureinpicture", () => player.classList.remove("in-pip"), on);
  document.addEventListener("fullscreenchange", () => {
    const full = document.fullscreenElement === player;
    player.classList.toggle("fullscreen", full);
    const control = bar.querySelector("[data-control=fullscreen]");
    if (control) control.innerHTML = icon(full ? "exitFullscreen" : "fullscreen");
  }, on);

  paintPlay();
  paintVolume();
  paintSeek();

  return () => {
    controller.abort();
    clearTimeout(timer);
    for (const element of added) element.remove();
    player.classList.remove("playing", "awake", "in-pip", "fullscreen");
  };
}
