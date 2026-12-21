// Zero-dependency ISO/IEC 18004 Byte-mode QR Code encoder (Versions 1-10, Error Correction Level L)
// Outputs matrix boolean[][], compact UTF-8 half-block terminal art, 24-bit uncompressed BMP, and PNG.
import zlib from "node:zlib";

// Version 1..10 EC Level L table:
// [totalCodewords, ecPerBlock, g1Blocks, g1Data, g2Blocks, g2Data, alignmentCenters[]]
const VERSION_TABLE = [
  null,
  [26, 7, 1, 19, 0, 0, []],
  [44, 10, 1, 34, 0, 0, [6, 18]],
  [70, 15, 1, 55, 0, 0, [6, 22]],
  [100, 20, 1, 80, 0, 0, [6, 26]],
  [134, 26, 1, 108, 0, 0, [6, 30]],
  [172, 18, 2, 68, 0, 0, [6, 34]],
  [196, 20, 2, 78, 0, 0, [6, 22, 38]],
  [242, 24, 2, 97, 0, 0, [6, 24, 42]],
  [292, 30, 2, 116, 0, 0, [6, 26, 46]],
  [346, 18, 2, 68, 2, 69, [6, 28, 50]],
];

// GF(256) with primitive polynomial 0x11d
const GF_EXP = new Uint8Array(512);
const GF_LOG = new Uint8Array(256);
(() => {
  let x = 1;
  for (let i = 0; i < 255; i++) {
    GF_EXP[i] = x;
    GF_LOG[x] = i;
    x <<= 1;
    if (x & 0x100) x ^= 0x11d;
  }
  for (let i = 255; i < 512; i++) {
    GF_EXP[i] = GF_EXP[i - 255];
  }
})();

function gfMul(a, b) {
  if (a === 0 || b === 0) return 0;
  return GF_EXP[GF_LOG[a] + GF_LOG[b]];
}

function polyMul(p, q) {
  const res = new Uint8Array(p.length + q.length - 1);
  for (let i = 0; i < p.length; i++) {
    for (let j = 0; j < q.length; j++) {
      res[i + j] ^= gfMul(p[i], q[j]);
    }
  }
  return res;
}

function rsGeneratorPoly(degree) {
  let g = new Uint8Array([1]);
  for (let i = 0; i < degree; i++) {
    g = polyMul(g, new Uint8Array([1, GF_EXP[i]]));
  }
  return g;
}

function rsComputeEc(data, ecLen) {
  const gen = rsGeneratorPoly(ecLen);
  const msg = new Uint8Array(data.length + ecLen);
  msg.set(data, 0);
  for (let i = 0; i < data.length; i++) {
    const coef = msg[i];
    if (coef !== 0) {
      for (let j = 0; j < gen.length; j++) {
        msg[i + j] ^= gfMul(gen[j], coef);
      }
    }
  }
  return msg.slice(data.length);
}

function chooseVersion(byteLen) {
  for (let v = 1; v <= 10; v++) {
    const [, , g1b, g1d, g2b, g2d] = VERSION_TABLE[v];
    const dataCodewords = g1b * g1d + g2b * g2d;
    const countBits = v <= 9 ? 8 : 16;
    const totalBits = 4 + countBits + byteLen * 8;
    if (Math.ceil(totalBits / 8) <= dataCodewords) {
      return v;
    }
  }
  throw new Error(`QR payload too long (${byteLen} bytes; max 271 bytes for Version 10-L)`);
}

