/**
 * Reader for Godot's ConfigFile text format (export_presets.cfg,
 * .godot/export_credentials.cfg, project.godot): `[section]` headers and
 * `key=value` lines whose values are Godot variant literals that may span
 * lines. Values become JSON values the way the value encoding writes them
 * (docs/wiki/Values.md): strings, numbers, booleans and null stay native,
 * arrays and packed arrays become arrays, dictionaries become objects, and
 * every other constructor (Vector2(1, 2), Color(...), Resource(...)) is kept
 * as its constructor text.
 */

export type ConfigValue = null | boolean | number | string | ConfigValue[] | { [key: string]: ConfigValue };

export class ConfigFileError extends Error {
  override name = "ConfigFileError";
  constructor(
    message: string,
    readonly line: number,
  ) {
    super(`${message} (line ${line})`);
  }
}

/** Sections in file order; each maps keys to values in file order. */
export type ConfigSections = Map<string, Map<string, ConfigValue>>;

/** Constructors whose arguments are kept as a list. */
const LIST_CONSTRUCTORS = /^(Packed\w*Array|Array)$/;

class Reader {
  private pos = 0;

  constructor(private readonly text: string) {}

  lineAt(pos: number = this.pos): number {
    let line = 1;
    for (let i = 0; i < pos && i < this.text.length; i++) if (this.text[i] === "\n") line++;
    return line;
  }

  fail(message: string): never {
    throw new ConfigFileError(message, this.lineAt());
  }

  get done(): boolean {
    return this.pos >= this.text.length;
  }

  peek(offset = 0): string {
    return this.text[this.pos + offset] ?? "";
  }

  skipSpace(newlines: boolean): void {
    while (!this.done) {
      const c = this.peek();
      if (c === " " || c === "\t" || c === "\r" || (newlines && c === "\n")) this.pos++;
      else break;
    }
  }

  /** Skips spaces, newlines and comment lines between entries. */
  skipBlank(): void {
    for (;;) {
      this.skipSpace(true);
      const c = this.peek();
      if (c === ";" || c === "#") {
        while (!this.done && this.peek() !== "\n") this.pos++;
      } else return;
    }
  }

  readUntil(stop: string): string {
    const start = this.pos;
    while (!this.done && this.peek() !== stop && this.peek() !== "\n") this.pos++;
    if (this.peek() !== stop) this.fail(`Expected "${stop}"`);
    const out = this.text.slice(start, this.pos);
    this.pos++;
    return out;
  }

  readString(): string {
    // At the opening quote.
    this.pos++;
    let out = "";
    while (!this.done) {
      const c = this.peek();
      this.pos++;
      if (c === '"') return out;
      if (c !== "\\") {
        out += c;
        continue;
      }
      const e = this.peek();
      this.pos++;
      switch (e) {
        case "n":
          out += "\n";
          break;
        case "t":
          out += "\t";
          break;
        case "r":
          out += "\r";
          break;
        case "b":
          out += "\b";
          break;
        case "f":
          out += "\f";
          break;
        case "u":
        case "U": {
          const length = e === "u" ? 4 : 6;
          const hex = this.text.slice(this.pos, this.pos + length);
          if (!/^[0-9a-fA-F]+$/.test(hex) || hex.length !== length) this.fail("Bad unicode escape");
          out += String.fromCodePoint(Number.parseInt(hex, 16));
          this.pos += length;
          break;
        }
        default:
          out += e;
      }
    }
    return this.fail("Unterminated string");
  }

  readWord(): string {
    const start = this.pos;
    while (!this.done && /[\w.+\-]/.test(this.peek())) this.pos++;
    return this.text.slice(start, this.pos);
  }

  /** Text from start to the matching close of the bracket at this.pos. */
  skipBalanced(): void {
    const open = this.peek();
    const close = open === "(" ? ")" : open === "[" ? "]" : "}";
    let depth = 0;
    while (!this.done) {
      const c = this.peek();
      if (c === '"') {
        this.readString();
        continue;
      }
      this.pos++;
      if (c === open) depth++;
      else if (c === close) {
        depth--;
        if (depth === 0) return;
      }
    }
    this.fail(`Unclosed "${open}"`);
  }

