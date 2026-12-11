import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

/** Prefix of the temp folder that holds a trash test's disk image and mount point. */
export const VOLUME_PREFIX = "godot-mcp-max-vol-";

/**
 * A small disk image mounted for one test, linked into a project as a
 * folder. On macOS, OS.move_to_trash() (NSFileManager trashItemAtURL) moves a
 * file on the startup volume to the user's ~/.Trash whatever HOME says
 * (checked on macOS 27 with HOME and CFFIXED_USER_HOME redirected), but a file
 * on another volume goes to that volume's own .Trashes/<uid> folder. Deleting
 * a scene that lives on this volume therefore exercises the real system trash
 * without touching the developer's Trash.
 */
export interface TrashVolume {
  /** res:// folder of the project that lies on the volume. */
  resDir: string;
  /** Where the system trash puts files deleted from the volume. */
  trashDir: string;
  /** Unmounts the volume and removes the image. */
  detach(): void;
}

export function mountTrashVolume(projectDir: string, folderName = "trash_volume"): TrashVolume {
  if (process.platform !== "darwin") throw new Error("mountTrashVolume is only implemented for macOS.");
  const base = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), VOLUME_PREFIX)));
  const image = path.join(base, "volume.dmg");
  const mount = path.join(base, "mount");
  fs.mkdirSync(mount);
  execFileSync("hdiutil", ["create", "-size", "16m", "-fs", "HFS+", "-volname", "mcpmaxtrash", "-layout", "NONE", "-quiet", image]);
  execFileSync("hdiutil", ["attach", "-nobrowse", "-noautoopen", "-quiet", "-mountpoint", mount, image], { stdio: "ignore" });
  const link = path.join(projectDir, folderName);
  fs.symlinkSync(mount, link);
  const uid = os.userInfo().uid;
  return {
    resDir: `res://${folderName}`,
    trashDir: path.join(mount, ".Trashes", String(uid)),
    detach(): void {
      fs.rmSync(link, { force: true });
      try {
        execFileSync("hdiutil", ["detach", mount, "-quiet"], { stdio: "ignore" });
      } catch {
        execFileSync("hdiutil", ["detach", mount, "-force", "-quiet"], { stdio: "ignore" });
      }
      fs.rmSync(base, { recursive: true, force: true });
    },
  };
}
