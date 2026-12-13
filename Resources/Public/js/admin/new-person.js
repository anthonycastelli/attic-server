// Admin › People › Add Person: suggest a username from the name, check it as they type,
// and keep the summary card beside the form in step with every choice.
import { initials, slugify } from "../lib/names.js";
import { wirePasswordFields } from "./passwords.js";

const usernamePattern = /^[a-z0-9][a-z0-9._-]{1,31}$/;

export function wireNewPerson() {
  const form = document.querySelector("[data-new-person]");
  if (!form) return;
  const name = form.querySelector("[data-name]");
  const username = form.querySelector("[data-username]");
  const hint = form.querySelector("[data-username-hint]");
  const summary = (key) => document.querySelector(`[data-summary-${key}]`);
  const checked = (fieldName) => form.querySelector(`input[name=${fieldName}]:checked`);

  // Fields the server marked (a taken username) stay marked until they're changed.
  username.dataset.serverInvalid = String(username.getAttribute("aria-invalid") === "true");
  form.querySelectorAll("input[aria-invalid=true]").forEach((input) => input.addEventListener("input", () => {
    input.removeAttribute("aria-invalid");
    input.dataset.serverInvalid = "false";
  }, { once: true }));

  // Suggest a username until they type their own.
  let usernameTouched = username.value !== "";
  name.addEventListener("input", () => { if (!usernameTouched) username.value = slugify(name.value); refresh(); });
  username.addEventListener("input", () => {
    usernameTouched = username.value !== "";
    const cleaned = username.value.toLowerCase().replace(/\s+/g, ".");
    if (cleaned !== username.value) username.value = cleaned;
    refresh();
  });
  form.addEventListener("input", refresh);
  form.addEventListener("change", refresh);
  wirePasswordFields(form);

  function refresh() {
    const n = name.value.trim();
    const u = username.value.trim();
    summary("initials").textContent = n ? initials(n) : "?";
    summary("name").textContent = n || "New person";
    summary("username").textContent = "@" + (u || "username");
    summary("folder").textContent = u || "username";

    const valid = usernamePattern.test(u);
    if (u && !valid) username.setAttribute("aria-invalid", "true");
    else if (username.dataset.serverInvalid !== "true") username.removeAttribute("aria-invalid");
    hint.classList.toggle("bad", Boolean(u) && !valid);

    summary("role-out").textContent = checked("role")?.dataset.summaryRole || "Member";
    summary("quota").textContent = quotaLabel();
    summary("links").textContent = form.querySelector("input[name=canSharePublic]").checked ? "Allowed" : "Off";

    const access = checked("access")?.value;
    summary("access").textContent = access === "password" ? "Password set now" : "Invite link";
    const submit = form.querySelector("button[type=submit]");
    submit.textContent = access === "password" ? submit.dataset.submitLabelPassword : submit.dataset.submitLabelInvite;
    form.querySelectorAll("input[name=password], input[name=confirm]").forEach((input) => { input.required = access === "password"; });
  }

  function quotaLabel() {
    const mode = checked("quotaMode")?.value;
    if (mode === "none") return "No limit";
    if (mode === "custom") {
      const gb = form.querySelector("[data-quota-gb]").value;
      return gb ? `${gb} GB` : "—";
    }
    return form.querySelector("input[name=quotaMode][value=default] + span em")?.textContent || "Server default";
  }

  refresh();
}
