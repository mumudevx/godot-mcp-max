import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { readPixels, BLUE, RED, centerX, foundBox } from "../helpers/pixel-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS } from "../helpers/runtime-tools.js";
import { ANIMATION_ALLOWED_ERRORS, anim, startAnimationSession } from "../helpers/animation-tools.js";
import { WINDOWED } from "../helpers/windowed.js";

// Windowed: an animation made by the tools shows its animated colour and
// position in game screenshots at two times. show.tscn has a green
// background and a 100 px Square; the animation holds it red at x 100 until
// 1 s, then blue at x 500 (nearest interpolation), and the test seeks the
// paused player to 0.5 s and 1.5 s.
describe.skipIf(!WINDOWED)("M6a windowed: animated colour and position in game screenshots", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startAnimationSession({ runtime: { headlessGame: false } });
  });

  afterAll(async () => {
    if (session?.editor.running) await session.ok("stop_scene");
    await session?.stop([...ANIMATION_ALLOWED_ERRORS, ...RUNTIME_ALLOWED_ERRORS]);
  });

  it("shows the keyed colour and position at two times", async () => {
    const show = anim("show.tscn");
    await session.ok("open_scene", { path: show });
    await session.ok("create_animation", {
      player: "Player",
      create_player: true,
      name: "swap",
      length: 2,
      autoplay: true,
      tracks: [
        { node: "Square", property: "position", interpolation: "nearest", keys: [{ time: 0, value: [100, 200] }, { time: 1, value: [500, 200] }] },
        { node: "Square", property: "color", interpolation: "nearest", keys: [{ time: 0, value: "red" }, { time: 1, value: "blue" }] },
      ],
    });
    await session.ok("save_scene");
    await playGame(session, show);
    const shotAt = async (time: number): Promise<string> => {
      await session.ok("execute_game_script", {
        code: `var p: AnimationPlayer = scene.get_node("Player")\np.pause()\np.seek(${time}, true)\nfor i in 4:\n\tawait tree.process_frame`,
      });
      const shot = await session.ok<{ path: string }>("get_game_screenshot", {});
      return shot.path;
    };
    const early = await shotAt(0.5);
    const late = await shotAt(1.5);
    const red = foundBox(await readPixels(session, early, [], { color: RED, tolerance: 60 }), "red square at 0.5 s");
    expect((await readPixels(session, early, [], { color: BLUE, tolerance: 60 })).found?.count ?? 0).toBeLessThan(20);
    const blue = foundBox(await readPixels(session, late, [], { color: BLUE, tolerance: 60 }), "blue square at 1.5 s");
    expect((await readPixels(session, late, [], { color: RED, tolerance: 60 })).found?.count ?? 0).toBeLessThan(20);
    // Moved right by 400 units; both squares are the same size.
    expect(centerX(blue) - centerX(red)).toBeGreaterThan(red.width * 2);
    expect(Math.abs(blue.width - red.width)).toBeLessThan(red.width * 0.1);
    expect(Math.abs(blue.y - red.y)).toBeLessThan(red.height * 0.1);
    await session.ok("stop_scene");
  });
});
