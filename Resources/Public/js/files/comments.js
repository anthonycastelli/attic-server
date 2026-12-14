// Comments on a file's page, and the unread count next to Activity in the sidebar.
import { api } from "../lib/api.js";
import { toast } from "../lib/toast.js";

export function wireComments() {
  const form = document.querySelector("form[data-comments]");
  if (form) {
    const text = form.querySelector("textarea");
    const send = async () => {
      if (!text.value.trim()) return;
      form.querySelector("button").disabled = true;
      try {
        await api("POST", `items/${form.dataset.comments}/comments`, { body: text.value });
        location.reload();
      } catch (error) {
        toast(error.message, "error");
        form.querySelector("button").disabled = false;
      }
    };
    form.addEventListener("submit", (event) => { event.preventDefault(); send(); });
    // ⌘Return or Ctrl+Return sends, as in most chat boxes.
    text.addEventListener("keydown", (event) => {
      if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) { event.preventDefault(); send(); }
    });
  }

  const badge = document.querySelector("[data-unread]");
  if (badge && !location.pathname.startsWith("/activity")) {
    api("GET", "notifications").then((page) => {
      if (page.unreadCount > 0) {
        badge.textContent = page.unreadCount > 99 ? "99+" : String(page.unreadCount);
        badge.hidden = false;
      }
    }, () => {});
  }
}
