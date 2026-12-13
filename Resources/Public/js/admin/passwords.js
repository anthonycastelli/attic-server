// Password fields: Show/Hide, a strength meter, matching the confirmation, and Suggest.
//
// Inside `root`: a [data-reveal] button beside each field, the field to measure marked
// [data-strength], its meter [data-strength-meter] (with an <em> for the label), an
// optional [data-confirm] field and an optional [data-generate-password] button.
import { copy } from "../lib/clipboard.js";
import { toast } from "../lib/toast.js";

export function wirePasswordFields(root) {
  root.querySelectorAll("[data-reveal]").forEach((button) => button.addEventListener("click", () => {
    const input = button.parentElement.querySelector("input");
    showPassword(input, button, input.type === "password");
  }));

  const field = root.querySelector("[data-strength]");
  const meter = root.querySelector("[data-strength-meter]");
  const confirmField = root.querySelector("[data-confirm]");

  const update = () => {
    if (!field || !meter) return;
    const [level, label] = strength(field.value);
    meter.dataset.level = level;
    meter.querySelector("em").textContent = label;
    if (confirmField?.value) confirmField.setCustomValidity(confirmField.value === field.value ? "" : "The passwords don't match.");
  };
  field?.addEventListener("input", update);
  confirmField?.addEventListener("input", update);

  root.querySelector("[data-generate-password]")?.addEventListener("click", () => {
    const password = suggestPassword();
    field.value = password;
    if (confirmField) confirmField.value = password;
    showPassword(field, field.parentElement.querySelector("[data-reveal]"), true);
    update();
    copy(password).then(() => toast("Password suggested and copied. Keep it somewhere safe to pass along.")).catch(() => {});
  });

  update();
}

function showPassword(input, button, show) {
  input.type = show ? "text" : "password";
  if (!button) return;
  button.textContent = show ? "Hide" : "Show";
  button.setAttribute("aria-label", show ? "Hide password" : "Show password");
}

/// A level from 0 (empty) to 4 (very strong), with a label for the meter.
function strength(password) {
  if (!password) return [0, "At least 10 characters"];
  if (password.length < 10) {
    const more = 10 - password.length;
    return [1, `${more} more character${more === 1 ? "" : "s"}`];
  }
  const kinds = [/[a-z]/, /[A-Z]/, /\d/, /[^A-Za-z0-9]/].filter((pattern) => pattern.test(password)).length;
  let score = 2;
  if (password.length >= 14 || kinds >= 3) score = 3;
  if (password.length >= 16 && kinds >= 2) score = 4;
  return [score, ["", "Too short", "Okay", "Strong", "Very strong"][score]];
}

const words = ["amber", "attic", "birch", "cedar", "comet", "delta", "ember", "fable", "harbor", "indigo", "juniper", "lantern",
  "maple", "meadow", "nimbus", "orbit", "pebble", "quartz", "river", "saffron", "summit", "thistle", "velvet", "willow"];

/// Three words and a number, easy to read out: "cedar-orbit-maple-42".
function suggestPassword() {
  const random = () => crypto.getRandomValues(new Uint32Array(1))[0];
  const pick = () => words[random() % words.length];
  return `${pick()}-${pick()}-${pick()}-${random() % 90 + 10}`;
}
