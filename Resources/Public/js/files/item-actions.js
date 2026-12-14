// Buttons that act on one file, folder, link or version:
// <button data-item-action="rename" data-id="…" data-name="…">.
import { api } from "../lib/api.js";
import { copy } from "../lib/clipboard.js";
import { askText, confirmDialog } from "../lib/dialogs.js";
import { onClick } from "../lib/dom.js";
import { validName } from "../lib/names.js";
import { toast } from "../lib/toast.js";
import { privateLinkDialog } from "./private-link-dialog.js";
import { requestFilesDialog } from "./request-files-dialog.js";
import { shareDialog } from "./share-dialog.js";

/// Each action gets the button and its item's id and name.
const actions = {
  async rename(button, id, name) {
    const next = await askText({
      title: "Rename",
      label: "Name",
      value: name,
      confirmTitle: "Rename",
      selectStem: true,
      validate: validName,
      action: async (value) => { if (value !== name) await api("PATCH", `items/${id}`, { name: value }); },
    });
    if (next && next !== name) location.reload();
  },

  async delete(button, id, name) {
    const sure = await confirmDialog({
      title: `Move “${name}” to the trash?`,
      message: "You can restore it from Trash for 30 days. Anyone it's shared with loses it too.",
      confirmTitle: "Move to Trash",
      destructive: true,
    });
    if (!sure) return;
    await api("DELETE", `items/${id}`);
    // On a file's own page, go back to its folder; the file is in the trash now.
    const close = document.querySelector(".viewer-page .viewer-bar a[title=Close]");
    if (close) location.href = close.href; else location.reload();
  },

  async "copy-link"(button, id) {
    const link = await api("POST", `items/${id}/links`, { kind: "public", requireSignIn: false, allowDownload: true });
    await copy(link.url);
    button.textContent = "Link copied";
  },

  "private-link": (button, id, name) => privateLinkDialog(id, name),

  "share-with": (button, id, name) => shareDialog(id, name),

  "request-files": (button, id, name) => requestFilesDialog(id, name),

  async star(button, id) {
    const starred = button.getAttribute("aria-pressed") === "true";
    const item = await api(starred ? "DELETE" : "PUT", `items/${id}/star`);
    button.setAttribute("aria-pressed", String(item.isStarred === true));
    button.title = item.isStarred ? "Unstar" : "Star";
    // On Starred, an unstarred row goes away.
    if (!item.isStarred && location.pathname === "/starred") button.closest("tr")?.remove();
  },

  async "delete-comment"(button, id) {
    await api("DELETE", `comments/${id}`);
    button.closest(".comment")?.remove();
  },

  async restore(button, id) {
    await api("POST", `trash/${id}/restore`);
    location.reload();
  },

  async purge(button, id, name) {
    const sure = await confirmDialog({
      title: `Delete “${name}” for good?`,
      message: "It's removed from the disk, with its older versions. This can't be undone.",
      confirmTitle: "Delete Forever",
      destructive: true,
    });
    if (!sure) return;
    await api("DELETE", `trash/${id}`);
    location.reload();
  },

  async "revoke-link"(button, id) {
    await api("DELETE", button.dataset.admin ? `admin/links/${id}` : `links/${id}`);
    location.reload();
  },

  async "restore-version"(button, id) {
    await api("POST", `items/${id}/versions/${button.dataset.version}/restore`);
    location.reload();
  },
};

export function wireItemActions() {
  onClick("[data-item-action]", async (button) => {
    const name = button.dataset.itemAction;
    if (!Object.hasOwn(actions, name)) return;
    const action = actions[name];
    try {
      await action(button, button.dataset.id, button.dataset.name);
    } catch (error) {
      toast(error.message, "error");
    }
  });
}