function encodeDataCodewords(bytes, version) {
  const [, , g1b, g1d, g2b, g2d] = VERSION_TABLE[version];
  const dataCapacityBytes = g1b * g1d + g2b * g2d;
  const capacityBits = dataCapacityBytes * 8;

  const bits = [];
  const pushBits = (val, len) => {
    for (let i = len - 1; i >= 0; i--) {
      bits.push((val >>> i) & 1);
    }
  };

  // Mode indicator: Byte mode = 0100
  pushBits(0b0100, 4);
  // Character count indicator
  pushBits(bytes.length, version <= 9 ? 8 : 16);
  // Payload bytes
  for (const b of bytes) {
    pushBits(b, 8);
  }
  // Terminator (up to 4 zeros)
  const remaining = capacityBits - bits.length;
  for (let i = 0; i < Math.min(4, remaining); i++) {
    bits.push(0);
  }
  // Pad to byte boundary
  while (bits.length % 8 !== 0) bits.push(0);

  const out = new Uint8Array(dataCapacityBytes);
  let idx = 0;
  for (let i = 0; i < bits.length; i += 8) {
    let byte = 0;
    for (let j = 0; j < 8; j++) {
      byte = (byte << 1) | bits[i + j];
    }
    out[idx++] = byte;
  }

  // Pad codewords alternating 0xEC, 0x11
  const pads = [0xec, 0x11];
  let padIdx = 0;
  while (idx < dataCapacityBytes) {
    out[idx++] = pads[padIdx++ & 1];
  }
  return out;
}

function interleaveCodewords(dataCodewords, version) {
  const [, ecPerBlock, g1b, g1d, g2b, g2d] = VERSION_TABLE[version];
  const dataBlocks = [];
  const ecBlocks = [];
  let offset = 0;

  for (let i = 0; i < g1b; i++) {
    const block = dataCodewords.slice(offset, offset + g1d);
    offset += g1d;
    dataBlocks.push(block);
    ecBlocks.push(rsComputeEc(block, ecPerBlock));
  }
  for (let i = 0; i < g2b; i++) {
    const block = dataCodewords.slice(offset, offset + g2d);
    offset += g2d;
    dataBlocks.push(block);
    ecBlocks.push(rsComputeEc(block, ecPerBlock));
  }

  const maxDataLen = Math.max(g1d, g2d);
  const result = [];
  for (let i = 0; i < maxDataLen; i++) {
    for (const block of dataBlocks) {
      if (i < block.length) result.push(block[i]);
    }
  }
  for (let i = 0; i < ecPerBlock; i++) {
    for (const block of ecBlocks) {
      if (i < block.length) result.push(block[i]);
    }
  }
  return new Uint8Array(result);
}

function bchFormatInfo(ecLevelBits, maskPattern) {
  const data = (ecLevelBits << 3) | maskPattern;
  let rem = data << 10;
  const poly = 0b10100110111;
  for (let i = 14; i >= 10; i--) {
    if ((rem >>> i) & 1) {
      rem ^= poly << (i - 10);
    }
  }
  return ((data << 10) | rem) ^ 0b101010000010010;
}

function bchVersionInfo(version) {
  let rem = version << 12;
  const poly = 0b1111100100101;
  for (let i = 17; i >= 12; i--) {
    if ((rem >>> i) & 1) {
      rem ^= poly << (i - 12);
    }
  }
  return (version << 12) | rem;
}