  readValue(): ConfigValue {
    this.skipSpace(true);
    const c = this.peek();
    if (c === '"') return this.readString();
    if ((c === "&" || c === "^") && this.peek(1) === '"') {
      this.pos++;
      return this.readString();
    }
    if (c === "[") return this.readArray();
    if (c === "{") return this.readDictionary();
    const start = this.pos;
    const word = this.readWord();
    if (word === "") this.fail(`Unexpected "${c}"`);
    this.skipSpace(false);
    if (this.peek() === "[" && /^(Array|Dictionary)$/.test(word)) {
      // Typed container: Array[int]([1, 2]) or Dictionary[String, int]({...}).
      this.skipBalanced();
      this.skipSpace(false);
    }
    if (this.peek() === "(") {
      if (LIST_CONSTRUCTORS.test(word) || /^(Array|Dictionary)$/.test(word)) {
        this.pos++;
        const items: ConfigValue[] = [];
        for (;;) {
          this.skipSpace(true);
          if (this.peek() === ")") {
            this.pos++;
            break;
          }
          items.push(this.readValue());
          this.skipSpace(true);
          if (this.peek() === ",") this.pos++;
          else if (this.peek() !== ")") this.fail("Expected \",\" or \")\"");
        }
        if (word === "Dictionary" || (word === "Array" && items.length === 1 && Array.isArray(items[0]))) {
          return items[0] ?? {};
        }
        return items;
      }
      this.skipBalanced();
      return this.text.slice(start, this.pos).replace(/\s*\n\s*/g, " ");
    }
    switch (word) {
      case "true":
        return true;
      case "false":
        return false;
      case "null":
      case "nil":
        return null;
      case "inf":
        return Number.POSITIVE_INFINITY;
      case "inf_neg":
      case "-inf":
        return Number.NEGATIVE_INFINITY;
      case "nan":
        return Number.NaN;
    }
    const n = Number(word);
    if (word !== "" && Number.isFinite(n)) return n;
    return word;
  }

  readArray(): ConfigValue[] {
    this.pos++;
    const out: ConfigValue[] = [];
    for (;;) {
      this.skipSpace(true);
      if (this.peek() === "]") {
        this.pos++;
        return out;
      }
      out.push(this.readValue());
      this.skipSpace(true);
      if (this.peek() === ",") this.pos++;
      else if (this.peek() !== "]") this.fail("Expected \",\" or \"]\"");
    }
  }

  readDictionary(): { [key: string]: ConfigValue } {
    this.pos++;
    const out: { [key: string]: ConfigValue } = {};
    for (;;) {
      this.skipSpace(true);
      if (this.peek() === "}") {
        this.pos++;
        return out;
      }
      const key = this.readValue();
      this.skipSpace(true);
      if (this.peek() !== ":") this.fail('Expected ":"');
      this.pos++;
      out[typeof key === "string" ? key : JSON.stringify(key)] = this.readValue();
      this.skipSpace(true);
      if (this.peek() === ",") this.pos++;
      else if (this.peek() !== "}") this.fail("Expected \",\" or \"}\"");
    }
  }

  readKey(): string {
    if (this.peek() === '"') {
      const key = this.readString();
      this.skipSpace(false);
      if (this.peek() !== "=") this.fail('Expected "="');
      this.pos++;
      return key;
    }
    return this.readUntil("=").trim();
  }
}

/** Parses ConfigFile text. Keys before the first section go into section "". */
export function parseConfigFile(text: string): ConfigSections {
  const reader = new Reader(text.replace(/^﻿/, ""));
  const sections: ConfigSections = new Map();
  let current = new Map<string, ConfigValue>();
  sections.set("", current);
  for (;;) {
    reader.skipBlank();
    if (reader.done) break;
    if (reader.peek() === "[") {
      reader.readUntil("[");
      const name = reader.readUntil("]").trim();
      current = sections.get(name) ?? new Map<string, ConfigValue>();
      sections.set(name, current);
      continue;
    }
    const key = reader.readKey();
    current.set(key, reader.readValue());
  }
  if (sections.get("")?.size === 0) sections.delete("");
  return sections;
}
