// Names of people and files: initials, usernames and what a file may be called.

/// Up to two initials, "Jordan Smith" → "JS".
export function initials(name) {
  return name.split(/\s+/).filter(Boolean).slice(0, 2).map((part) => part[0].toUpperCase()).join("");
}

/// A username suggested from a full name, "Zoë Smith" → "zoe.smith".
export function slugify(name) {
  return name.normalize("NFKD").replace(/[̀-ͯ]/g, "").toLowerCase()
    .replace(/[^a-z0-9._-]+/g, ".").replace(/^[._-]+|[._-]+$/g, "").replace(/\.{2,}/g, ".").slice(0, 32);
}

/// What's wrong with a file or folder name, or null when it's fine.
export function validName(value) {
  if (!value.trim()) return "Enter a name.";
  if (value.includes("/")) return "Names can't contain a slash.";
  if (value === "." || value === "..") return "Choose another name.";
  if (value.length > 255) return "That name is too long.";
  return null;
}
