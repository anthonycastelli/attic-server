// The Rewind page: pick a time, see what would change, then make the changes.
import { api } from "../lib/api.js";
import { confirmDialog } from "../lib/dialogs.js";

const groups = [
  ["restored", "Come back from the trash"],
  ["reverted", "Go back to an earlier version"],
  ["removed", "Move to the trash"],
  ["skipped", "Can't be put back"],
];

/// "2026-12-14T09:30", the shape a datetime-local field takes, in this browser's time zone.
function localValue(date) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function count(plan) {
  return plan.restored.length + plan.reverted.length + plan.removed.length;
}

function render(section, plan) {
  const box = section.querySelector(".rewind-plan");
  const list = section.querySelector(".rewind-groups");
  const changes = count(plan);
  section.querySelector(".rewind-summary").textContent = plan.applied
    ? `Done: ${changes} ${changes === 1 ? "item" : "items"} put back.`
    : changes === 0
      ? "Nothing in this folder changed since then."
      : `${changes} ${changes === 1 ? "item changes" : "items change"}`;
  list.replaceChildren();
  for (const [key, title] of groups) {
    const entries = plan[key];
    if (!entries.length) continue;
    const heading = document.createElement("h3");
    heading.textContent = `${title} (${entries.length})`;
    const ul = document.createElement("ul");
    ul.className = "rewind-list";
    for (const entry of entries.slice(0, 200)) {
      const li = document.createElement("li");
      li.textContent = entry.path + (entry.kind === "folder" ? "/" : "");
      ul.append(li);
    }
    if (entries.length > 200) {
      const li = document.createElement("li");
      li.className = "muted";
      li.textContent = `and ${entries.length - 200} more`;
      ul.append(li);
    }
    list.append(heading, ul);
  }
  section.querySelector("[data-rewind-apply]").hidden = plan.applied || changes === 0;
  section.querySelector("[data-rewind-back]").textContent = plan.applied ? "Open Folder" : "Cancel";
  box.hidden = false;
}

export function wireRewind() {
  const section = document.querySelector("[data-rewind]");
  if (!section) return;
  const id = section.dataset.rewind;
  const input = section.querySelector("#rewind-at");
  const error = section.querySelector(".error");
  input.value = localValue(new Date(Date.now() - 3600 * 1000));
  let chosen = null;

  async function preview() {
    error.hidden = true;
    const date = new Date(input.value);
    if (isNaN(date)) return;
    try {
      const plan = await api("POST", `items/${id}/rewind`, { date: date.toISOString(), dryRun: true });
      chosen = date;
      render(section, plan);
    } catch (failure) {
      error.textContent = failure.message;
      error.hidden = false;
    }
  }

  section.querySelector("form").addEventListener("submit", (event) => {
    event.preventDefault();
    preview();
  });
  for (const chip of section.querySelectorAll("[data-rewind-ago]")) {
    chip.addEventListener("click", () => {
      input.value = localValue(new Date(Date.now() - Number(chip.dataset.rewindAgo) * 1000));
      preview();
    });
  }
  section.querySelector("[data-rewind-apply]").addEventListener("click", async (event) => {
    if (!chosen) return;
    const sure = await confirmDialog({
      title: "Rewind this folder?",
      message: `It goes back to how it was on ${chosen.toLocaleString()}. You can undo it: today's versions are kept, and removed items wait in the trash.`,
      confirmTitle: "Rewind",
    });
    if (!sure) return;
    event.target.disabled = true;
    try {
      render(section, await api("POST", `items/${id}/rewind`, { date: chosen.toISOString(), dryRun: false }));
    } catch (failure) {
      error.textContent = failure.message;
      error.hidden = false;
    } finally {
      event.target.disabled = false;
    }
  });
}
