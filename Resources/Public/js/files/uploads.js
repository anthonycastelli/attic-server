// Uploading files into a folder, with progress in the panel at the bottom right.
import { upload } from "../lib/api.js";
import { alertDialog } from "../lib/dialogs.js";

/// Uploads the files one at a time, then reloads the folder. Any that fail are listed in a
/// sheet first, so they can read what went wrong.
export async function uploadFiles(files, parentID) {
  const panel = document.querySelector(".uploads");
  panel.classList.add("active");
  const title = panel.querySelector("strong");
  const bar = panel.querySelector(".progress > span");
  const line = panel.querySelector(".line");
  const list = [...files];
  const failed = [];

  for (const [i, file] of list.entries()) {
    const left = list.length - i;
    title.textContent = `Uploading ${left} file${left === 1 ? "" : "s"}`;
    try {
      await upload(file, parentID, (fraction) => {
        const percent = Math.round(fraction * 100);
        bar.style.width = `${percent}%`;
        line.textContent = `${file.name} · ${percent}%`;
      });
    } catch (error) {
      failed.push(`${file.name}: ${error.message}`);
    }
  }

  if (failed.length) {
    title.textContent = failed.length === list.length ? "Upload failed" : `${list.length - failed.length} of ${list.length} uploaded`;
    line.textContent = "";
    await alertDialog({
      title: failed.length === 1 ? "A file didn't upload" : `${failed.length} files didn't upload`,
      message: failed.join("\n"),
    });
  }
  location.reload();
}