function createBaseMatrix(version) {
  const size = 17 + 4 * version;
  const modules = Array.from({ length: size }, () => new Uint8Array(size));
  const reserved = Array.from({ length: size }, () => new Uint8Array(size));

  const setFunc = (r, c, dark) => {
    if (r < 0 || c < 0 || r >= size || c >= size) return;
    modules[r][c] = dark ? 1 : 0;
    reserved[r][c] = 1;
  };

  const drawFinder = (top, left) => {
    for (let dy = -1; dy <= 7; dy++) {
      for (let dx = -1; dx <= 7; dx++) {
        const r = top + dy;
        const c = left + dx;
        if (r < 0 || c < 0 || r >= size || c >= size) continue;
        const inOuter = dy >= 0 && dy <= 6 && dx >= 0 && dx <= 6;
        const isDark =
          inOuter &&
          (dy === 0 ||
            dy === 6 ||
            dx === 0 ||
            dx === 6 ||
            (dy >= 2 && dy <= 4 && dx >= 2 && dx <= 4));
        setFunc(r, c, isDark);
      }
    }
  };

  drawFinder(0, 0);
  drawFinder(0, size - 7);
  drawFinder(size - 7, 0);

  // Alignment patterns
  const centers = VERSION_TABLE[version][6];
  for (const cy of centers) {
    for (const cx of centers) {
      if (reserved[cy][cx]) continue; // Skip corners overlapping finders
      for (let dy = -2; dy <= 2; dy++) {
        for (let dx = -2; dx <= 2; dx++) {
          const isDark =
            Math.max(Math.abs(dy), Math.abs(dx)) === 2 || (dy === 0 && dx === 0);
          setFunc(cy + dy, cx + dx, isDark);
        }
      }
    }
  }

  // Timing patterns
  for (let i = 8; i < size - 8; i++) {
    if (!reserved[6][i]) setFunc(6, i, i % 2 === 0);
    if (!reserved[i][6]) setFunc(i, 6, i % 2 === 0);
  }

  // Dark module
  setFunc(4 * version + 9, 8, true);

  // Reserve format info areas
  for (let i = 0; i <= 8; i++) {
    if (!reserved[8][i]) setFunc(8, i, false);
    if (!reserved[i][8]) setFunc(i, 8, false);
  }
  for (let i = 0; i < 8; i++) {
    if (!reserved[8][size - 1 - i]) setFunc(8, size - 1 - i, false);
  }
  for (let i = 0; i < 7; i++) {
    if (!reserved[size - 1 - i][8]) setFunc(size - 1 - i, 8, false);
  }

  // Reserve version info areas (version >= 7)
  if (version >= 7) {
    for (let i = 0; i < 6; i++) {
      for (let j = 0; j < 3; j++) {
        setFunc(i, size - 11 + j, false);
        setFunc(size - 11 + j, i, false);
      }
    }
  }

  return { size, modules, reserved };
}

function applyFormatAndVersion(modules, size, version, maskPattern) {
  // EC Level L = 01
  const format = bchFormatInfo(0b01, maskPattern);
  const bit = (i) => ((format >>> i) & 1) === 1;

  // Top-left around finder
  for (let i = 0; i <= 5; i++) modules[8][i] = bit(14 - i) ? 1 : 0;
  modules[8][7] = bit(8) ? 1 : 0;
  modules[8][8] = bit(7) ? 1 : 0;
  modules[7][8] = bit(6) ? 1 : 0;
  for (let i = 0; i <= 5; i++) modules[5 - i][8] = bit(5 - i) ? 1 : 0;

  // Bottom-left and top-right
  for (let i = 0; i <= 6; i++) modules[size - 1 - i][8] = bit(14 - i) ? 1 : 0;
  for (let i = 0; i <= 7; i++) modules[8][size - 8 + i] = bit(7 - i) ? 1 : 0;

  if (version >= 7) {
    const vInfo = bchVersionInfo(version);
    for (let i = 0; i < 18; i++) {
      const dark = ((vInfo >>> i) & 1) === 1 ? 1 : 0;
      const a = Math.floor(i / 3);
      const b = size - 11 + (i % 3);
      modules[a][b] = dark;
      modules[b][a] = dark;
    }
  }
}

