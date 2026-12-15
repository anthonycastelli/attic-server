// What's left of the server-rendered pages' scripts: the admin pages, until they move to
// the React app in web/. Plain ES modules, no build step.
//
//   lib/       shared helpers: the API, dialogs, toasts, copying, building elements
//   admin/     admin pages
import { wireAdmin } from "./admin/admin.js";
import { wireAppearance } from "./appearance.js";
import { wireCopyButtons } from "./lib/clipboard.js";

// Modules run once the page is parsed, so the elements are all there.
wireAppearance();
wireCopyButtons();
wireAdmin();
