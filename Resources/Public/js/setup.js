// The setup wizard.

/// Time zone: until one is saved, suggest the browser's own.
export function wireSetup() {
  const select = document.querySelector("select[data-suggest-zone]");
  if (!select) return;
  const zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  if (zone && [...select.options].some((option) => option.value === zone)) select.value = zone;
}
