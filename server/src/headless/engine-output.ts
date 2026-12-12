/**
 * Parser for the errors and warnings Godot 4.5 to 4.7 prints on its output
 * (stderr, colours removed):
 *
 *     ERROR: <message>                       (also WARNING:, SCRIPT ERROR:,
 *        at: <function> (<file>:<line>)       SCRIPT WARNING:, and USER ...
 *        GDScript backtrace (most recent call first):   forms of older builds)
 *            [0] <function> (<file>:<line>)
 *
 * A message may run over several lines before its "at:" line (export
 * configuration errors list every missing template). For SCRIPT entries the
 * "at:" line names the script; for engine entries it names the C++ source,
 * so the first backtrace frame (the script that called) is used when there
 * is one and the C++ location is kept in `source`.
 */

export type Severity = "error" | "warning";

export interface EngineMessage {
  severity: Severity;
  message: string;
  file?: string;
  line?: number;
  function?: string;
  /** Engine source location (C++), when file/line come from the backtrace. */
  source?: string;
  /** Script frames, most recent first. */
  backtrace?: Array<{ function: string; file: string; line: number }>;
}

const ANSI = /\u001b\[[0-9;?]*[ -/]*[@-~]/g;
const HEADER = /^(?:USER )?(SCRIPT )?(ERROR|WARNING): ?(.*)$/;
const AT = /^\s+at: (.*?) \((.*):(\d+)\)\s*$/;
const BACKTRACE_START = /^\s+GDScript backtrace/;
const FRAME = /^\s+\[(\d+)\] (.*?) \((.*):(\d+)\)\s*$/;
const MAX_CONTINUATION_LINES = 50;

/** Removes ANSI colour and cursor sequences. */
export function stripAnsi(text: string): string {
  return text.replace(ANSI, "");
}

interface Pending {
  script: boolean;
  severity: Severity;
  lines: string[];
  at?: { function: string; file: string; line: number };
  frames: Array<{ function: string; file: string; line: number }>;
  inBacktrace: boolean;
}

/** Feed lines in order; read entries after finish(). */
export class EngineOutputParser {
  readonly entries: EngineMessage[] = [];
  /** Entries that were dropped because of maxEntries. */
  dropped = 0;
  private pending: Pending | null = null;

  constructor(private readonly maxEntries: number = 200) {}

  push(rawLine: string): void {
    const line = stripAnsi(rawLine).replace(/\r$/, "");
    const header = HEADER.exec(line);
    if (header) {
      this.close();
      this.pending = {
        script: header[1] !== undefined,
        severity: header[2] === "WARNING" ? "warning" : "error",
        lines: [header[3] ?? ""],
        frames: [],
        inBacktrace: false,
      };
      return;
    }
    const p = this.pending;
    if (!p) return;
    const at = AT.exec(line);
    if (at && !p.at) {
      p.at = { function: at[1] as string, file: at[2] as string, line: Number(at[3]) };
      return;
    }
    if (p.at && BACKTRACE_START.test(line)) {
      p.inBacktrace = true;
      return;
    }
    const frame = FRAME.exec(line);
    if (frame && p.inBacktrace) {
      p.frames.push({ function: frame[2] as string, file: frame[3] as string, line: Number(frame[4]) });
      return;
    }
    if (!p.at && p.lines.length < MAX_CONTINUATION_LINES) {
      p.lines.push(line);
      return;
    }
    this.close();
  }

  /** Closes the entry being read. */
  finish(): EngineMessage[] {
    this.close();
    return this.entries;
  }

  private close(): void {
    const p = this.pending;
    this.pending = null;
    if (!p) return;
    const message = p.lines
      .join("\n")
      .replace(/\n+$/, "")
      .trim();
    const entry: EngineMessage = { severity: p.severity, message };
    const first = p.frames[0];
    if (p.script && p.at) {
      Object.assign(entry, { file: p.at.file, line: p.at.line, function: p.at.function });
    } else if (first) {
      Object.assign(entry, { file: first.file, line: first.line, function: first.function });
      if (p.at) entry.source = `${p.at.file}:${p.at.line}`;
    } else if (p.at) {
      Object.assign(entry, { file: p.at.file, line: p.at.line, function: p.at.function });
    }
    if (p.frames.length > 0) entry.backtrace = p.frames;
    if (this.entries.length < this.maxEntries) this.entries.push(entry);
    else this.dropped++;
  }
}

/** Parses a whole text at once. */
export function parseEngineOutput(text: string, maxEntries = 200): EngineMessage[] {
  const parser = new EngineOutputParser(maxEntries);
  for (const line of text.split("\n")) parser.push(line);
  return parser.finish();
}
