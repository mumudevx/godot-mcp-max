import { describe, expect, it } from "vitest";
import { comparePixels } from "../../src/tools/image-compare.js";

function solid(width: number, height: number, rgba: [number, number, number, number]): Uint8Array {
  const out = new Uint8Array(width * height * 4);
  for (let i = 0; i < width * height; i++) out.set(rgba, i * 4);
  return out;
}

function setPixel(image: Uint8Array, width: number, x: number, y: number, rgba: [number, number, number, number]): void {
  image.set(rgba, (y * width + x) * 4);
}

describe("comparePixels", () => {
  it("reports identical images", () => {
    const a = solid(8, 8, [10, 20, 30, 255]);
    const { metrics, diff } = comparePixels(a, a.slice(), 8, 8, 0, 4, false);
    expect(metrics).toMatchObject({ changed_ratio: 0, mean_difference: 0, max_difference: 0, bounding_box: null });
    expect(metrics.regions).toHaveLength(16);
    expect(diff).toBeNull();
  });

  it("finds one changed pixel, its box and its region", () => {
    const a = solid(8, 8, [0, 0, 0, 255]);
    const b = a.slice();
    setPixel(b, 8, 6, 1, [255, 0, 0, 255]);
    const { metrics, diff } = comparePixels(a, b, 8, 8, 8, 4, true);
    expect(metrics.changed_ratio).toBeCloseTo(1 / 64, 6);
    expect(metrics.max_difference).toBe(255);
    expect(metrics.bounding_box).toEqual({ x: 6, y: 1, width: 1, height: 1 });
    expect(metrics.regions.find((r) => r.changed_ratio > 0)).toEqual({ row: 0, column: 3, changed_ratio: 0.25 });
    expect(diff?.subarray((1 * 8 + 6) * 4, (1 * 8 + 6) * 4 + 4)).toEqual(Buffer.from([255, 0, 0, 255]));
  });

  it("applies the tolerance per channel", () => {
    const a = solid(4, 4, [100, 100, 100, 255]);
    const within = solid(4, 4, [108, 92, 100, 255]);
    const beyond = solid(4, 4, [109, 100, 100, 255]);
    expect(comparePixels(a, within, 4, 4, 8, 2, false).metrics.changed_ratio).toBe(0);
    expect(comparePixels(a, within, 4, 4, 8, 2, false).metrics.max_difference).toBe(8);
    expect(comparePixels(a, beyond, 4, 4, 8, 2, false).metrics.changed_ratio).toBe(1);
  });

  it("uses fewer regions than grid when the image is smaller", () => {
    const a = solid(2, 3, [0, 0, 0, 255]);
    expect(comparePixels(a, a, 2, 3, 0, 4, false).metrics.regions).toHaveLength(6);
  });

  it("rejects buffers of the wrong size", () => {
    expect(() => comparePixels(new Uint8Array(4), new Uint8Array(8), 1, 1, 0, 1, false)).toThrow(/do not match/);
  });
});
