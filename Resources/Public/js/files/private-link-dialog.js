// A password-protected link: choose the password, then copy the link right there.
import { api } from "../lib/api.js";
import { copy } from "../lib/clipboard.js";
import { sheet } from "../lib/dialogs.js";
import { element } from "../lib/dom.js";
import { toast } from "../lib/toast.js";

const minimumLength = 6;

export async function privateLinkDialog(id, name) {
  const link = await choosePassword(id, name);
  if (link) await showLink(link);
}

/// The first sheet: the password. Resolves with the new link, or null when cancelled.
function choosePassword(id, name) {
  const password = element("input", { type: "password", autocomplete: "new-password", minlength: String(minimumLength) });
  const reveal = element("button", { type: "button", class: "ghost reveal", onclick: () => {
    password.type = password.type === "password" ? "text" : "password";
    reveal.textContent = password.type === "password" ? "Show" : "Hide";
  } }, "Show");
  const downloads = element("select", { "aria-label": "Downloads" },
    element("option", { value: "any" }, "Allowed"),
    element("option", { value: "1" }, "Just once"),
    element("option", { value: "5" }, "Up to 5 times"),
    element("option", { value: "10" }, "Up to 10 times"),
    element("option", { value: "view" }, "View only, no downloads"));
  const body = element("div", {},
    element("label", { class: "field" }, "Password", element("span", { class: "password-wrap" }, password, reveal)),
    element("p", { class: "hint" }, `At least ${minimumLength} characters. Attic keeps only a hash, so send the password separately from the link.`),
    element("label", { class: "field" }, "Downloads", downloads));
  return sheet({
    title: `Private link to “${name}”`,
    confirmTitle: "Create Link",
    body,
    onConfirm: async ({ showError }) => {
      if (password.value.length < minimumLength) { showError(`Use at least ${minimumLength} characters.`); return undefined; }
      const limit = Number(downloads.value);
      return api("POST", `items/${id}/links`, {
        kind: "private", password: password.value, requireSignIn: false,
        allowDownload: downloads.value !== "view",
        maxDownloads: Number.isInteger(limit) && limit > 0 ? limit : undefined,
      });
    },
  });
}

/// The second sheet: the link, ready to copy.
export function showLink(link, message = "Anyone with the link and the password can open it. Manage it any time from Links.") {
  const url = element("input", { type: "text", value: link.url, readonly: "" });
  const copyButton = element("button", { type: "button", class: "primary", onclick: async () => {
    try { await copy(link.url); copyButton.textContent = "Copied"; } catch (e) { toast(e.message, "error"); }
  } }, "Copy Link");
  return sheet({
    title: "Link ready",
    message,
    confirmTitle: "Done",
    cancelTitle: null,
    body: element("span", { class: "copy-field" }, url, copyButton),
  });
}
