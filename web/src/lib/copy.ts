/// Copies text. The Clipboard API needs a secure page (HTTPS or localhost); at home over
/// plain http://<nas>:8080 this falls back to copying from a hidden, selected text field.
export async function copyText(text: string): Promise<void> {
  if (navigator.clipboard && window.isSecureContext) {
    await navigator.clipboard.writeText(text);
    return;
  }
  const field = document.createElement("textarea");
  field.value = text;
  field.setAttribute("readonly", "");
  field.style.position = "fixed";
  field.style.opacity = "0";
  // An open dialog keeps everything outside it from being focused, this field included.
  const dialogs = document.querySelectorAll("dialog[open]");
  const focused = document.activeElement;
  (dialogs[dialogs.length - 1] ?? document.body).append(field);
  field.select();
  const copied = document.execCommand("copy");
  field.remove();
  if (focused instanceof HTMLElement) focused.focus();
  if (!copied) throw new Error("Couldn't copy. Select the text and copy it instead.");
}
