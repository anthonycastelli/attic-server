import { useCallback, useState } from "react";
import { useDialogs } from "../../components/dialogs";
import { errorMessage } from "../../lib/api";
import { upload } from "./upload";

interface Progress {
  title: string;
  percent: number;
  line: string;
}

/// Uploading files into a folder, with progress in the panel at the bottom right. Files go
/// one at a time; any that fail are listed in an alert, so they can read what went wrong.
export function useUploads(done: () => void) {
  const dialogs = useDialogs();
  const [progress, setProgress] = useState<Progress>();

  const start = useCallback(async (files: FileList | File[], parentID: string) => {
    const list = [...files];
    if (!list.length) return;
    const failed: string[] = [];
    for (const [i, file] of list.entries()) {
      const left = list.length - i;
      const title = `Uploading ${left} file${left === 1 ? "" : "s"}`;
      setProgress({ title, percent: 0, line: `${file.name} · 0%` });
      try {
        await upload(file, parentID, (fraction) => {
          const percent = Math.round(fraction * 100);
          setProgress({ title, percent, line: `${file.name} · ${percent}%` });
        });
      } catch (error) {
        failed.push(`${file.name}: ${errorMessage(error)}`);
      }
    }
    if (failed.length) {
      setProgress((current) => ({
        title: failed.length === list.length ? "Upload failed" : `${list.length - failed.length} of ${list.length} uploaded`,
        percent: current?.percent ?? 0,
        line: "",
      }));
      await dialogs.alert({
        title: failed.length === 1 ? "A file didn't upload" : `${failed.length} files didn't upload`,
        message: <span style={{ whiteSpace: "pre-line" }}>{failed.join("\n")}</span>,
      });
    }
    setProgress(undefined);
    done();
  }, [dialogs, done]);

  const panel = (
    <div className={`uploads${progress ? " active" : ""}`}>
      <strong>{progress?.title ?? "Uploading"}</strong>
      <div className="progress"><span style={{ width: `${progress?.percent ?? 0}%` }} /></div>
      <div className="line small">{progress?.line}</div>
    </div>
  );
  return { start, panel, busy: progress !== undefined };
}
