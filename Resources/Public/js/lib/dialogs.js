// In-app sheets in place of the browser's prompt(), confirm() and alert().
import { element } from "./dom.js";

/// A small sheet with a title, an optional message, an optional body and buttons.
///
/// Without `onConfirm` it resolves with true when confirmed. With it, `onConfirm({ showError })`
/// runs first: what it returns is the result, and returning undefined keeps the sheet open
/// (after it called showError). A thrown error shows in the sheet too. Cancelling resolves
/// with null.
export function sheet({ title, message, destructive, confirmTitle = "OK", cancelTitle = "Cancel", body, onConfirm, wide }) {
  return new Promise((resolve) => {
    let result = null;
    const error = element("p", { class: "error", role: "alert", hidden: "" });
    const confirmButton = element("button", { class: destructive ? "primary destructive" : "primary", type: "submit" }, confirmTitle);
    const actions = element("div", { class: "dialog-actions" },
      cancelTitle ? element("button", { type: "button", onclick: () => dialog.close() }, cancelTitle) : null,
      confirmButton);
    const form = element("form", { method: "dialog", class: "sheet-form" },
      element("h2", {}, title),
      message ? element("p", { class: "dialog-message" }, message) : null,
      body || null, error, actions);
    const dialog = element("dialog", { class: "app-dialog" + (wide ? " wide" : ""), "aria-label": title }, form);

    const showError = (text) => { error.textContent = text; error.hidden = false; };

    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      if (!onConfirm) { result = true; dialog.close(); return; }
      confirmButton.disabled = true;
      error.hidden = true;
      try {
        const value = await onConfirm({ showError });
        if (value === undefined) return; // stays open: showError was called
        result = value;
        dialog.close();
      } catch (e) {
        showError(e.message);
      } finally {
        confirmButton.disabled = false;
      }
    });
    dialog.addEventListener("close", () => { dialog.remove(); resolve(result); });
    document.body.append(dialog);
    dialog.showModal();
    (dialog.querySelector("input") || confirmButton).focus();
  });
}

/// Asks before doing something. Resolves with true, or null when cancelled.
export function confirmDialog(options) {
  return sheet(options);
}

/// Tells them something, with a single button.
export function alertDialog({ title, message, confirmTitle = "OK" }) {
  return sheet({ title, message, confirmTitle, cancelTitle: null });
}

/// One text field. `action(value)` runs before the sheet closes, so a server error shows
/// under the field instead of losing what they typed. `selectStem` selects a file name
/// without its extension. Resolves with the text, or null when cancelled.
export function askText({ title, message, label, value = "", confirmTitle, validate, action, selectStem, type = "text" }) {
  const input = element("input", { type, value, autocomplete: "off", spellcheck: "false" });
  const field = element("label", { class: "field" }, label, input);
  const promise = sheet({
    title, message, confirmTitle, body: field,
    onConfirm: async ({ showError }) => {
      const text = type === "password" ? input.value : input.value.trim();
      const problem = validate ? validate(text) : null;
      if (problem) {
        showError(problem);
        input.setAttribute("aria-invalid", "true");
        input.focus();
        return undefined;
      }
      if (action) await action(text);
      return text;
    },
  });
  requestAnimationFrame(() => {
    input.focus();
    const dot = value.lastIndexOf(".");
    if (selectStem && dot > 0) input.setSelectionRange(0, dot); else input.select();
  });
  return promise;
}
