/// What's wrong with a file or folder name, or undefined when it's fine.
export function validName(value: string): string | undefined {
  if (!value.trim()) return "Enter a name.";
  if (value.includes("/")) return "Names can't contain a slash.";
  if (value === "." || value === "..") return "Choose another name.";
  if (value.length > 255) return "That name is too long.";
  return undefined;
}
