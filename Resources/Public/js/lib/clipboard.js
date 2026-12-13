// Copying text, on any page, secure or not.
import { onClick } from "./dom.js";

/// Copies text. The Clipboard API needs a secure page (HTTPS or localhost); at home over
/// plain http://<nas>:8080 this falls back to copying from a hidden, selected text field.
export async function copy(text) {
  if (navigator.clipboard && window.isSecureContext) {
    await navigator.clipboard.writeText(text);
    return;
  }
  const field = document.createElement("textarea");
  field.value = text;
  field.setAttribute("readonly", "");
  field.style.position = "fixed";
  field.style.opacity = "0";
  document.body.append(field);
  field.select();
  const copied = document.execCommand("copy");
  field.remove();
  if (!copied) throw new Error("Couldn't copy. Select the text and copy it instead.");
}

/// Copy buttons: <button data-copy="text">. The label says "Copied" for a moment.
export function wireCopyButtons() {
  onClick("[data-copy]", async (button, event) => {
    event.preventDefault();
    const label = button.textContent;
    try {
      await copy(button.dataset.copy);
      button.textContent = "Copied";
    } catch {
      button.textContent = "Select and copy the text";
    }
    setTimeout(() => { button.textContent = label; }, 1500);
  });
}
