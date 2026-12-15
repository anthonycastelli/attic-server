// Attic's web pages. Every page loads this one module; each part below looks for its own
// elements and does nothing on pages that don't have them. Plain ES modules, no build step:
// edit a file and reload.
//
//   lib/       shared helpers: the API, dialogs, toasts, copying, building elements
//   files/     the public file-request page (folders and files are the React app's now)
//   preview/   share pages: image, audio, video and Markdown previews
//   admin/     admin pages, and joining from an invite
//   passkeys   signing in with a passkey, and adding one from Account
import { wireAdmin } from "./admin/admin.js";
import { wireAppearance } from "./appearance.js";
import { wireFileRequest } from "./files/file-request.js";
import { wireCopyButtons } from "./lib/clipboard.js";
import { wirePasskeys } from "./passkeys.js";
import { wirePreview } from "./preview/preview.js";

// Modules run once the page is parsed, so the elements are all there.
wireAppearance();
wireCopyButtons();
wireFileRequest();
wirePreview();
wireAdmin();
wirePasskeys();

// A file the server can't draw answers its thumbnail with 404: drop the picture and the
// type icon underneath shows instead.
document.addEventListener("error", (event) => {
  const target = event.target;
  if (target instanceof HTMLImageElement && target.closest(".thumb, .cover")) target.remove();
}, true);
