/** Pixel comparison of two RGBA8 images of the same size. */

export interface CompareMetrics {
  changed_ratio: number;
  mean_difference: number;
  max_difference: number;
  bounding_box: { x: number; y: number; width: number; height: number } | null;
  regions: { row: number; column: number; changed_ratio: number }[];
}

export interface CompareOutput {
  metrics: CompareMetrics;
  /** RGBA8 diff image: b dimmed to grey, changed pixels red. */
  diff: Buffer | null;
}

const round = (value: number, digits: number): number => {
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
};

/**
 * Compares a and b (RGBA8, width x height each). A pixel's difference is the
 * largest absolute difference of its four channels; it counts as changed
 * when that is above tolerance. The grid splits the image into grid x grid
 * regions (fewer when the image is smaller than the grid).
 */
export function comparePixels(
  a: Uint8Array,
  b: Uint8Array,
  width: number,
  height: number,
  tolerance: number,
  grid: number,
  withDiff: boolean,
): CompareOutput {
  const total = width * height;
  if (a.length !== total * 4 || b.length !== total * 4) {
    throw new Error(`Pixel buffers do not match ${width}x${height}: ${a.length} and ${b.length} bytes.`);
  }
  const rows = Math.max(1, Math.min(grid, height));
  const columns = Math.max(1, Math.min(grid, width));
  const cellChanged = new Float64Array(rows * columns);
  const cellTotal = new Float64Array(rows * columns);
  const rowOfY = new Int32Array(height);
  for (let y = 0; y < height; y++) rowOfY[y] = Math.min(rows - 1, Math.floor((y * rows) / height));
  const columnOfX = new Int32Array(width);
  for (let x = 0; x < width; x++) columnOfX[x] = Math.min(columns - 1, Math.floor((x * columns) / width));
  const diff = withDiff ? Buffer.alloc(total * 4) : null;

  let changed = 0;
  let sum = 0;
  let max = 0;
  let minX = width;
  let minY = height;
  let maxX = -1;
  let maxY = -1;
  for (let y = 0; y < height; y++) {
    const rowBase = rowOfY[y]! * columns;
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4;
      let d = Math.abs(a[i]! - b[i]!);
      const g = Math.abs(a[i + 1]! - b[i + 1]!);
      if (g > d) d = g;
      const bl = Math.abs(a[i + 2]! - b[i + 2]!);
      if (bl > d) d = bl;
      const al = Math.abs(a[i + 3]! - b[i + 3]!);
      if (al > d) d = al;
      sum += d;
      if (d > max) max = d;
      const cell = rowBase + columnOfX[x]!;
      cellTotal[cell] = cellTotal[cell]! + 1;
      const isChanged = d > tolerance;
      if (isChanged) {
        changed++;
        cellChanged[cell] = cellChanged[cell]! + 1;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
      if (diff) {
        if (isChanged) {
          diff[i] = 255;
          diff[i + 1] = 0;
          diff[i + 2] = 0;
        } else {
          const grey = Math.round((b[i]! * 0.299 + b[i + 1]! * 0.587 + b[i + 2]! * 0.114) * 0.35);
          diff[i] = grey;
          diff[i + 1] = grey;
          diff[i + 2] = grey;
        }
        diff[i + 3] = 255;
      }
    }
  }
  const regions: CompareMetrics["regions"] = [];
  for (let row = 0; row < rows; row++) {
    for (let column = 0; column < columns; column++) {
      const cell = row * columns + column;
      regions.push({ row, column, changed_ratio: round(cellChanged[cell]! / Math.max(1, cellTotal[cell]!), 6) });
    }
  }
  return {
    metrics: {
      changed_ratio: round(changed / Math.max(1, total), 6),
      mean_difference: round(sum / Math.max(1, total), 4),
      max_difference: max,
      bounding_box: maxX < 0 ? null : { x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1 },
      regions,
    },
    diff,
  };
}