function maskCondition(mask, r, c) {
  switch (mask) {
    case 0:
      return (r + c) % 2 === 0;
    case 1:
      return r % 2 === 0;
    case 2:
      return c % 3 === 0;
    case 3:
      return (r + c) % 3 === 0;
    case 4:
      return (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0;
    case 5:
      return ((r * c) % 2) + ((r * c) % 3) === 0;
    case 6:
      return (((r * c) % 2) + ((r * c) % 3)) % 2 === 0;
    case 7:
      return (((r + c) % 2) + ((r * c) % 3)) % 2 === 0;
    default:
      return false;
  }
}

function penaltyScore(modules, size) {
  let score = 0;
  // Rule 1: Runs of 5+ same color
  for (let r = 0; r < size; r++) {
    let run = 1;
    for (let c = 1; c < size; c++) {
      if (modules[r][c] === modules[r][c - 1]) {
        run++;
      } else {
        if (run >= 5) score += 3 + (run - 5);
        run = 1;
      }
    }
    if (run >= 5) score += 3 + (run - 5);
  }
  for (let c = 0; c < size; c++) {
    let run = 1;
    for (let r = 1; r < size; r++) {
      if (modules[r][c] === modules[r - 1][c]) {
        run++;
      } else {
        if (run >= 5) score += 3 + (run - 5);
        run = 1;
      }
    }
    if (run >= 5) score += 3 + (run - 5);
  }
  // Rule 2: 2x2 blocks
  for (let r = 0; r < size - 1; r++) {
    for (let c = 0; c < size - 1; c++) {
      const v = modules[r][c];
      if (
        v === modules[r][c + 1] &&
        v === modules[r + 1][c] &&
        v === modules[r + 1][c + 1]
      ) {
        score += 3;
      }
    }
  }
  // Rule 4: Dark balance
  let dark = 0;
  for (let r = 0; r < size; r++) {
    for (let c = 0; c < size; c++) dark += modules[r][c];
  }
  const pct = (dark * 100) / (size * size);
  score += Math.floor(Math.abs(pct - 50) / 5) * 10;
  return score;
}

export function encodeQrMatrix(text) {
  const bytes = Buffer.from(String(text), "utf8");
  const version = chooseVersion(bytes.length);
  const dataCodewords = encodeDataCodewords(bytes, version);
  const finalCodewords = interleaveCodewords(dataCodewords, version);

  const bits = [];
  for (const byte of finalCodewords) {
    for (let i = 7; i >= 0; i--) {
      bits.push((byte >>> i) & 1);
    }
  }

  const base = createBaseMatrix(version);
  const { size, reserved } = base;

  // Place data bits in zig-zag order
  const rawModules = base.modules.map((row) => new Uint8Array(row));
  let bitIdx = 0;
  let upward = true;
  for (let col = size - 1; col >= 1; col -= 2) {
    if (col === 6) col = 5; // Skip timing column
    for (let step = 0; step < size; step++) {
      const r = upward ? size - 1 - step : step;
      for (let dc = 0; dc < 2; dc++) {
        const c = col - dc;
        if (!reserved[r][c]) {
          rawModules[r][c] = bitIdx < bits.length ? bits[bitIdx++] : 0;
        }
      }
    }
    upward = !upward;
  }

  // Evaluate all 8 masks and choose the lowest penalty
  let bestModules = null;
  let bestScore = Infinity;
  for (let mask = 0; mask < 8; mask++) {
    const candidate = rawModules.map((row) => new Uint8Array(row));
    for (let r = 0; r < size; r++) {
      for (let c = 0; c < size; c++) {
        if (!reserved[r][c] && maskCondition(mask, r, c)) {
          candidate[r][c] ^= 1;
        }
      }
    }
    applyFormatAndVersion(candidate, size, version, mask);
    const s = penaltyScore(candidate, size);
    if (s < bestScore) {
      bestScore = s;
      bestModules = candidate;
    }
  }

  return bestModules.map((row) => Array.from(row, (v) => v === 1));
}

export function renderQrTerminal(text, quietZone = 2) {
  const matrix = encodeQrMatrix(text);
  const size = matrix.length;
  const total = size + quietZone * 2;
  const isDark = (r, c) => {
    const mr = r - quietZone;
    const mc = c - quietZone;
    if (mr < 0 || mc < 0 || mr >= size || mc >= size) return false;
    return matrix[mr][mc];
  };

  // Render two vertical modules per line using Unicode half-blocks (black module on white paper).
  // Inverting colors ensures scanners on dark terminals read dark modules on light background cleanly.
  const lines = [];
  for (let r = 0; r < total; r += 2) {
    let line = "";
    for (let c = 0; c < total; c++) {
      const top = isDark(r, c);
      const bottom = r + 1 < total ? isDark(r + 1, c) : false;
      // On dark terminal background, white glyph pixels represent the quiet/light modules:
      if (!top && !bottom) line += "█";
      else if (!top && bottom) line += "▀";
      else if (top && !bottom) line += "▄";
      else line += " ";
    }
    lines.push(line);
  }
  return lines.join("\n");
}

export function renderQrBmp(text, scale = 6, quietZone = 4) {
  const matrix = typeof text === "string" ? encodeQrMatrix(text) : text;
  const size = matrix.length;
  const dim = (size + quietZone * 2) * scale;
  const rowStride = Math.ceil((dim * 3) / 4) * 4;
  const pixelBytes = rowStride * dim;
  const headerSize = 54;
  const buf = Buffer.alloc(headerSize + pixelBytes, 255);

  // BITMAPFILEHEADER
  buf.write("BM", 0, 2, "ascii");
  buf.writeUInt32LE(headerSize + pixelBytes, 2);
  buf.writeUInt32LE(headerSize, 10);

  // BITMAPINFOHEADER
  buf.writeUInt32LE(40, 14);
  buf.writeInt32LE(dim, 18);
  buf.writeInt32LE(dim, 22); // Positive = bottom-up
  buf.writeUInt16LE(1, 26); // Planes
  buf.writeUInt16LE(24, 28); // 24-bit BGR
  buf.writeUInt32LE(0, 30); // BI_RGB
  buf.writeUInt32LE(pixelBytes, 34);

  for (let y = 0; y < dim; y++) {
    const modY = Math.floor(y / scale) - quietZone;
    const bmpRow = dim - 1 - y;
    const rowOffset = headerSize + bmpRow * rowStride;
    for (let x = 0; x < dim; x++) {
      const modX = Math.floor(x / scale) - quietZone;
      const dark =
        modY >= 0 && modX >= 0 && modY < size && modX < size && matrix[modY][modX];
      if (dark) {
        const px = rowOffset + x * 3;
        buf[px] = 0;
        buf[px + 1] = 0;
        buf[px + 2] = 0;
      }
    }
  }
  return buf;
}

const CRC_TABLE = new Uint32Array(256);
for (let n = 0; n < 256; n++) {
  let c = n;
  for (let k = 0; k < 8; k++) {
    c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  }
  CRC_TABLE[n] = c >>> 0;
}

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const tag = Buffer.from(type, "ascii");
  const crcBuf = Buffer.alloc(4);
  crcBuf.writeUInt32BE(crc32(Buffer.concat([tag, data])), 0);
  return Buffer.concat([len, tag, data, crcBuf]);
}

