// Attic's web pages: actions call the same JSON API as the apps, with the session cookie.
// Every request carries X-Attic-Web, which the server requires for cookie-signed changes.
const attic = (() => {
  const headers = { "X-Attic-Web": "1" };

  async function api(method, path, body) {
    const options = { method, headers: { ...headers }, credentials: "same-origin" };
    if (body !== undefined) {
      options.headers["Content-Type"] = "application/json";
      options.body = JSON.stringify(body);
    }
    const response = await fetch("/api/v1/" + path, options);
    if (!response.ok) {
      let reason = response.statusText;
      try { reason = (await response.json()).reason || reason; } catch {}
      throw new Error(reason);
    }
    return response.status === 204 ? null : response.json();
  }

  async function sha256(file) {
    const hex = (bytes) => [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
    // Browsers offer crypto.subtle only on HTTPS pages (and localhost).
    if (window.crypto && crypto.subtle) {
      return hex(new Uint8Array(await crypto.subtle.digest("SHA-256", await file.arrayBuffer())));
    }
    // Over plain http, as on the home address before HTTPS is set up: hash it here, a
    // slice at a time, so a large file isn't read into memory at once.
    const hasher = sha256Hasher();
    const slice = 8 * 1024 * 1024;
    for (let start = 0; start < file.size; start += slice) {
      hasher.update(new Uint8Array(await file.slice(start, start + slice).arrayBuffer()));
    }
    return hex(hasher.finish());
  }

  /// SHA-256 (FIPS 180-4) for when crypto.subtle isn't available.
  function sha256Hasher() {
    const K = new Uint32Array([
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]);
    const H = new Uint32Array([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);
    const W = new Uint32Array(64);
    const block = new Uint8Array(64);
    let filled = 0, length = 0;
    const rotr = (x, n) => (x >>> n) | (x << (32 - n));
    function compress(b) {
      for (let i = 0; i < 16; i++) W[i] = (b[i * 4] << 24) | (b[i * 4 + 1] << 16) | (b[i * 4 + 2] << 8) | b[i * 4 + 3];
      for (let i = 16; i < 64; i++) {
        const s0 = rotr(W[i - 15], 7) ^ rotr(W[i - 15], 18) ^ (W[i - 15] >>> 3);
        const s1 = rotr(W[i - 2], 17) ^ rotr(W[i - 2], 19) ^ (W[i - 2] >>> 10);
        W[i] = (W[i - 16] + s0 + W[i - 7] + s1) | 0;
      }
      let [a, b2, c, d, e, f, g, h] = H;
      for (let i = 0; i < 64; i++) {
        const t1 = (h + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + W[i]) | 0;
        const t2 = ((rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b2) ^ (a & c) ^ (b2 & c))) | 0;
        h = g; g = f; f = e; e = (d + t1) | 0; d = c; c = b2; b2 = a; a = (t1 + t2) | 0;
      }
      H[0] += a; H[1] += b2; H[2] += c; H[3] += d; H[4] += e; H[5] += f; H[6] += g; H[7] += h;
    }
    return {
      update(bytes) {
        length += bytes.length;
        let i = 0;
        if (filled) {
          const take = Math.min(64 - filled, bytes.length);
          block.set(bytes.subarray(0, take), filled); filled += take; i = take;
          if (filled < 64) return;
          compress(block); filled = 0;
        }
        for (; i + 64 <= bytes.length; i += 64) compress(bytes.subarray(i, i + 64));
        block.set(bytes.subarray(i)); filled = bytes.length - i;
      },
      finish() {
        const bits = length * 8;
        const tail = new Uint8Array(filled + 9 <= 64 ? 64 : 128);
        tail.set(block.subarray(0, filled)); tail[filled] = 0x80;
        const view = new DataView(tail.buffer);
        view.setUint32(tail.length - 8, Math.floor(bits / 2 ** 32));
        view.setUint32(tail.length - 4, bits >>> 0);
        for (let i = 0; i < tail.length; i += 64) compress(tail.subarray(i, i + 64));
        const out = new Uint8Array(32);
        const outView = new DataView(out.buffer);
        H.forEach((word, i) => outView.setUint32(i * 4, word));
        return out;
      },
    };
  }

  async function upload(file, parentID, onProgress) {
    const hash = await sha256(file);
    const session = await api("POST", "uploads", { parentID, name: file.name, size: file.size, sha256: hash });
    for (let index = 0; index < session.chunkCount; index++) {
      const start = index * session.chunkSize;
      const chunk = file.slice(start, Math.min(file.size, start + session.chunkSize));
      const response = await fetch(`/api/v1/uploads/${session.id}/chunks/${index}`, {
        method: "PUT", headers: { ...headers, "Content-Type": "application/octet-stream" }, body: chunk, credentials: "same-origin",
      });
      if (!response.ok) throw new Error((await response.json()).reason);
      onProgress((start + chunk.size) / Math.max(file.size, 1));
    }
    return api("POST", `uploads/${session.id}/commit`);
  }

  function uploadPanel() { return document.querySelector(".uploads"); }

  async function uploadFiles(files, parentID) {
    const panel = uploadPanel();
    panel.classList.add("active");
    const title = panel.querySelector("strong");
    const bar = panel.querySelector(".progress > span");
    const line = panel.querySelector(".line");
    const list = [...files];
    for (const [i, file] of list.entries()) {
      title.textContent = `Uploading ${list.length - i} file${list.length - i === 1 ? "" : "s"}`;
      try {
        await upload(file, parentID, (fraction) => {
          bar.style.width = `${Math.round(fraction * 100)}%`;
          line.textContent = `${file.name} · ${Math.round(fraction * 100)}%`;
        });
      } catch (error) {
        alert(`${file.name}: ${error.message}`);
      }
    }
    location.reload();
  }

  // The Clipboard API needs a secure page (HTTPS or localhost). At home over plain
  // http://<nas>:8080, fall back to copying from a hidden, selected text field.
  async function copy(text) {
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

  function wireFolderPage() {
    const page = document.querySelector("[data-folder]");
    if (!page) return;
    const folderID = page.dataset.folder;
    const input = document.querySelector("#upload-input");
    document.querySelectorAll("[data-action=upload]").forEach((b) => b.addEventListener("click", () => input.click()));
    input?.addEventListener("change", () => uploadFiles(input.files, folderID));
    const zone = document.querySelector(".dropzone");
    if (zone) {
      ["dragenter", "dragover"].forEach((e) => document.addEventListener(e, (ev) => { ev.preventDefault(); zone.classList.add("over"); }));
      ["dragleave", "drop"].forEach((e) => document.addEventListener(e, (ev) => { ev.preventDefault(); zone.classList.remove("over"); }));
      document.addEventListener("drop", (ev) => { if (ev.dataTransfer.files.length) uploadFiles(ev.dataTransfer.files, folderID); });
    }
    document.querySelector("[data-action=new-folder]")?.addEventListener("click", async () => {
      const name = prompt("Folder name");
      if (!name) return;
      try { await api("POST", "items", { parentID: folderID, name }); location.reload(); } catch (e) { alert(e.message); }
    });
  }

  function element(tag, attributes = {}, ...children) {
    const node = document.createElement(tag);
    for (const [key, value] of Object.entries(attributes)) {
      if (key === "class") node.className = value;
      else if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
      else node.setAttribute(key, value);
    }
    node.append(...children.filter((child) => child !== null && child !== undefined));
    return node;
  }

  const roleNames = { editor: "Can edit", viewer: "Can view" };

  // Share with…: who has a folder, and a picker of the server's other accounts to add.
  async function shareDialog(id, name) {
    const [info, people] = await Promise.all([api("GET", `items/${id}/sharing`), api("GET", "people")]);
    let state = info;
    let changed = false;
    const dialog = element("dialog", { class: "share-dialog", "aria-label": `Share ${name}` });
    document.body.append(dialog);
    dialog.addEventListener("close", () => { dialog.remove(); if (changed) location.reload(); });

    function render(error) {
      const members = state.members || [];
      const memberIDs = new Set(members.map((m) => m.userID));
      const available = people.filter((p) => !memberIDs.has(p.id));
      const canInvite = state.canInvite !== false;
      const list = members.length
        ? element("ul", { class: "share-members" }, ...members.map((m) => element("li", {},
            element("span", { class: "avatar small" }, initials(m.displayName)),
            element("span", { class: "who" }, m.displayName, element("span", { class: "muted" }, "@" + m.username)),
            element("span", { class: "muted role" }, m.isOwner ? "Owner" : roleNames[m.role]),
            canInvite && !m.isOwner
              ? element("button", { class: "ghost small danger", type: "button", onclick: () => remove(m) }, "Remove")
              : element("span"),
          )))
        : element("p", { class: "muted" }, "Only you have this folder. Add people and it appears at the top of their Attic, on every device they use.");

      let add = null;
      if (!canInvite) {
        add = element("p", { class: "notice" }, "This folder is inside a shared folder, so it's shared with the same people. Open the shared folder to change who has it.");
      } else if (people.length === 0) {
        add = element("p", { class: "notice" }, "No one else has an account on this server yet. An admin can invite people in Admin › People.");
      } else if (available.length === 0) {
        add = element("p", { class: "muted" }, "Everyone on this server already has this folder.");
      } else {
        const person = element("select", { name: "person", "aria-label": "Person" },
          ...available.map((p) => element("option", { value: p.username }, `${p.displayName} (@${p.username})`)));
        const role = element("select", { name: "role", "aria-label": "Access" },
          element("option", { value: "editor" }, roleNames.editor), element("option", { value: "viewer" }, roleNames.viewer));
        add = element("form", { class: "share-add", onsubmit: (event) => { event.preventDefault(); invite(person.value, role.value); } },
          person, role, element("button", { class: "primary", type: "submit" }, "Add"));
      }

      dialog.replaceChildren(...[
        element("h2", {}, `Share “${name}”`),
        element("p", { class: "muted small" }, "People you add see this folder at the top of their Attic. Editors can change files; viewers can only open them."),
        list,
        error ? element("p", { class: "error" }, error) : null,
        add,
        element("div", { class: "dialog-actions" }, element("button", { type: "button", onclick: () => dialog.close() }, "Done")),
      ].filter(Boolean));
    }

    async function invite(username, role) {
      try { state = { ...state, ...(await api("POST", `items/${id}/share`, { username, role })) }; changed = true; render(); }
      catch (error) { render(error.message); }
    }

    async function remove(member) {
      if (!confirm(`Remove ${member.displayName}? The folder disappears from their Attic.`)) return;
      try {
        await api("DELETE", `spaces/${state.spaceID}/members/${member.userID}`);
        state = { ...state, members: state.members.filter((m) => m.userID !== member.userID) };
        changed = true;
        render();
      } catch (error) { render(error.message); }
    }

    render();
    dialog.showModal();
  }

  function initials(name) {
    return name.split(/\s+/).filter(Boolean).slice(0, 2).map((part) => part[0].toUpperCase()).join("");
  }

  function wireItemActions() {
    document.addEventListener("click", async (event) => {
      const button = event.target.closest("[data-item-action]");
      if (!button) return;
      const id = button.dataset.id;
      const name = button.dataset.name;
      try {
        switch (button.dataset.itemAction) {
          case "rename": {
            const next = prompt("Rename", name);
            if (!next || next === name) return;
            await api("PATCH", `items/${id}`, { name: next });
            location.reload();
            break;
          }
          case "delete":
            if (!confirm(`Move “${name}” to the trash? You can restore it for 30 days.`)) return;
            await api("DELETE", `items/${id}`);
            // On a file's own page, go back to its folder; the file is in the trash now.
            if (document.querySelector(".viewer-page")) location.href = document.querySelector(".viewer-bar a[title=Close]").href;
            else location.reload();
            break;
          case "copy-link": {
            const link = await api("POST", `items/${id}/links`, { kind: "public", requireSignIn: false, allowDownload: true });
            await copy(link.url);
            button.textContent = "Link copied";
            break;
          }
          case "private-link": {
            const password = prompt("Password for this link (at least 6 characters). Attic keeps only a hash, so send it separately.");
            if (!password) return;
            const link = await api("POST", `items/${id}/links`, { kind: "private", password, requireSignIn: false, allowDownload: true });
            await copy(link.url);
            button.textContent = "Private link copied";
            break;
          }
          case "share-with":
            await shareDialog(id, name);
            break;
          case "restore":
            await api("POST", `trash/${id}/restore`);
            location.reload();
            break;
          case "purge":
            if (!confirm(`Delete “${name}” for good? This can't be undone.`)) return;
            await api("DELETE", `trash/${id}`);
            location.reload();
            break;
          case "revoke-link":
            await api("DELETE", button.dataset.admin ? `admin/links/${id}` : `links/${id}`);
            location.reload();
            break;
          case "restore-version":
            await api("POST", `items/${id}/versions/${button.dataset.version}/restore`);
            location.reload();
            break;
        }
      } catch (error) {
        alert(error.message);
      }
    });
  }

  function wireAdmin() {
    document.querySelector("[data-action=invite]")?.addEventListener("click", async () => {
      const username = prompt("Username for the new person");
      if (!username) return;
      const displayName = prompt("Their name", username) || username;
      try {
        const created = await api("POST", "admin/users", { username, displayName, role: "member", canSharePublic: true });
        prompt("Send them this invite. The code works once, for 14 days.", `${created.inviteURL}  (code ${created.inviteCode})`);
        location.reload();
      } catch (e) { alert(e.message); }
    });
    document.addEventListener("click", async (event) => {
      const button = event.target.closest("[data-user-action]");
      if (!button) return;
      const id = button.dataset.id;
      try {
        switch (button.dataset.userAction) {
          case "quota": {
            const gb = prompt("Quota in GB (empty for none)", button.dataset.quota || "");
            if (gb === null) return;
            const body = gb.trim() === "" ? { clearQuota: true } : { quotaBytes: Math.round(parseFloat(gb) * 1e9) };
            await api("PATCH", `admin/users/${id}`, body);
            break;
          }
          case "disable":
            await api("PATCH", `admin/users/${id}`, { status: button.dataset.status === "disabled" ? "active" : "disabled" });
            break;
          case "set-password":
            location.href = `/admin/users/${id}/password`;
            return;
          case "reset": {
            const invite = await api("POST", `admin/users/${id}/invite`);
            prompt("New one-time code. They open it in the app and choose a new password.", `${invite.inviteURL}  (code ${invite.inviteCode})`);
            break;
          }
          case "delete":
            if (!confirm("Delete this account? Their files are held for 30 days, then removed.")) return;
            await api("DELETE", `admin/users/${id}`);
            break;
        }
        location.reload();
      } catch (e) { alert(e.message); }
    });
  }

  document.addEventListener("DOMContentLoaded", () => {
    wireFolderPage();
    wireItemActions();
    wireAdmin();
  });

  return { api, upload, copy };
})();

// Copy buttons: <button data-copy="text">.
document.addEventListener('click', async (event) => {
  const button = event.target.closest('[data-copy]');
  if (!button) return;
  event.preventDefault();
  const label = button.textContent;
  try {
    await attic.copy(button.dataset.copy);
    button.textContent = 'Copied';
  } catch {
    button.textContent = 'Select and copy the text';
  }
  setTimeout(() => { button.textContent = label; }, 1500);
});

// Appearance (system, light, dark) and the list or grid view, remembered in this browser.
(() => {
  const root = document.documentElement;
  const order = ["auto", "light", "dark"];
  const names = { auto: "Appearance: System", light: "Appearance: Light", dark: "Appearance: Dark" };
  const current = () => root.dataset.theme || "auto";
  document.addEventListener("click", (event) => {
    const themeButton = event.target.closest("[data-action=theme]");
    if (themeButton) setTheme(order[(order.indexOf(current()) + 1) % order.length]);
    const themeChoice = event.target.closest("[data-set-theme]");
    if (themeChoice) setTheme(themeChoice.dataset.setTheme);
    const viewButton = event.target.closest("[data-set-view]");
    if (viewButton) setView(viewButton.dataset.setView, true);
    // Close the account menu when clicking elsewhere.
    document.querySelectorAll("details.menu[open]").forEach((menu) => { if (!menu.contains(event.target)) menu.open = false; });
  });

  function setTheme(theme) {
    if (!order.includes(theme)) return;
    if (theme === "auto") delete root.dataset.theme; else root.dataset.theme = theme;
    try { theme === "auto" ? localStorage.removeItem("attic-theme") : localStorage.setItem("attic-theme", theme); } catch {}
    showTheme();
  }

  // Keep the top-bar button and the Account page's choice in step with the theme.
  function showTheme() {
    const theme = current();
    document.querySelectorAll("[data-action=theme]").forEach((b) => { b.title = names[theme]; b.setAttribute("aria-label", names[theme]); });
    document.querySelectorAll("[data-set-theme]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.setTheme === theme)));
  }

  function setView(view, remember) {
    const browser = document.querySelector("[data-browser]");
    if (!browser) return;
    browser.dataset.view = view;
    browser.querySelectorAll("[data-set-view]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.setView === view)));
    if (remember) try { localStorage.setItem("attic-view", view); } catch {}
  }

  document.addEventListener("DOMContentLoaded", () => {
    let saved = null;
    try { saved = localStorage.getItem("attic-view"); } catch {}
    if (saved === "grid" || saved === "list") setView(saved, false);
    showTheme();
  });
})();

// The setup wizard's time zone: until one is saved, suggest the browser's own.
document.addEventListener('DOMContentLoaded', () => {
  const select = document.querySelector('select[data-suggest-zone]');
  if (!select) return;
  const zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  if (zone && [...select.options].some((option) => option.value === zone)) select.value = zone;
});
