// Appearance (system, light, dark) and the list or grid view, remembered in this browser.
// The theme is applied before the page draws by the small script in base.leaf; this keeps
// it in step afterwards.
import { onClick } from "./lib/dom.js";

const root = document.documentElement;
const themes = ["auto", "light", "dark"];
const themeNames = { auto: "Appearance: System", light: "Appearance: Light", dark: "Appearance: Dark" };
const currentTheme = () => root.dataset.theme || "auto";

export function wireAppearance() {
  // The top-bar button steps through the themes; the Account page picks one.
  onClick("[data-action=theme]", () => setTheme(themes[(themes.indexOf(currentTheme()) + 1) % themes.length]));
  onClick("[data-set-theme]", (button) => setTheme(button.dataset.setTheme));
  onClick("[data-set-view]", (button) => setView(button.dataset.setView, true));

  // Close the account menu when clicking elsewhere.
  document.addEventListener("click", (event) => {
    document.querySelectorAll("details.menu[open]").forEach((menu) => { if (!menu.contains(event.target)) menu.open = false; });
  });

  const saved = read("attic-view");
  if (saved === "grid" || saved === "list") setView(saved, false);
  showTheme();
}

function setTheme(theme) {
  if (!themes.includes(theme)) return;
  if (theme === "auto") delete root.dataset.theme; else root.dataset.theme = theme;
  try {
    if (theme === "auto") localStorage.removeItem("attic-theme"); else localStorage.setItem("attic-theme", theme);
  } catch {}
  showTheme();
}

/// Keeps the top-bar button and the Account page's choice in step with the theme.
function showTheme() {
  const theme = currentTheme();
  document.querySelectorAll("[data-action=theme]").forEach((button) => {
    button.title = themeNames[theme];
    button.setAttribute("aria-label", themeNames[theme]);
  });
  document.querySelectorAll("[data-set-theme]").forEach((button) => button.setAttribute("aria-pressed", String(button.dataset.setTheme === theme)));
}

function setView(view, remember) {
  const browser = document.querySelector("[data-browser]");
  if (!browser) return;
  browser.dataset.view = view;
  browser.querySelectorAll("[data-set-view]").forEach((button) => button.setAttribute("aria-pressed", String(button.dataset.setView === view)));
  if (remember) try { localStorage.setItem("attic-view", view); } catch {}
}

/// localStorage, which can throw (private browsing, storage turned off).
function read(key) {
  try { return localStorage.getItem(key); } catch { return null; }
}
