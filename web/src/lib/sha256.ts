// A file's SHA-256, which the server checks an upload against.

/// The file's SHA-256 as lowercase hex.
export async function sha256(file: Blob): Promise<string> {
  // Browsers offer crypto.subtle only on HTTPS pages (and localhost), and it takes the whole
  // file in memory at once, which a video of a few gigabytes doesn't fit.
  if (window.crypto?.subtle && file.size <= 128 * 1024 * 1024) {
    return hex(new Uint8Array(await crypto.subtle.digest("SHA-256", await file.arrayBuffer())));
  }
  // A large file, or plain http, as on the home address: hash it here, a slice at a time.
  const hasher = sha256Hasher();
  const slice = 8 * 1024 * 1024;
  for (let start = 0; start < file.size; start += slice) {
    hasher.update(new Uint8Array(await file.slice(start, start + slice).arrayBuffer()));
  }
  return hex(hasher.finish());
}

const hex = (bytes: Uint8Array) => [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");

const K = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]);

/// SHA-256 (FIPS 180-4), fed in pieces, for when crypto.subtle isn't available.
function sha256Hasher() {
  const H = new Uint32Array([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);
  const W = new Uint32Array(64);
  const block = new Uint8Array(64);
  let filled = 0;
  let length = 0;
  const rotr = (x: number, n: number) => (x >>> n) | (x << (32 - n));

  function compress(b: Uint8Array) {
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
    update(bytes: Uint8Array) {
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
    finish(): Uint8Array {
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
