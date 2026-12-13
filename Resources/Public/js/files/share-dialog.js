// Share with…: who has a folder, and a picker of the server's other accounts to add.
import { api } from "../lib/api.js";
import { confirmDialog } from "../lib/dialogs.js";
import { element } from "../lib/dom.js";
import { initials } from "../lib/names.js";

const roleNames = { editor: "Can edit", viewer: "Can view" };

export async function shareDialog(id, name) {
  const [info, people] = await Promise.all([api("GET", `items/${id}/sharing`), api("GET", "people")]);
  let state = info;
  let changed = false;
  const dialog = element("dialog", { class: "share-dialog", "aria-label": `Share ${name}` });
  document.body.append(dialog);
  dialog.addEventListener("close", () => { dialog.remove(); if (changed) location.reload(); });

  function render(error) {
    const canInvite = state.canInvite !== false;
    dialog.replaceChildren(...[
      element("h2", {}, `Share “${name}”`),
      element("p", { class: "muted small" }, "People you add see this folder at the top of their Attic. Editors can change files; viewers can only open them."),
      memberList(state.members || [], canInvite),
      error ? element("p", { class: "error" }, error) : null,
      addForm(state.members || [], canInvite),
      element("div", { class: "dialog-actions" }, element("button", { type: "button", onclick: () => dialog.close() }, "Done")),
    ].filter(Boolean));
  }

  function memberList(members, canInvite) {
    if (!members.length) {
      return element("p", { class: "muted" }, "Only you have this folder. Add people and it appears at the top of their Attic, on every device they use.");
    }
    return element("ul", { class: "share-members" }, ...members.map((m) => element("li", {},
      element("span", { class: "avatar small" }, initials(m.displayName)),
      element("span", { class: "who" }, m.displayName, element("span", { class: "muted" }, "@" + m.username)),
      element("span", { class: "muted role" }, m.isOwner ? "Owner" : roleNames[m.role]),
      canInvite && !m.isOwner
        ? element("button", { class: "ghost small danger", type: "button", onclick: () => remove(m) }, "Remove")
        : element("span"),
    )));
  }

  function addForm(members, canInvite) {
    const memberIDs = new Set(members.map((m) => m.userID));
    const available = people.filter((p) => !memberIDs.has(p.id));
    if (!canInvite) {
      return element("p", { class: "notice" }, "This folder is inside a shared folder, so it's shared with the same people. Open the shared folder to change who has it.");
    }
    if (people.length === 0) {
      return element("p", { class: "notice" }, "No one else has an account on this server yet. An admin can invite people in Admin › People.");
    }
    if (available.length === 0) {
      return element("p", { class: "muted" }, "Everyone on this server already has this folder.");
    }
    const person = element("select", { name: "person", "aria-label": "Person" },
      ...available.map((p) => element("option", { value: p.username }, `${p.displayName} (@${p.username})`)));
    const role = element("select", { name: "role", "aria-label": "Access" },
      element("option", { value: "editor" }, roleNames.editor),
      element("option", { value: "viewer" }, roleNames.viewer));
    return element("form", { class: "share-add", onsubmit: (event) => { event.preventDefault(); invite(person.value, role.value); } },
      person, role, element("button", { class: "primary", type: "submit" }, "Add"));
  }

  async function invite(username, role) {
    try {
      state = { ...state, ...(await api("POST", `items/${id}/share`, { username, role })) };
      changed = true;
      render();
    } catch (error) {
      render(error.message);
    }
  }

  async function remove(member) {
    const sure = await confirmDialog({
      title: `Remove ${member.displayName}?`,
      message: `“${name}” disappears from their Attic on every device. You can add them again later.`,
      confirmTitle: "Remove",
      destructive: true,
    });
    if (!sure) return;
    try {
      await api("DELETE", `spaces/${state.spaceID}/members/${member.userID}`);
      state = { ...state, members: state.members.filter((m) => m.userID !== member.userID) };
      changed = true;
      render();
    } catch (error) {
      render(error.message);
    }
  }

  render();
  dialog.showModal();
}
