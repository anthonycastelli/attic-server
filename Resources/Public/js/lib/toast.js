// Toasts: a short message at the bottom of the window that goes away on its own.
import { element } from "./dom.js";

/// Shows a message for a few seconds. `kind` is "info" or "error".
export function toast(message, kind = "info") {
  let stack = document.querySelector(".toasts");
  if (!stack) {
    stack = element("div", { class: "toasts", role: "status", "aria-live": "polite" });
    document.body.append(stack);
  }
  const node = element("div", { class: `toast ${kind}` },
    element("span", {}, message),
    element("button", { type: "button", class: "ghost", "aria-label": "Dismiss", onclick: () => node.remove() }, "×"));
  stack.append(node);
  setTimeout(() => node.classList.add("leaving"), 5200);
  setTimeout(() => node.remove(), 5600);
}
