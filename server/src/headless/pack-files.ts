import fs from "node:fs";

/**
 * Lists the files inside an exported pack: a Godot .pck (format 2, Godot 4.0
 * to 4.3, and 3+, Godot 4.4 and later, whose directory sits at an offset
 * given in the header) or a .zip pack. Only the directory is read.
 */

export interface PackListing {
  format: "pck" | "zip";
  /** PCK format version. */
  version?: number;
  /** Engine version that wrote a .pck: "4.7.2". */
  godot?: string;
  /** res:// paths, in the pack's order. */
  files: string[];
  /** Set when the directory is encrypted and cannot be listed. */
  encrypted?: boolean;
}

const PCK_MAGIC = 0x43504447; // "GDPC"
const PACK_DIR_ENCRYPTED = 1;
const MAX_FILES = 1_000_000;

function res(p: string): string {
  return p.startsWith("res://") ? p : `res://${p.replace(/^\/+/, "")}`;
}

function readPck(buf: Buffer): PackListing {
  const version = buf.readUInt32LE(4);
  const godot = `${buf.readUInt32LE(8)}.${buf.readUInt32LE(12)}.${buf.readUInt32LE(16)}`;
  const flags = buf.readUInt32LE(20);
  if (flags & PACK_DIR_ENCRYPTED) return { format: "pck", version, godot, files: [], encrypted: true };
  let pos: number;
  if (version >= 3) {
    pos = Number(buf.readBigUInt64LE(32));
  } else {
    pos = 24 + 8 + 16 * 4;
  }
  const count = buf.readUInt32LE(pos);
  if (count > MAX_FILES) throw new Error(`The pack claims ${count} files.`);
  pos += 4;
  const files: string[] = [];
  for (let i = 0; i < count; i++) {
    const length = buf.readUInt32LE(pos);
    pos += 4;
    const name = buf
      .subarray(pos, pos + length)
      .toString("utf8")
      .replace(/\0+$/, "");
    pos += length;
    // offset (8), size (8), md5 (16), flags (4)
    pos += 8 + 8 + 16 + 4;
    files.push(res(name));
  }
  return { format: "pck", version, godot, files };
}

function readZip(buf: Buffer): PackListing {
  // End of central directory: signature 0x06054b50, within the last 64 KiB + 22 bytes.
  const start = Math.max(0, buf.length - 65_557);
  let eocd = -1;
  for (let i = buf.length - 22; i >= start; i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw new Error("Not a zip file (no end of central directory).");
  const count = buf.readUInt16LE(eocd + 10);
  let pos = buf.readUInt32LE(eocd + 16);
  const files: string[] = [];
  for (let i = 0; i < count; i++) {
    if (buf.readUInt32LE(pos) !== 0x02014b50) throw new Error("Broken zip central directory.");
    const nameLength = buf.readUInt16LE(pos + 28);
    const extraLength = buf.readUInt16LE(pos + 30);
    const commentLength = buf.readUInt16LE(pos + 32);
    const name = buf.subarray(pos + 46, pos + 46 + nameLength).toString("utf8");
    if (!name.endsWith("/")) files.push(res(name));
    pos += 46 + nameLength + extraLength + commentLength;
  }
  return { format: "zip", files };
}

/** Reads the file list of a .pck or .zip pack. Throws on a file that is neither. */
export function listPackFiles(file: string): PackListing {
  const buf = fs.readFileSync(file);
  if (buf.length >= 4 && buf.readUInt32LE(0) === PCK_MAGIC) return readPck(buf);
  if (buf.length >= 4 && buf.readUInt32LE(0) === 0x04034b50) return readZip(buf);
  throw new Error(`${file} is neither a .pck nor a .zip pack.`);
}
