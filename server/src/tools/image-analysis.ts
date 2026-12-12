/**
 * Measurements of an RGBA8 image for analyze_image. All values are computed
 * on the stored (display, sRGB-encoded) values scaled to 0..1, which is what
 * a person sees on screen and what a render looks like after tonemapping;
 * they are not linear light. Luminance is the Rec. 709 luma of the encoded
 * values (0.2126 R' + 0.7152 G' + 0.0722 B'). Transparent pixels count like
 * opaque ones (renders are opaque).
 */

export interface Region {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface Finding {
  what: string;
  where?: string;
  value: number;
  threshold: number;
  suggestion: string;
}

export interface ImageAnalysis {
  size: [number, number];
  region?: Region;
  luminance: { mean: number; median: number; p5: number; p95: number; histogram: number[] };
  clipped: { black: number; white: number };
  contrast: number;
  saturation: { mean: number; p95: number; measured: number; min_value: number };
  average_color: string;
  dominant_colors: { color: string; share: number }[];
  grid: number[][];
  sharpness: number;
  noise: number;
  findings: Finding[];
  values: string;
}

/** Thresholds of the findings; each finding names its own. */
export const THRESHOLDS = {
  clippedWhite: 0.02,
  clippedBlack: 0.05,
  flatContrast: 0.25,
  tooDark: 0.12,
  tooBright: 0.85,
  lowSaturation: 0.05,
  highSaturation: 0.75,
  blownCell: 0.95,
  crushedCell: 0.02,
  noise: 0.03,
  soft: 0.004,
} as const;

/**
 * Saturation is measured only over pixels whose brightest channel is at least
 * this (of 255, about 0.1): the hue of a nearly black pixel is noise, and its
 * HSV saturation swings between 0 and 1 on a step of one level.
 */
export const SATURATION_MIN_VALUE = 26;
/** Saturation findings need at least this share of measured pixels. */
const SATURATION_MIN_SHARE = 0.02;
/** A pixel is clipped black when every channel is at most this (of 255). */
const BLACK_LEVEL = 2;
/** A pixel is clipped white when every channel is at least this. */
const WHITE_LEVEL = 253;
const HISTOGRAM_BINS = 16;
const DOMINANT_COLORS = 5;

const round = (value: number, digits = 4): number => {
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
};

const hex = (r: number, g: number, b: number): string =>
  `#${[r, g, b].map((v) => Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, "0")).join("")}`;

/** The value at fraction q of a sorted histogram of 256 bins (0..1). */
function percentile(bins: Uint32Array, total: number, q: number): number {
  const wanted = q * (total - 1);
  let seen = 0;
  for (let i = 0; i < bins.length; i++) {
    seen += bins[i]!;
    if (seen > wanted) return i / 255;
  }
  return 1;
}

/**
 * Measures pixels (RGBA8, width x height), limited to region when given,
 * with a rows x columns grid of mean luminance.
 */
export function analyzePixels(
  pixels: Uint8Array,
  width: number,
  height: number,
  options: { grid?: [number, number]; region?: Region } = {},
): ImageAnalysis {
  if (pixels.length !== width * height * 4) {
    throw new Error(`Pixel buffer does not match ${width}x${height}: ${pixels.length} bytes.`);
  }
  const region = options.region ?? { x: 0, y: 0, width, height };
  const x0 = Math.max(0, Math.min(width, Math.floor(region.x)));
  const y0 = Math.max(0, Math.min(height, Math.floor(region.y)));
  const x1 = Math.max(x0, Math.min(width, Math.floor(region.x + region.width)));
  const y1 = Math.max(y0, Math.min(height, Math.floor(region.y + region.height)));
  const w = x1 - x0;
  const h = y1 - y0;
  if (w <= 0 || h <= 0) throw new Error("The region holds no pixels.");
  const total = w * h;
  const [rows, columns] = options.grid ?? [4, 4];
  const gridRows = Math.max(1, Math.min(rows, h));
  const gridColumns = Math.max(1, Math.min(columns, w));
  const cellSum = new Float64Array(gridRows * gridColumns);
  const cellCount = new Float64Array(gridRows * gridColumns);
  const lumaBins = new Uint32Array(256);
  const saturationBins = new Uint32Array(256);
  const histogram = new Array<number>(HISTOGRAM_BINS).fill(0);
  const luma = new Float32Array(total);
  // 4 bits per channel buckets for the dominant colours.
  const bucketCount = new Uint32Array(4096);
  const bucketSum = new Float64Array(4096 * 3);
  let sumLuma = 0;
  let sumSaturation = 0;
  let saturationCount = 0;
  let sumR = 0;
  let sumG = 0;
  let sumB = 0;
  let black = 0;
  let white = 0;
  for (let y = y0; y < y1; y++) {
    const row = Math.min(gridRows - 1, Math.floor(((y - y0) * gridRows) / h));
    for (let x = x0; x < x1; x++) {
      const i = (y * width + x) * 4;
      const r = pixels[i]!;
      const g = pixels[i + 1]!;
      const b = pixels[i + 2]!;
      const l = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
      luma[(y - y0) * w + (x - x0)] = l;
      sumLuma += l;
      lumaBins[Math.min(255, Math.round(l * 255))]! += 1;
      histogram[Math.min(HISTOGRAM_BINS - 1, Math.floor(l * HISTOGRAM_BINS))]! += 1;
      const max = Math.max(r, g, b);
      const min = Math.min(r, g, b);
      if (max >= SATURATION_MIN_VALUE) {
        const saturation = (max - min) / max;
        sumSaturation += saturation;
        saturationCount++;
        saturationBins[Math.round(saturation * 255)]! += 1;
      }
      sumR += r;
      sumG += g;
      sumB += b;
      if (max <= BLACK_LEVEL) black++;
      if (min >= WHITE_LEVEL) white++;
      const bucket = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
      bucketCount[bucket]! += 1;
      bucketSum[bucket * 3]! += r;
      bucketSum[bucket * 3 + 1]! += g;
      bucketSum[bucket * 3 + 2]! += b;
      const cell = row * gridColumns + Math.min(gridColumns - 1, Math.floor(((x - x0) * gridColumns) / w));
      cellSum[cell]! += l;
      cellCount[cell]! += 1;
    }
  }
  const grid: number[][] = [];
  for (let row = 0; row < gridRows; row++) {
    const line: number[] = [];
    for (let column = 0; column < gridColumns; column++) {
      const cell = row * gridColumns + column;
      line.push(round(cellSum[cell]! / Math.max(1, cellCount[cell]!), 3));
    }
    grid.push(line);
  }
  const dominant = [...bucketCount.keys()]
    .filter((bucket) => bucketCount[bucket]! > 0)
    .sort((a, b) => bucketCount[b]! - bucketCount[a]!)
    .slice(0, DOMINANT_COLORS)
    .map((bucket) => {
      const count = bucketCount[bucket]!;
      return {
        color: hex(bucketSum[bucket * 3]! / count, bucketSum[bucket * 3 + 1]! / count, bucketSum[bucket * 3 + 2]! / count),
        share: round(count / total),
      };
    });
  // Sharpness: mean absolute Laplacian. Noise: Immerkaer's estimate of the
  // standard deviation of Gaussian noise from a second-difference kernel
  // (both on luminance 0..1; noise also catches fine texture).
  let laplacian = 0;
  let noiseSum = 0;
  let inner = 0;
  for (let y = 1; y < h - 1; y++) {
    for (let x = 1; x < w - 1; x++) {
      const c = luma[y * w + x]!;
      const up = luma[(y - 1) * w + x]!;
      const down = luma[(y + 1) * w + x]!;
      const left = luma[y * w + x - 1]!;
      const right = luma[y * w + x + 1]!;
      laplacian += Math.abs(up + down + left + right - 4 * c);
      const corners = luma[(y - 1) * w + x - 1]! + luma[(y - 1) * w + x + 1]! + luma[(y + 1) * w + x - 1]! + luma[(y + 1) * w + x + 1]!;
      noiseSum += Math.abs(corners - 2 * (up + down + left + right) + 4 * c);
      inner++;
    }
  }
  const sharpness = inner > 0 ? laplacian / inner : 0;
  const noise = inner > 0 ? (Math.sqrt(Math.PI / 2) / 6) * (noiseSum / inner) : 0;
  const mean = sumLuma / total;
  const p5 = percentile(lumaBins, total, 0.05);
  const p95 = percentile(lumaBins, total, 0.95);
  const result: ImageAnalysis = {
    size: [width, height],
    luminance: {
      mean: round(mean),
      median: round(percentile(lumaBins, total, 0.5)),
      p5: round(p5),
      p95: round(p95),
      histogram: histogram.map((count) => round(count / total)),
    },
    clipped: { black: round(black / total), white: round(white / total) },
    contrast: round(p95 - p5),
    saturation: {
      mean: saturationCount > 0 ? round(sumSaturation / saturationCount) : 0,
      p95: saturationCount > 0 ? round(percentile(saturationBins, saturationCount, 0.95)) : 0,
      measured: round(saturationCount / total),
      min_value: round(SATURATION_MIN_VALUE / 255, 3),
    },
    average_color: hex(sumR / total, sumG / total, sumB / total),
    dominant_colors: dominant,
    grid,
    sharpness: round(sharpness, 5),
    noise: round(noise, 5),
    findings: [],
    values:
      "Display values (sRGB-encoded, 0 to 1) as stored in the image, after tonemapping; luminance is Rec. 709 luma of those values, not linear light.",
  };
  if (options.region) result.region = { x: x0, y: y0, width: w, height: h };
  result.findings = findings(result);
  return result;
}

const cellName = (row: number, column: number, rows: number, columns: number): string => {
  const vertical = rows === 1 ? "" : row === 0 ? "top" : row === rows - 1 ? "bottom" : "middle";
  const horizontal = columns === 1 ? "" : column === 0 ? "left" : column === columns - 1 ? "right" : "centre";
  return `row ${row}, column ${column}${vertical || horizontal ? ` (${[vertical, horizontal].filter(Boolean).join(" ")})` : ""}`;
};

/** Plain observations, each with the threshold it crossed. Never a verdict on taste. */
export function findings(a: ImageAnalysis): Finding[] {
  const out: Finding[] = [];
  const t = THRESHOLDS;
  if (a.clipped.white > t.clippedWhite) {
    out.push({
      what: `${round(a.clipped.white * 100, 1)}% of the pixels are clipped white (above ${t.clippedWhite * 100}%).`,
      value: a.clipped.white,
      threshold: t.clippedWhite,
      suggestion: "Lower the light energy or the exposure (tonemap exposure), or use a filmic, ACES or AgX tonemapper that rolls highlights off.",
    });
  }
  if (a.clipped.black > t.clippedBlack) {
    out.push({
      what: `${round(a.clipped.black * 100, 1)}% of the pixels are clipped black (above ${t.clippedBlack * 100}%).`,
      value: a.clipped.black,
      threshold: t.clippedBlack,
      suggestion: "Raise the ambient light or add a fill light, unless the black is a background on purpose.",
    });
  }
  if (a.luminance.mean < t.tooDark) {
    out.push({
      what: `The image is too dark to read: mean luminance ${a.luminance.mean} (under ${t.tooDark}).`,
      value: a.luminance.mean,
      threshold: t.tooDark,
      suggestion: "Add or strengthen lights (setup_light_rig), raise the ambient light or the exposure.",
    });
  } else if (a.luminance.mean > t.tooBright) {
    out.push({
      what: `The image is very bright: mean luminance ${a.luminance.mean} (above ${t.tooBright}).`,
      value: a.luminance.mean,
      threshold: t.tooBright,
      suggestion: "Lower the exposure or the light energy.",
    });
  }
  if (a.contrast < t.flatContrast) {
    out.push({
      what: `The image is flat: the 5th to 95th percentile luminance range is ${a.contrast} (under ${t.flatContrast}).`,
      value: a.contrast,
      threshold: t.flatContrast,
      suggestion: "Give the key light more weight against the fill and ambient light, add a rim light, or raise contrast in the environment's adjustments.",
    });
  }
  if (a.saturation.measured < SATURATION_MIN_SHARE) {
    // Too few pixels bright enough to carry a colour: no saturation finding.
  } else if (a.saturation.mean < t.lowSaturation) {
    out.push({
      what: `The image is almost grey: mean saturation ${a.saturation.mean} (under ${t.lowSaturation}; over the ${round(a.saturation.measured * 100, 1)}% of pixels bright enough to have a colour).`,
      value: a.saturation.mean,
      threshold: t.lowSaturation,
      suggestion: "If colour is wanted, check material albedo colours, light colours and the environment's saturation adjustment.",
    });
  } else if (a.saturation.mean > t.highSaturation) {
    out.push({
      what: `Colours are very saturated: mean saturation ${a.saturation.mean} (above ${t.highSaturation}; over the ${round(a.saturation.measured * 100, 1)}% of pixels bright enough to have a colour).`,
      value: a.saturation.mean,
      threshold: t.highSaturation,
      suggestion: "Lower the environment's saturation adjustment or the albedo and light colour saturation.",
    });
  }
  const rows = a.grid.length;
  const columns = a.grid[0]?.length ?? 0;
  if (rows * columns > 1) {
    for (let row = 0; row < rows; row++) {
      for (let column = 0; column < columns; column++) {
        const value = a.grid[row]![column]!;
        if (value > t.blownCell) {
          out.push({
            what: `A blown-out area: mean luminance ${value} (above ${t.blownCell}).`,
            where: cellName(row, column, rows, columns),
            value,
            threshold: t.blownCell,
            suggestion: "Lower the light that hits this area or the emission there, or move the light.",
          });
        } else if (value < t.crushedCell && a.luminance.mean >= t.tooDark) {
          out.push({
            what: `A black area: mean luminance ${value} (under ${t.crushedCell}).`,
            where: cellName(row, column, rows, columns),
            value,
            threshold: t.crushedCell,
            suggestion: "Add a fill or bounce light there, or raise the ambient light, unless the area is meant to be black.",
          });
        }
      }
    }
  }
  if (a.noise > t.noise) {
    out.push({
      what: `The image is noisy: estimated noise ${a.noise} (above ${t.noise}; fine texture also counts).`,
      value: a.noise,
      threshold: t.noise,
      suggestion: "Enable TAA or FSR, raise SSAO, SSIL or volumetric fog quality, or check for noisy textures and shimmering particles.",
    });
  } else if (a.sharpness < t.soft && a.contrast >= t.flatContrast) {
    out.push({
      what: `The image is soft: mean Laplacian ${a.sharpness} (under ${t.soft}).`,
      value: a.sharpness,
      threshold: t.soft,
      suggestion: "Check depth of field, a low render scale or a strong blur; this is expected for an out-of-focus or smooth subject.",
    });
  }
  return out;
}
