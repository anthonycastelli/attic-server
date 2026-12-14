// Request Files…: a link anyone can use to send files into a folder, without seeing it.
import { api } from "../lib/api.js";
import { sheet } from "../lib/dialogs.js";
import { element } from "../lib/dom.js";
import { showLink } from "./private-link-dialog.js";

export async function requestFilesDialog(id, name) {
  const days = element("select", { "aria-label": "Accept files for" },
    element("option", { value: "7" }, "7 days"),
    element("option", { value: "30" }, "30 days"),
    element("option", { value: "0" }, "Until I turn it off"));
  const link = await sheet({
    title: `Request files for “${name}”`,
    message: "Anyone with the link can send files into this folder, without an account. They can't see what's already in it. You'll see who sent what in Activity.",
    confirmTitle: "Create Link",
    body: element("label", { class: "field" }, "Accept files for", days),
    onConfirm: () => api("POST", `items/${id}/links`, {
      kind: "public", isFileRequest: true, requireSignIn: false, allowDownload: false,
      expiresInDays: Number(days.value),
    }),
  });
  if (link) await showLink(link, "Send this link to the people you want files from. Turn it off any time from Links.");
}
