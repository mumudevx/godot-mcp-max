/**
 * Tool results that carry more than JSON. A handler returns a RichResult
 * when the client should also get images; server.ts turns it into MCP
 * content blocks: the JSON text block first, then one image block per
 * image, with structuredContent holding the JSON.
 */

/** Images above this size are not inlined; the result keeps the file path. */
export const MAX_INLINE_IMAGE_BYTES = 5 * 1024 * 1024;

export interface ImageBlock {
  /** Base64 data. */
  data: string;
  mimeType: string;
}

export class RichResult {
  constructor(
    readonly structured: Record<string, unknown>,
    readonly images: readonly ImageBlock[],
  ) {}
}

/**
 * A finished MCP tool result that server.ts returns as it is. call_tool uses
 * it to hand back exactly what the tool it called returned.
 */
export class PassThroughResult {
  constructor(readonly result: { content: unknown[]; isError?: boolean; structuredContent?: Record<string, unknown> } & Record<string, unknown>) {}
}

const MIME_BY_EXTENSION: Record<string, string> = {
  png: "image/png",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  webp: "image/webp",
};

/** The MIME type for an image file name, or image/png when unknown. */
export function imageMimeType(fileName: string): string {
  const extension = fileName.split(".").pop()?.toLowerCase() ?? "";
  return MIME_BY_EXTENSION[extension] ?? "image/png";
}

/**
 * A result with one image, or without it (and with image_omitted set) when
 * the bytes are over MAX_INLINE_IMAGE_BYTES.
 */
export function imageResult(structured: Record<string, unknown>, bytes: Buffer, mimeType: string): RichResult {
  if (bytes.length > MAX_INLINE_IMAGE_BYTES) {
    return new RichResult(
      {
        ...structured,
        image_omitted: `The image is ${bytes.length} bytes, over the ${MAX_INLINE_IMAGE_BYTES}-byte limit for inline images; read it from path.`,
      },
      [],
    );
  }
  return new RichResult(structured, [{ data: bytes.toString("base64"), mimeType }]);
}
