import { useCallback, useRef, useState } from "react";
import { useDialogs } from "../../components/dialogs";
import { errorMessage, get } from "../../lib/api";
import type { ItemPage, Row } from "./types";
import { type Destination, upload } from "./upload";

interface Progress {
  title: string;
  percent: number;
  line: string;
}

/// Uploading files into a folder, with progress in the panel at the bottom right. Files go
/// one at a time, and files added meanwhile wait their turn. Names already in the folder are
/// asked about before anything is sent. Any that fail are listed in an alert.
export function useUploads(done: () => void) {
  const dialogs = useDialogs();
  const [progress, setProgress] = useState<Progress>();
  // The page as it is when an upload ends, which may be another folder by then.
  const latestDone = useRef(done);
  latestDone.current = done;

  /// Where each file goes, or undefined for the ones to leave out.
  const plan = useCallback(async (files: File[], parentID: string): Promise<[File, Destination][]> => {
    let rows: Row[] = [];
    try {
      rows = (await get<ItemPage>(`web/browse/${parentID}`)).folder?.items ?? [];
    } catch {
      // The upload itself says what's wrong.
    }
    const there = new Map(rows.map((row) => [row.name, row]));
    const taken = files.filter((file) => there.has(file.name));
    let answer: string | null = "both";
    if (taken.length) {
      const canReplace = taken.every((file) => there.get(file.name)?.isFile);
      const both = { value: "both", title: "Keep both", detail: "The new ones get a number after the name." };
      const replace = { value: "replace", title: "Replace", detail: "The old content stays under Versions, if this server keeps them." };
      answer = await dialogs.choose({
        title: taken.length === 1 ? `“${taken[0].name}” is already here` : `${taken.length} of these names are already here`,
        message: taken.length > 1
          ? taken.slice(0, 5).map((file) => file.name).join(", ") + (taken.length > 5 ? ` and ${taken.length - 5} more` : "") : undefined,
        confirmTitle: "Upload",
        cancelTitle: taken.length === files.length ? "Cancel" : "Skip These",
        options: canReplace ? [both, replace] : [both],
      });
    }
    const names = new Set(there.keys());
    const result: [File, Destination][] = [];
    for (const file of files) {
      const existing = there.get(file.name);
      if (existing && answer === null) continue;
      if (existing && answer === "replace") {
        result.push([file, { itemID: existing.id }]);
        continue;
      }
      const name = freeName(file.name, names);
      names.add(name);
      result.push([file, { parentID, name }]);
    }
    return result;
  }, [dialogs]);

  const run = useCallback(async (files: File[], parentID: string) => {
    const list = await plan(files, parentID);
    if (!list.length) return;
    const failed: string[] = [];
    for (const [i, [file, to]] of list.entries()) {
      const left = list.length - i;
      const title = `Uploading ${left} file${left === 1 ? "" : "s"}`;
      setProgress({ title, percent: 0, line: `${file.name} · 0%` });
      try {
        await upload(file, to, (fraction) => {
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
    latestDone.current();
  }, [dialogs, plan]);

  // One batch at a time: files dropped during an upload go after it.
  const queue = useRef(Promise.resolve());
  const start = useCallback((files: FileList | File[], parentID: string) => {
    const list = [...files];
    if (!list.length) return queue.current;
    queue.current = queue.current.then(() => run(list, parentID)).catch(() => undefined);
    return queue.current;
  }, [run]);

  const panel = (
    <div className={`uploads${progress ? " active" : ""}`}>
      <strong>{progress?.title ?? "Uploading"}</strong>
      <div className="progress"><span style={{ width: `${progress?.percent ?? 0}%` }} /></div>
      <div className="line small">{progress?.line}</div>
    </div>
  );
  return { start, panel, busy: progress !== undefined };
}

/// "Report.pdf", or "Report 2.pdf" and so on when that's taken.
function freeName(name: string, taken: Set<string>): string {
  if (!taken.has(name)) return name;
  const dot = name.lastIndexOf(".");
  const stem = dot > 0 ? name.slice(0, dot) : name;
  const ext = dot > 0 ? name.slice(dot) : "";
  for (let number = 2; ; number++) {
    const candidate = `${stem} ${number}${ext}`;
    if (!taken.has(candidate)) return candidate;
  }
}
