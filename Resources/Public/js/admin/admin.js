// The admin pages, and the pages people reach from an admin's invitation.
import { confirmDialog } from "../lib/dialogs.js";
import { toast } from "../lib/toast.js";
import { wireNewPerson } from "./new-person.js";
import { wirePasswordFields } from "./passwords.js";
import { wirePeopleList } from "./people-list.js";

export function wireAdmin() {
  wirePeopleList();
  wireNewPerson();
  wireOtherPasswordForms();
  wireDeleteConfirmation();
  wireInviteSharing();
  wireTurnOffConfirmation();
  document.querySelectorAll("[data-select-on-focus]").forEach((input) => input.addEventListener("focus", () => input.select()));
  if (new URLSearchParams(location.search).get("welcome")) toast("Welcome to Attic. Your space is ready.");
}

/// Joining from an invite, and an admin setting someone's password.
function wireOtherPasswordForms() {
  const join = document.querySelector("[data-join]");
  if (join) { wirePasswordFields(join); return; }
  const password = document.querySelector("form.settings input[name=password]");
  if (password) wirePasswordFields(password.form);
}

/// Deleting a person: the button wakes up once their username is typed exactly.
function wireDeleteConfirmation() {
  const form = document.querySelector("[data-confirm-delete]");
  if (!form) return;
  const input = form.querySelector("input[name=confirmUsername]");
  const button = form.querySelector("[data-confirm-button]");
  input.addEventListener("input", () => {
    button.disabled = input.value.trim().toLowerCase() !== form.dataset.confirmDelete;
  });
}

/// The invite page's Share button, where the browser can share (phones, Safari).
function wireInviteSharing() {
  const share = document.querySelector("[data-share-invite]");
  if (!share || !navigator.share) return;
  share.hidden = false;
  share.addEventListener("click", () => navigator.share({ title: share.dataset.title, text: share.dataset.text }).catch(() => {}));
}

/// Turning off an account asks first, in a sheet.
function wireTurnOffConfirmation() {
  document.querySelectorAll("form[action$='/status']").forEach((form) => {
    if (form.querySelector("input[name=status]").value !== "off") return;
    form.addEventListener("submit", async (event) => {
      if (form.dataset.confirmed) return;
      event.preventDefault();
      const name = document.querySelector(".person-id h1")?.childNodes[0]?.textContent.trim() || "this person";
      const sure = await confirmDialog({
        title: `Turn off ${name}'s account?`,
        message: "Every device is signed out right away and they can't sign in. Their files, shares and links stay, and you can turn it back on any time.",
        confirmTitle: "Turn Off",
        destructive: true,
      });
      if (sure) { form.dataset.confirmed = "1"; form.submit(); }
    });
  });
}
