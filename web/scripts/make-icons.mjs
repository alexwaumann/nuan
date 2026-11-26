// Generates the app icons in web/public (PNG, no dependencies). Run: node web/scripts/make-icons.mjs
// Design: two overlapping speech bubbles on a deep-teal tile.
import { writeFileSync } from "node:fs";
import { deflateSync } from "node:zlib";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const out = join(dirname(fileURLToPath(import.meta.url)), "..", "public");
const BG = [47, 111, 104];
const FG = [246, 242, 236];
const FG2 = [198, 226, 219];

function crc32(buf) {
  let c,
    crc = 0xffffffff;
  for (let n = 0; n < buf.length; n++) {
    c = (crc ^ buf[n]) & 0xff;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crc = (crc >>> 8) ^ c;
  }
  return (crc ^ 0xffffffff) >>> 0;
}
function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
}
function png(size, rgba) {
  const raw = Buffer.alloc((size * 4 + 1) * size);
  for (let y = 0; y < size; y++) {
    raw[y * (size * 4 + 1)] = 0;
    rgba.copy(raw, y * (size * 4 + 1) + 1, y * size * 4, (y + 1) * size * 4);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(size, 0);
  ihdr.writeUInt32BE(size, 4);
  ihdr[8] = 8;
  ihdr[9] = 6;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk("IHDR", ihdr), chunk("IDAT", deflateSync(raw, { level: 9 })), chunk("IEND", Buffer.alloc(0))]);
}

// Shapes in unit coordinates (0..1).
const inRoundRect = (x, y, r) => {
  const cx = Math.min(Math.max(x, r), 1 - r);
  const cy = Math.min(Math.max(y, r), 1 - r);
  return (x - cx) ** 2 + (y - cy) ** 2 <= r * r;
};
const bubble = (x, y, cx, cy, rx, ry, tailDir) => {
  const inEllipse = ((x - cx) / rx) ** 2 + ((y - cy) / ry) ** 2 <= 1;
  // small triangular tail below the ellipse
  const tx = cx + tailDir * rx * 0.45;
  const ty = cy + ry * 0.75;
  const u = (y - ty) / (ry * 0.55);
  const inTail = u >= 0 && u <= 1 && Math.abs(x - (tx + tailDir * u * rx * 0.25)) <= rx * 0.22 * (1 - u);
  return inEllipse || inTail;
};

function draw(size, { full, scale }) {
  const SS = 4;
  const buf = Buffer.alloc(size * size * 4);
  for (let py = 0; py < size; py++) {
    for (let px = 0; px < size; px++) {
      let acc = [0, 0, 0, 0];
      for (let sy = 0; sy < SS; sy++) {
        for (let sx = 0; sx < SS; sx++) {
          const x = (px + (sx + 0.5) / SS) / size;
          const y = (py + (sy + 0.5) / SS) / size;
          const inTile = full || inRoundRect(x, y, 0.22);
          if (!inTile) continue;
          // shapes are scaled toward the centre for maskable safe zone
          const ux = 0.5 + (x - 0.5) / scale;
          const uy = 0.5 + (y - 0.5) / scale;
          let c = BG;
          if (bubble(ux, uy, 0.4, 0.42, 0.24, 0.19, -1)) c = FG;
          else if (bubble(ux, uy, 0.62, 0.6, 0.22, 0.17, 1)) c = FG2;
          acc[0] += c[0];
          acc[1] += c[1];
          acc[2] += c[2];
          acc[3] += 255;
        }
      }
      const n = SS * SS;
      const a = acc[3] / n;
      const i = (py * size + px) * 4;
      if (a > 0) {
        buf[i] = Math.round(acc[0] / (acc[3] / 255));
        buf[i + 1] = Math.round(acc[1] / (acc[3] / 255));
        buf[i + 2] = Math.round(acc[2] / (acc[3] / 255));
      }
      buf[i + 3] = Math.round(a);
    }
  }
  return png(size, buf);
}

// iOS applies its own corner mask, so the touch icon is a full square.
writeFileSync(join(out, "apple-touch-icon.png"), draw(180, { full: true, scale: 1 }));
writeFileSync(join(out, "icon-192.png"), draw(192, { full: false, scale: 1 }));
writeFileSync(join(out, "icon-512.png"), draw(512, { full: false, scale: 1 }));
writeFileSync(join(out, "icon-maskable-512.png"), draw(512, { full: true, scale: 0.8 }));
writeFileSync(join(out, "favicon-32.png"), draw(32, { full: false, scale: 1 }));
console.log("icons written to", out);
