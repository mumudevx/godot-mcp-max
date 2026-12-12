/**
 * Text that keeps its first headChars and last tailChars characters and
 * counts what it cut in between, so a run that prints megabytes still gives
 * its start and its end.
 */
export class CappedText {
  private head = "";
  private tail = "";
  private total = 0;

  constructor(
    readonly headChars: number = 8_000,
    readonly tailChars: number = 24_000,
  ) {}

  append(text: string): void {
    if (text.length === 0) return;
    this.total += text.length;
    if (this.head.length < this.headChars) {
      const room = this.headChars - this.head.length;
      this.head += text.slice(0, room);
      text = text.slice(room);
      if (text.length === 0) return;
    }
    this.tail += text;
    // Trim in large steps so appending many small chunks stays cheap.
    if (this.tail.length > this.tailChars * 2) this.tail = this.tail.slice(-this.tailChars);
  }

  /** Characters appended in all. */
  get length(): number {
    return this.total;
  }

  get truncated(): boolean {
    return this.total > this.headChars + this.tailChars;
  }

  /** The kept text; a cut is marked with the number of characters left out. */
  toString(): string {
    if (!this.truncated) return this.head + this.tail;
    const tail = this.tail.slice(-this.tailChars);
    const cut = this.total - this.head.length - tail.length;
    return `${this.head}\n[... ${cut} characters cut ...]\n${tail}`;
  }
}
