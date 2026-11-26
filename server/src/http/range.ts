export type RangeResult =
  | { kind: "full" }
  | { kind: "partial"; start: number; end: number }
  | { kind: "unsatisfiable" };

/**
 * Parse a single `Range: bytes=...` header against a file size. Multi-range and
 * malformed headers fall back to the full body (allowed by RFC 9110).
 */
export function parseRange(header: string | undefined, size: number): RangeResult {
  if (!header) return { kind: "full" };
  const m = /^bytes=\s*(\d*)\s*-\s*(\d*)\s*$/i.exec(header.trim());
  if (!m) return { kind: "full" };
  const [, a, b] = m;
  if (a === "" && b === "") return { kind: "full" };
  if (size === 0) return { kind: "unsatisfiable" };
  let start: number;
  let end: number;
  if (a === "") {
    // suffix: last N bytes
    const n = Number(b);
    if (n === 0) return { kind: "unsatisfiable" };
    start = Math.max(size - n, 0);
    end = size - 1;
  } else {
    start = Number(a);
    end = b === "" ? size - 1 : Math.min(Number(b), size - 1);
    if (start >= size || end < start) return { kind: "unsatisfiable" };
  }
  return { kind: "partial", start, end };
}
