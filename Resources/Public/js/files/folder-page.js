// A folder's page: Upload, dropping files anywhere on the page, and New Folder.
import { api } from "../lib/api.js";
import { askText } from "../lib/dialogs.js";
import { validName } from "../lib/names.js";
import { uploadFiles } from "./uploads.js";

export function wireFolderPage() {
  const page = document.querySelector("[data-folder]");
  if (!page) return;
  const folderID = page.dataset.folder;

  const input = document.querySelector("#upload-input");
  document.querySelectorAll("[data-action=upload]").forEach((button) => button.addEventListener("click", () => input.click()));
  input?.addEventListener("change", () => uploadFiles(input.files, folderID));

  const zone = document.querySelector(".dropzone");
  if (zone) {
    const over = (on) => (event) => { event.preventDefault(); zone.classList.toggle("over", on); };
    document.addEventListener("dragenter", over(true));
    document.addEventListener("dragover", over(true));
    document.addEventListener("dragleave", over(false));
    document.addEventListener("drop", over(false));
    document.addEventListener("drop", (event) => {
      if (event.dataTransfer.files.length) uploadFiles(event.dataTransfer.files, folderID);
    });
  }

  document.querySelector("[data-action=new-folder]")?.addEventListener("click", async () => {
    const name = await askText({
      title: "New Folder",
      label: "Name",
      value: "Untitled Folder",
      confirmTitle: "Create",
      validate: validName,
      action: async (name) => { await api("POST", "items", { parentID: folderID, name }); },
    });
    if (name) location.reload();
  });
}
