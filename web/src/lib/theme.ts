// Appearance (system, light, dark), remembered in this browser. index.html applies the saved
// one before the page draws.

export type Theme = "auto" | "light" | "dark";
export const themes: Theme[] = ["auto", "light", "dark"];
export const themeNames: Record<Theme, string> = {
  auto: "Appearance: System", light: "Appearance: Light", dark: "Appearance: Dark",
};

export function currentTheme(): Theme {
  const theme = document.documentElement.dataset.theme;
  return theme === "light" || theme === "dark" ? theme : "auto";
}

export function setTheme(theme: Theme) {
  const root = document.documentElement;
  if (theme === "auto") delete root.dataset.theme;
  else root.dataset.theme = theme;
  try {
    if (theme === "auto") localStorage.removeItem("attic-theme");
    else localStorage.setItem("attic-theme", theme);
  } catch {
    // Storage turned off: the choice lasts for this page only.
  }
  window.dispatchEvent(new Event("attic-theme"));
}

/// localStorage, which can throw (private browsing, storage turned off).
export function readSetting(key: string): string | null {
  try { return localStorage.getItem(key); } catch { return null; }
}

export function writeSetting(key: string, value: string) {
  try { localStorage.setItem(key, value); } catch { /* not kept */ }
}
