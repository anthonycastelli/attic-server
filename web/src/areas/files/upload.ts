import { committing, del, post, putBytes, retrying } from "../../lib/api";
import { sha256 } from "../../lib/sha256";

interface UploadSession {
  id: string;
  chunkSize: number;
  chunkCount: number;
  receivedChunks?: number[];
}

/// Where a file goes: a new file in a folder, or the new content of one that's there.
export type Destination = { parentID: string; name: string } | { itemID: string };

/// Uploads a file in the chunks the server asks for, then commits it.
/// `onProgress` gets the fraction sent so far, 0...1.
export async function upload(file: File, to: Destination, onProgress: (fraction: number) => void): Promise<unknown> {
  const hash = await sha256(file);
  const session = await retrying(() => post<UploadSession>("uploads", { ...to, size: file.size, sha256: hash }));
  try {
    const received = new Set(session.receivedChunks ?? []);
    for (let index = 0; index < session.chunkCount; index++) {
      const start = index * session.chunkSize;
      const end = Math.min(file.size, start + session.chunkSize);
      if (!received.has(index)) {
        await retrying(() => putBytes(`/api/v1/uploads/${session.id}/chunks/${index}`, file.slice(start, end)));
      }
      onProgress(end / Math.max(file.size, 1));
    }
    return await committing(() => post(`uploads/${session.id}/commit`));
  } catch (error) {
    // Don't leave what was sent taking up space on the server for a day.
    void del(`uploads/${session.id}`).catch(() => undefined);
    throw error;
  }
}
