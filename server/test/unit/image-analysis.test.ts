import { describe, expect, it } from "vitest";
import { analyzePixels, THRESHOLDS } from "../../src/tools/image-analysis.js";

type Rgba = [number, number, number, number];

function image(width: number, height: number, color: (x: number, y: number) => Rgba): Uint8Array {
  const out = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) out.set(color(x, y), (y * width + x) * 4);
  return out;
}

const whats = (findings: { what: string }[]): string => findings.map((f) => f.what).join("\n");

describe("analyzePixels", () => {
  it("all black: dark, fully clipped black, flat, grey", () => {
    const a = analyzePixels(image(32, 32, () => [0, 0, 0, 255]), 32, 32);
    expect(a.luminance).toMatchObject({ mean: 0, median: 0, p5: 0, p95: 0 });
    expect(a.luminance.histogram[0]).toBe(1);
    expect(a.clipped).toEqual({ black: 1, white: 0 });
    expect(a.contrast).toBe(0);
    expect(a.average_color).toBe("#000000");
    expect(a.dominant_colors).toEqual([{ color: "#000000", share: 1 }]);
    expect(a.grid).toEqual([[0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]]);
    const text = whats(a.findings);
    expect(text).toContain("too dark");
    expect(text).toContain("clipped black");
    expect(text).toContain("flat");
    expect(text).not.toContain("clipped white");
    // Cells are not called out one by one in an image that is dark overall.
    expect(a.findings.some((f) => f.where !== undefined)).toBe(false);
  });

  it("all white: fully clipped white, very bright, every cell blown out", () => {
    const a = analyzePixels(image(16, 16, () => [255, 255, 255, 255]), 16, 16, { grid: [2, 2] });
    expect(a.luminance).toMatchObject({ mean: 1, p5: 1, p95: 1 });
    expect(a.luminance.histogram[15]).toBe(1);
    expect(a.clipped).toEqual({ black: 0, white: 1 });
    expect(a.saturation.mean).toBe(0);
    const text = whats(a.findings);
    expect(text).toContain("100% of the pixels are clipped white");
    expect(text).toContain("very bright");
    expect(a.findings.filter((f) => f.where !== undefined)).toHaveLength(4);
    expect(a.findings.find((f) => f.where !== undefined)?.where).toBe("row 0, column 0 (top left)");
  });

  it("horizontal grey gradient: mean 0.5, wide contrast, grid rises left to right", () => {
    const width = 256;
    const a = analyzePixels(image(width, 8, (x) => [x, x, x, 255]), width, 8, { grid: [1, 4] });
    expect(a.luminance.mean).toBeCloseTo(127.5 / 255, 3);
    expect(a.luminance.median).toBeCloseTo(0.5, 1);
    expect(a.luminance.p5).toBeCloseTo(0.05, 1);
    expect(a.luminance.p95).toBeCloseTo(0.95, 1);
    expect(a.contrast).toBeCloseTo(0.9, 1);
    expect(a.luminance.histogram.every((share) => Math.abs(share - 1 / 16) < 1e-9)).toBe(true);
    const row = a.grid[0]!;
    expect(row).toHaveLength(4);
    for (let i = 1; i < row.length; i++) expect(row[i]!).toBeGreaterThan(row[i - 1]!);
    expect(whats(a.findings)).not.toContain("flat");
    expect(whats(a.findings)).not.toContain("too dark");
  });

  it("two flat colours: both dominant with their shares, average between them, grid tells the halves apart", () => {
    // Left quarter red, the rest blue.
    const a = analyzePixels(image(40, 10, (x) => (x < 10 ? [255, 0, 0, 255] : [0, 0, 255, 255])), 40, 10, { grid: [1, 4] });
    expect(a.dominant_colors).toEqual([
      { color: "#0000ff", share: 0.75 },
      { color: "#ff0000", share: 0.25 },
    ]);
    expect(a.average_color).toBe("#4000bf");
    expect(a.saturation.mean).toBe(1);
    expect(a.grid[0]![0]).toBeCloseTo(0.2126, 3);
    expect(a.grid[0]![3]).toBeCloseTo(0.0722, 3);
    expect(whats(a.findings)).toContain("very saturated");
  });

  it("a clipped highlight on a mid-grey image: clipped white share and the cell it is in", () => {
    // 100x100 grey, a 20x20 white square in the bottom right corner: 4% clipped.
    const a = analyzePixels(
      image(100, 100, (x, y) => (x >= 80 && y >= 80 ? [255, 255, 255, 255] : [110, 110, 110, 255])),
      100,
      100,
      { grid: [5, 5] },
    );
    expect(a.clipped.white).toBe(0.04);
    const clipped = a.findings.find((f) => f.what.includes("clipped white"));
    expect(clipped).toMatchObject({ value: 0.04, threshold: THRESHOLDS.clippedWhite });
    expect(clipped?.suggestion).toContain("exposure");
    const blown = a.findings.filter((f) => f.what.startsWith("A blown-out area"));
    expect(blown.map((f) => f.where)).toEqual(["row 4, column 4 (bottom right)"]);
  });

  it("saturation ignores pixels too dark to have a colour, and says how many it measured", () => {
    // Nearly black with a faint colour cast: HSV saturation of such pixels is
    // high (1/3 = 0.67, 0/6 = 1) but meaningless.
    const dark = analyzePixels(image(32, 32, (x) => (x % 2 === 0 ? [6, 0, 0, 255] : [3, 1, 0, 255])), 32, 32);
    expect(dark.saturation).toMatchObject({ mean: 0, p95: 0, measured: 0, min_value: 0.102 });
    expect(whats(dark.findings)).not.toContain("saturated");
    expect(whats(dark.findings)).not.toContain("almost grey");
    expect(whats(dark.findings)).toContain("too dark");
    // A dark frame with a small, bright, saturated object: only the object is measured.
    const mixed = analyzePixels(image(10, 10, (x, y) => (x < 5 && y < 2 ? [255, 0, 0, 255] : [4, 0, 1, 255])), 10, 10);
    expect(mixed.saturation).toMatchObject({ mean: 1, p95: 1, measured: 0.1 });
    expect(whats(mixed.findings)).toContain("very saturated");
    expect(whats(mixed.findings)).toContain("10% of pixels bright enough");
  });

  it("measures only the region when one is given", () => {
    const pixels = image(20, 20, (x) => (x < 10 ? [0, 0, 0, 255] : [255, 255, 255, 255]));
    const a = analyzePixels(pixels, 20, 20, { region: { x: 10, y: 0, width: 10, height: 20 } });
    expect(a.region).toEqual({ x: 10, y: 0, width: 10, height: 20 });
    expect(a.luminance.mean).toBe(1);
    expect(a.clipped.black).toBe(0);
  });

  it("noise: random pixels read as noisy, a flat image does not", () => {
    let seed = 7;
    const random = (): number => {
      seed = (seed * 1103515245 + 12345) % 2147483648;
      return seed / 2147483648;
    };
    const noisy = analyzePixels(image(64, 64, () => { const v = Math.round(100 + random() * 60); return [v, v, v, 255]; }), 64, 64);
    expect(noisy.noise).toBeGreaterThan(THRESHOLDS.noise);
    expect(whats(noisy.findings)).toContain("noisy");
    const flat = analyzePixels(image(64, 64, () => [128, 128, 128, 255]), 64, 64);
    expect(flat.noise).toBe(0);
    expect(flat.sharpness).toBe(0);
  });

  it("says its values are display values, and refuses a buffer of the wrong size", () => {
    expect(analyzePixels(image(2, 2, () => [1, 2, 3, 255]), 2, 2).values).toContain("not linear light");
    expect(() => analyzePixels(new Uint8Array(10), 2, 2)).toThrow("does not match");
  });
});
