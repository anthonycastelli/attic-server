// A file's preview on its own page and on share pages: the players, the placeholder for
// files the browser can't draw, and the details (dimensions, duration) only the browser
// can measure.
import { onClick } from "../lib/dom.js";
import { clock, onMetadata } from "./media.js";
import { setupPlayer } from "./player.js";

const unsupported = "Your browser can’t play or show this file. Download it to open it on your device.";

export function wirePreview() {
  wireMarkdown();
  const stage = document.querySelector("[data-stage]");
  const media = stage?.querySelector("[data-media]");
  if (!media) return;
  if (media.tagName === "IMG") wireImage(stage, media);
  if (media.tagName === "VIDEO" || media.tagName === "AUDIO") wireMedia(stage, media);
}

function wireImage(stage, image) {
  const measure = () => reveal("dimensions", `${image.naturalWidth} × ${image.naturalHeight}`);
  if (image.complete && image.naturalWidth) measure();
  else image.addEventListener("load", measure);
  image.addEventListener("error", () => fallBack(stage));
  if (image.complete && !image.naturalWidth) fallBack(stage);
}

function wireMedia(stage, media) {
  const player = media.closest(".player");
  setupPlayer(player);
  onMetadata(media, () => {
    reveal("duration", clock(media.duration));
    // A video file that only carries sound (or a codec the browser can't decode) has no picture.
    if (media.tagName === "VIDEO") {
      if (media.videoWidth) reveal("dimensions", `${media.videoWidth} × ${media.videoHeight}`);
      player.style.setProperty("--ratio", media.videoWidth ? `${media.videoWidth} / ${media.videoHeight}` : "16 / 9");
    }
  });
  media.addEventListener("error", () => fallBack(stage));
  if (media.error) fallBack(stage);
}

/// Markdown previews: switch between the rendered page and its source.
function wireMarkdown() {
  onClick("[data-md-mode]", (button) => {
    const box = button.closest("[data-markdown]");
    box.dataset.mode = button.dataset.mdMode;
    box.querySelectorAll("[data-md-mode]").forEach((b) => b.setAttribute("aria-pressed", String(b === button)));
  });
}

/// Shows the placeholder when the browser can't draw the file after all.
function fallBack(stage, reason = unsupported) {
  stage.querySelectorAll("[data-media]").forEach((element) => (element.closest(".player") ?? element).remove());
  stage.querySelector(".stage-text")?.remove();
  stage.className = "stage stage-none";
  const placeholder = stage.querySelector("[data-placeholder]");
  placeholder.hidden = false;
  placeholder.querySelector("[data-placeholder-reason]").textContent = reason;
}

/// Fills in one of the details rows the server left hidden: <div data-probe="duration" hidden>.
function reveal(probe, value) {
  const row = document.querySelector(`[data-probe=${probe}]`);
  if (!row || !value) return;
  row.querySelector("dd").textContent = value;
  row.hidden = false;
}
