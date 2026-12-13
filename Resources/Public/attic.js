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
    const failed = [];
    for (const [i, file] of list.entries()) {
      title.textContent = `Uploading ${list.length - i} file${list.length - i === 1 ? "" : "s"}`;
      try {
        await upload(file, parentID, (fraction) => {
          bar.style.width = `${Math.round(fraction * 100)}%`;
          line.textContent = `${file.name} · ${Math.round(fraction * 100)}%`;
        });
      } catch (error) {
        failed.push(`${file.name}: ${error.message}`);
      }
    }
    if (failed.length) {
      // Keep the panel open with what went wrong; reload once they've read it.
      title.textContent = failed.length === list.length ? "Upload failed" : `${list.length - failed.length} of ${list.length} uploaded`;
      line.textContent = "";
      await alertDialog({
        title: failed.length === 1 ? "A file didn't upload" : `${failed.length} files didn't upload`,
        message: failed.join("\n"),
        confirmTitle: "OK",
      });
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

  // ---------- In-app dialogs and toasts: no browser prompt(), confirm() or alert() ----------

  function validName(value) {
    if (!value.trim()) return "Enter a name.";
    if (value.includes("/")) return "Names can't contain a slash.";
    if (value === "." || value === "..") return "Choose another name.";
    if (value.length > 255) return "That name is too long.";
    return null;
  }

  /// A small sheet with a title, an optional message and buttons. Resolves with what
  /// `build` hands to `finish`, or null when cancelled.
  function sheet({ title, message, destructive, confirmTitle = "OK", cancelTitle = "Cancel", body, onConfirm, wide }) {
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
      function showError(text) { error.textContent = text; error.hidden = false; }
      dialog.addEventListener("close", () => { dialog.remove(); resolve(result); });
      document.body.append(dialog);
      dialog.showModal();
      (dialog.querySelector("input") || confirmButton).focus();
    });
  }

  function confirmDialog(options) { return sheet(options); }

  function alertDialog({ title, message, confirmTitle = "OK" }) {
    return sheet({ title, message, confirmTitle, cancelTitle: null });
  }

  /// One text field. `action(value)` runs before the sheet closes, so a server error
  /// shows under the field instead of losing what they typed.
  function askText({ title, message, label, value = "", confirmTitle, validate, action, selectStem, type = "text" }) {
    const input = element("input", { type, value, autocomplete: "off", spellcheck: "false" });
    const field = element("label", { class: "field" }, label, input);
    const promise = sheet({
      title, message, confirmTitle, body: field,
      onConfirm: async ({ showError }) => {
        const text = type === "password" ? input.value : input.value.trim();
        const problem = validate ? validate(text) : null;
        if (problem) { showError(problem); input.setAttribute("aria-invalid", "true"); input.focus(); return undefined; }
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

  /// A password-protected link: choose the password, then copy the link right there.
  async function privateLinkDialog(id, name) {
    const password = element("input", { type: "password", autocomplete: "new-password", minlength: "6" });
    const reveal = element("button", { type: "button", class: "ghost reveal", onclick: () => {
      password.type = password.type === "password" ? "text" : "password";
      reveal.textContent = password.type === "password" ? "Show" : "Hide";
    } }, "Show");
    const body = element("div", {},
      element("label", { class: "field" }, "Password", element("span", { class: "password-wrap" }, password, reveal)),
      element("p", { class: "hint" }, "At least 6 characters. Attic keeps only a hash, so send the password separately from the link."));
    const link = await sheet({
      title: `Private link to “${name}”`,
      confirmTitle: "Create Link",
      body,
      onConfirm: async ({ showError }) => {
        if (password.value.length < 6) { showError("Use at least 6 characters."); return undefined; }
        return api("POST", `items/${id}/links`, { kind: "private", password: password.value, requireSignIn: false, allowDownload: true });
      },
    });
    if (!link) return;
    const url = element("input", { type: "text", value: link.url, readonly: "" });
    const copyButton = element("button", { type: "button", class: "primary", onclick: async () => {
      try { await copy(link.url); copyButton.textContent = "Copied"; } catch (e) { toast(e.message, "error"); }
    } }, "Copy Link");
    await sheet({
      title: "Link ready",
      message: "Anyone with the link and the password can open it. Manage it any time from Links.",
      confirmTitle: "Done",
      cancelTitle: null,
      body: element("span", { class: "copy-field" }, url, copyButton),
    });
  }

  /// A short message at the bottom of the window.
  function toast(message, kind = "info") {
    let stack = document.querySelector(".toasts");
    if (!stack) { stack = element("div", { class: "toasts", role: "status", "aria-live": "polite" }); document.body.append(stack); }
    const node = element("div", { class: `toast ${kind}` }, element("span", {}, message),
      element("button", { type: "button", class: "ghost", "aria-label": "Dismiss", onclick: () => node.remove() }, "×"));
    stack.append(node);
    setTimeout(() => node.classList.add("leaving"), 5200);
    setTimeout(() => node.remove(), 5600);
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
    document.querySelector("[data-action=new-folder]")?.addEventListener("click", () => {
      askText({
        title: "New Folder",
        label: "Name",
        value: "Untitled Folder",
        confirmTitle: "Create",
        validate: validName,
        action: async (name) => { await api("POST", "items", { parentID: folderID, name }); },
      }).then((name) => { if (name) location.reload(); });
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
            const next = await askText({
              title: "Rename",
              label: "Name",
              value: name,
              confirmTitle: "Rename",
              selectStem: true,
              validate: validName,
              action: async (value) => { if (value !== name) await api("PATCH", `items/${id}`, { name: value }); },
            });
            if (next && next !== name) location.reload();
            break;
          }
          case "delete": {
            const sure = await confirmDialog({
              title: `Move “${name}” to the trash?`,
              message: "You can restore it from Trash for 30 days. Anyone it's shared with loses it too.",
              confirmTitle: "Move to Trash",
              destructive: true,
            });
            if (!sure) return;
            await api("DELETE", `items/${id}`);
            // On a file's own page, go back to its folder; the file is in the trash now.
            if (document.querySelector(".viewer-page")) location.href = document.querySelector(".viewer-bar a[title=Close]").href;
            else location.reload();
            break;
          }
          case "copy-link": {
            const link = await api("POST", `items/${id}/links`, { kind: "public", requireSignIn: false, allowDownload: true });
            await copy(link.url);
            button.textContent = "Link copied";
            break;
          }
          case "private-link":
            await privateLinkDialog(id, name);
            break;
          case "share-with":
            await shareDialog(id, name);
            break;
          case "restore":
            await api("POST", `trash/${id}/restore`);
            location.reload();
            break;
          case "purge":
            if (!await confirmDialog({
              title: `Delete “${name}” for good?`,
              message: "It's removed from the disk, with its older versions. This can't be undone.",
              confirmTitle: "Delete Forever",
              destructive: true,
            })) return;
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
        toast(error.message, "error");
      }
    });
  }

  // ---------- Admin › People pages ----------

  function slugify(name) {
    return name.normalize("NFKD").replace(/[̀-ͯ]/g, "").toLowerCase()
      .replace(/[^a-z0-9._-]+/g, ".").replace(/^[._-]+|[._-]+$/g, "").replace(/\.{2,}/g, ".").slice(0, 32);
  }

  function strength(password) {
    if (!password) return [0, "At least 10 characters"];
    if (password.length < 10) return [1, `${10 - password.length} more character${10 - password.length === 1 ? "" : "s"}`];
    let score = 2;
    const kinds = [/[a-z]/, /[A-Z]/, /\d/, /[^A-Za-z0-9]/].filter((r) => r.test(password)).length;
    if (password.length >= 14 || kinds >= 3) score = 3;
    if (password.length >= 16 && kinds >= 2) score = 4;
    return [score, ["", "Too short", "Okay", "Strong", "Very strong"][score]];
  }

  function suggestPassword() {
    const words = ["amber", "attic", "birch", "cedar", "comet", "delta", "ember", "fable", "harbor", "indigo", "juniper", "lantern",
      "maple", "meadow", "nimbus", "orbit", "pebble", "quartz", "river", "saffron", "summit", "thistle", "velvet", "willow"];
    const pick = () => words[crypto.getRandomValues(new Uint32Array(1))[0] % words.length];
    const n = crypto.getRandomValues(new Uint32Array(1))[0] % 90 + 10;
    return `${pick()}-${pick()}-${pick()}-${n}`;
  }

  function wirePasswordFields(root) {
    root.querySelectorAll("[data-reveal]").forEach((button) => button.addEventListener("click", () => {
      const input = button.parentElement.querySelector("input");
      input.type = input.type === "password" ? "text" : "password";
      button.textContent = input.type === "password" ? "Show" : "Hide";
      button.setAttribute("aria-label", input.type === "password" ? "Show password" : "Hide password");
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
      field.type = "text";
      const reveal = field.parentElement.querySelector("[data-reveal]");
      if (reveal) reveal.textContent = "Hide";
      update();
      copy(password).then(() => toast("Password suggested and copied. Keep it somewhere safe to pass along.")).catch(() => {});
    });
    update();
  }

  function wireNewPerson() {
    const form = document.querySelector("[data-new-person]");
    if (!form) return;
    const name = form.querySelector("[data-name]");
    const username = form.querySelector("[data-username]");
    const hint = form.querySelector("[data-username-hint]");
    const out = (key) => document.querySelector(`[data-summary-${key}]`);
    let usernameTouched = username.value !== "";
    username.dataset.serverInvalid = String(username.getAttribute("aria-invalid") === "true");
    form.querySelectorAll("input[aria-invalid=true]").forEach((input) => input.addEventListener("input", () => {
      input.removeAttribute("aria-invalid");
      input.dataset.serverInvalid = "false";
    }, { once: true }));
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
      out("initials").textContent = n ? initials(n) : "?";
      out("name").textContent = n || "New person";
      out("username").textContent = "@" + (u || "username");
      out("folder").textContent = u || "username";
      const valid = /^[a-z0-9][a-z0-9._-]{1,31}$/.test(u);
      // Keep the server's mark (a taken name) until they change the field.
      if (u && !valid) username.setAttribute("aria-invalid", "true");
      else if (username.dataset.serverInvalid !== "true") username.removeAttribute("aria-invalid");
      hint.classList.toggle("bad", Boolean(u) && !valid);
      const role = form.querySelector("input[name=role]:checked");
      out("role-out").textContent = role?.dataset.summaryRole || "Member";
      const mode = form.querySelector("input[name=quotaMode]:checked")?.value;
      const gb = form.querySelector("[data-quota-gb]").value;
      const defaultLabel = form.querySelector("input[name=quotaMode][value=default] + span em")?.textContent;
      out("quota").textContent = mode === "none" ? "No limit" : mode === "custom" ? (gb ? `${gb} GB` : "—") : (defaultLabel || "Server default");
      out("links").textContent = form.querySelector("input[name=canSharePublic]").checked ? "Allowed" : "Off";
      const access = form.querySelector("input[name=access]:checked")?.value;
      out("access").textContent = access === "password" ? "Password set now" : "Invite link";
      const submit = form.querySelector("button[type=submit]");
      submit.textContent = access === "password" ? submit.dataset.submitLabelPassword : submit.dataset.submitLabelInvite;
      form.querySelectorAll("input[name=password], input[name=confirm]").forEach((i) => { i.required = access === "password"; });
    }
    refresh();
  }

  function wirePeopleList() {
    const tools = document.querySelector("[data-people-filter]");
    if (!tools) return;
    const rows = [...document.querySelectorAll("table.people tbody tr")];
    const text = tools.querySelector("[data-filter-text]");
    const empty = document.querySelector("[data-filter-empty]");
    let filter = "all";
    const apply = () => {
      const q = text.value.trim().toLowerCase();
      let shown = 0;
      for (const row of rows) {
        const matchesFilter = filter === "all"
          || (filter === "admins" && (row.dataset.role === "admin" || row.dataset.role === "owner"))
          || row.dataset.status === filter;
        const visible = matchesFilter && (!q || row.dataset.search.toLowerCase().includes(q));
        row.hidden = !visible;
        if (visible) shown++;
      }
      empty.hidden = shown > 0;
    };
    text.addEventListener("input", apply);
    tools.querySelectorAll("[data-filter]").forEach((button) => button.addEventListener("click", () => {
      filter = button.dataset.filter;
      tools.querySelectorAll("[data-filter]").forEach((b) => b.setAttribute("aria-pressed", String(b === button)));
      apply();
    }));
    // The whole row opens the person, not just their name.
    document.querySelector("table.people").addEventListener("click", (event) => {
      if (event.target.closest("a, button")) return;
      const row = event.target.closest("tr[data-href]");
      if (row) location.href = row.dataset.href;
    });
  }

  function wireAdmin() {
    wirePeopleList();
    wireNewPerson();
    const join = document.querySelector("[data-join]");
    if (join) wirePasswordFields(join);
    const password = document.querySelector("form.settings input[name=password]");
    if (password && !join) wirePasswordFields(password.form);
    // Delete: the button wakes up once the username is typed exactly.
    const del = document.querySelector("[data-confirm-delete]");
    if (del) {
      const input = del.querySelector("input[name=confirmUsername]");
      const button = del.querySelector("[data-confirm-button]");
      input.addEventListener("input", () => { button.disabled = input.value.trim().toLowerCase() !== del.dataset.confirmDelete; });
    }
    document.querySelectorAll("[data-select-on-focus]").forEach((i) => i.addEventListener("focus", () => i.select()));
    const share = document.querySelector("[data-share-invite]");
    if (share && navigator.share) {
      share.hidden = false;
      share.addEventListener("click", () => navigator.share({ title: share.dataset.title, text: share.dataset.text }).catch(() => {}));
    }
    // The account-off form asks first, in a sheet.
    document.querySelectorAll("form[action$='/status']").forEach((form) => {
      if (form.querySelector("input[name=status]").value !== "off") return;
      form.addEventListener("submit", async (event) => {
        if (form.dataset.confirmed) return;
        event.preventDefault();
        const name = document.querySelector(".person-id h1")?.childNodes[0]?.textContent.trim() || "this person";
        if (await confirmDialog({
          title: `Turn off ${name}'s account?`,
          message: "Every device is signed out right away and they can't sign in. Their files, shares and links stay, and you can turn it back on any time.",
          confirmTitle: "Turn Off",
          destructive: true,
        })) { form.dataset.confirmed = "1"; form.submit(); }
      });
    });
    if (new URLSearchParams(location.search).get("welcome")) toast("Welcome to Attic. Your space is ready.");
  }

  document.addEventListener("DOMContentLoaded", () => {
    wireFolderPage();
    wireItemActions();
    wireAdmin();
  });

  return { api, upload, copy, toast, confirmDialog, askText };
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
