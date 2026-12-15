import { post, putBytes } from "../../lib/api";
import { sha256 } from "../../lib/sha256";

interface UploadSession {
  id: string;
  chunkSize: number;
  chunkCount: number;
  receivedChunks?: number[];
}

/// Uploads a file in the chunks the server asks for, then commits it into the folder.
/// `onProgress` gets the fraction sent so far, 0...1.
export async function upload(file: File, parentID: string, onProgress: (fraction: number) => void): Promise<unknown> {
  const hash = await sha256(file);
  const session = await post<UploadSession>("uploads", { parentID, name: file.name, size: file.size, sha256: hash });
  const received = new Set(session.receivedChunks ?? []);
  for (let index = 0; index < session.chunkCount; index++) {
    const start = index * session.chunkSize;
    const end = Math.min(file.size, start + session.chunkSize);
    if (!received.has(index)) await putBytes(`/api/v1/uploads/${session.id}/chunks/${index}`, file.slice(start, end));
    onProgress(end / Math.max(file.size, 1));
  }
  return post(`uploads/${session.id}/commit`);
}
