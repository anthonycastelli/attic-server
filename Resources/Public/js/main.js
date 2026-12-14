// Attic's web pages. Every page loads this one module; each part below looks for its own
// elements and does nothing on pages that don't have them. Plain ES modules, no build step:
// edit a file and reload.
//
//   lib/       shared helpers: the API, dialogs, toasts, copying, building elements
//   files/     folders and files: uploads, item actions, sharing, links
//   preview/   a file's own page: image, audio, video and Markdown previews
//   admin/     admin pages, and joining from an invite
//   passkeys   signing in with a passkey, and adding one from Account
import { wireAdmin } from "./admin/admin.js";
import { wireAppearance } from "./appearance.js";
import { wireComments } from "./files/comments.js";
import { wireFileRequest } from "./files/file-request.js";
import { wireFolderPage } from "./files/folder-page.js";
import { wireItemActions } from "./files/item-actions.js";
import { wireRewind } from "./files/rewind.js";
import { wireCopyButtons } from "./lib/clipboard.js";
import { wirePasskeys } from "./passkeys.js";
import { wirePreview } from "./preview/preview.js";
import { wireSetup } from "./setup.js";

// Modules run once the page is parsed, so the elements are all there.
wireAppearance();
wireCopyButtons();
wireFolderPage();
wireFileRequest();
wireComments();
wireItemActions();
wireRewind();
wirePreview();
wireAdmin();
wireSetup();
wirePasskeys();

// A file the server can't draw answers its thumbnail with 404: drop the picture and the
// type icon underneath shows instead.
document.addEventListener("error", (event) => {
  const target = event.target;
  if (target instanceof HTMLImageElement && target.closest(".thumb, .cover")) target.remove();
}, true);
