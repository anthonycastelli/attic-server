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
    // Whole-file hashing in the browser; fine for family-sized files.
    const buffer = await file.arrayBuffer();
    const digest = await crypto.subtle.digest("SHA-256", buffer);
    return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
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

  async function copy(text) {
    await navigator.clipboard.writeText(text);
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
          case "share": {
            const username = prompt(`Share “${name}” with (username)`);
            if (!username) return;
            const role = confirm("Let them change files? OK for editor, Cancel for viewer.") ? "editor" : "viewer";
            await api("POST", `items/${id}/share`, { username, role });
            location.reload();
            break;
          }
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
  try {
    await navigator.clipboard.writeText(button.dataset.copy);
    const label = button.textContent;
    button.textContent = 'Copied';
    setTimeout(() => { button.textContent = label; }, 1500);
  } catch { /* Clipboard needs HTTPS; the text stays selectable. */ }
});

// Appearance (system, light, dark) and the list or grid view, remembered in this browser.
(() => {
  const root = document.documentElement;
  const order = ["auto", "light", "dark"];
  const names = { auto: "Appearance: System", light: "Appearance: Light", dark: "Appearance: Dark" };
  const current = () => root.dataset.theme || "auto";
  document.addEventListener("click", (event) => {
    const themeButton = event.target.closest("[data-action=theme]");
    if (themeButton) {
      const next = order[(order.indexOf(current()) + 1) % order.length];
      if (next === "auto") delete root.dataset.theme; else root.dataset.theme = next;
      try { next === "auto" ? localStorage.removeItem("attic-theme") : localStorage.setItem("attic-theme", next); } catch {}
      themeButton.title = names[next];
      themeButton.setAttribute("aria-label", names[next]);
    }
    const viewButton = event.target.closest("[data-set-view]");
    if (viewButton) setView(viewButton.dataset.setView, true);
    // Close the account menu when clicking elsewhere.
    document.querySelectorAll("details.menu[open]").forEach((menu) => { if (!menu.contains(event.target)) menu.open = false; });
  });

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
    const themeButton = document.querySelector("[data-action=theme]");
    if (themeButton) themeButton.title = names[current()];
  });
})();