export function renderQrPng(text, scale = 8, quietZone = 4) {
  const matrix = typeof text === "string" ? encodeQrMatrix(text) : text;
  const size = matrix.length;
  const dim = (size + quietZone * 2) * scale;
  const stride = dim * 3;
  const raw = Buffer.alloc((stride + 1) * dim, 255);

  for (let y = 0; y < dim; y++) {
    const rowStart = y * (stride + 1);
    raw[rowStart] = 0; // filter type None
    const modY = Math.floor(y / scale) - quietZone;
    for (let x = 0; x < dim; x++) {
      const modX = Math.floor(x / scale) - quietZone;
      const dark =
        modY >= 0 && modX >= 0 && modY < size && modX < size && matrix[modY][modX];
      if (dark) {
        const px = rowStart + 1 + x * 3;
        raw[px] = 0;
        raw[px + 1] = 0;
        raw[px + 2] = 0;
      }
    }
  }

  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(dim, 0);
  ihdr.writeUInt32BE(dim, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 2; // RGB
  ihdr[10] = 0; // compression
  ihdr[11] = 0; // filter
  ihdr[12] = 0; // interlace

  const sig = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
  return Buffer.concat([
    sig,
    pngChunk("IHDR", ihdr),
    pngChunk("IDAT", zlib.deflateSync(raw, { level: 6 })),
    pngChunk("IEND", Buffer.alloc(0)),
  ]);
}
