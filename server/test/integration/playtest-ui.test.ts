import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { inGame } from "../helpers/input-tools.js";
import { playGame } from "../helpers/runtime-tools.js";
import { PLAYTEST_ALLOWED_ERRORS, PLAYTEST_LEVEL, PLAYTEST_UI, startPlaytestSession } from "../helpers/playtest-tools.js";

// find_ui_elements, click_button_by_text and assert_screen_text against the
// UI fixture (test/fixtures/playtest/ui.tscn): every text-bearing control
// type, and hidden, clipped, covered, off-screen, disabled, SubViewport and
// embedded window cases.

interface Element {
  path: string;
  type: string;
  text: string;
  rect: [number, number, number, number];
  visible: boolean;
  on_screen: boolean;
  covered_by?: { path: string; type: string };
  disabled?: boolean;
  focused?: boolean;
  value?: unknown;
  tooltip?: string;
  placeholder?: boolean;
  clipped?: boolean;
  kind?: string;
  items?: Array<{ index: number; text: string; rect: [number, number, number, number]; on_screen: boolean; selected?: boolean }>;
  options?: Array<{ index: number; text: string; selected: boolean }>;
}

interface Found {
  elements: Element[];
  total: number;
  truncated: boolean;
  viewport_size: [number, number];
}

interface Clicked {
  clicked: { path: string; type: string; text: string; position: [number, number]; item?: number };
  pressed_emitted: boolean;
  waited_ms: number;
}

interface TextResult {
  passed: boolean;
  matches: Array<{ path: string; text: string; rect: number[]; item?: number; covered_by?: unknown; placeholder?: boolean; kind?: string }>;
  visible_texts?: Array<{ path: string; text: string }>;
  message?: string;
  searched: string[];
  not_searched: string;
  waited_ms: number;
}

let session: ToolSession;

beforeAll(async () => {
  session = await startPlaytestSession();
  expect((await session.fail("find_ui_elements")).code).toBe("game_not_running");
  await playGame(session, PLAYTEST_UI);
});

afterAll(async () => {
  if (session?.editor.running) await session.raw("stop_scene");
  await session?.stop(PLAYTEST_ALLOWED_ERRORS);
});

const find = (params: Record<string, unknown> = {}): Promise<Found> => session.ok<Found>("find_ui_elements", params);
const byPath = (found: Found, suffix: string): Element | undefined => found.elements.find((e) => e.path.endsWith(suffix));
const presses = (): Promise<Record<string, number>> => inGame(session, "return scene.presses");

describe("find_ui_elements", () => {
  it("lists every text-bearing control with its text, rect and state", async () => {
    const all = await find();
    expect(all.truncated).toBe(false);
    expect(all.viewport_size[0]).toBeGreaterThan(0);
    const texts = Object.fromEntries(all.elements.map((e) => [e.path.replace("/root/UI/", ""), e.text]));
    expect(texts).toMatchObject({
      Title: "UI Fixture",
      PlayButton: "Play",
      LockedButton: "Locked",
      Music: "Music",
      HelpLink: "Help Link",
      Difficulty: "Easy",
      Rich: "Bold and red words",
      NameEdit: "Alice",
      EmptyEdit: "Type here",
      Notes: "Line one\nLine two",
      Amount: "7",
      Progress: "40%",
      "ViewportBox/Viewport/InnerButton": "Inner Button",
      "InfoWindow/WindowLabel": "Window Text",
      "TabBox/First Tab/InsideLabel": "Inside First",
    });
    expect(byPath(all, "/PlayButton")).toMatchObject({ type: "Button", rect: [20, 50, 160, 40], visible: true, on_screen: true });
    expect(byPath(all, "/LockedButton")?.disabled).toBe(true);
    expect(byPath(all, "/Music")?.value).toBe(false);
    expect(byPath(all, "/Difficulty")?.options?.map((o) => o.text)).toEqual(["Easy", "Hard"]);
    expect(byPath(all, "/TipButton")?.tooltip).toBe("A helpful tip");
    expect(byPath(all, "/EmptyEdit")?.placeholder).toBe(true);
    expect(byPath(all, "/Amount")?.value).toBe(7);
    expect(byPath(all, "/Progress")?.value).toBe(40);
    expect(byPath(all, "/Items")?.items?.map((i) => i.text)).toEqual(["Sword", "Shield", "Potion"]);
    expect(byPath(all, "/TreeView")?.items?.map((i) => i.text)).toEqual(["Inventory", "Gold Coins"]);
    expect(byPath(all, "/Tabs")?.items?.map((i) => i.text)).toEqual(["Stats", "Map"]);
    const tabBox = byPath(all, "/TabBox") as Element;
    expect(tabBox.items?.map((i) => [i.text, i.selected ?? false])).toEqual([["First Tab", true], ["Second Tab", false]]);
    // Item rects lie inside their control.
    for (const element of all.elements) {
      for (const item of element.items ?? []) {
        expect(item.rect[0]).toBeGreaterThanOrEqual(element.rect[0] - 1);
        expect(item.rect[1]).toBeGreaterThanOrEqual(element.rect[1] - 1);
      }
    }
    // Internal parts are reported through their owner, not on their own.
    expect(all.elements.filter((e) => e.path.includes("@"))).toEqual([]);
    // The SubViewport's button and the embedded window's label are placed on screen.
    expect(byPath(all, "/InnerButton")?.rect).toEqual([250, 450, 150, 40]);
    expect(byPath(all, "/WindowLabel")?.rect.slice(0, 2)).toEqual([710, 510]);
    // Custom-drawn text is not found.
    expect(all.elements.some((e) => e.text.includes("Drawn"))).toBe(false);
  });

  it("reports hidden, clipped, covered and off-screen elements as such", async () => {
    const all = await find({ visible_only: false });
    expect(byPath(all, "/HiddenLabel")).toMatchObject({ text: "Secret", visible: false, on_screen: false });
    expect(byPath(all, "/HiddenTabLabel")).toMatchObject({ visible: false, on_screen: false });
    expect(byPath(all, "/ClippedLabel")).toMatchObject({ text: "Clipped Away", visible: true, on_screen: false, clipped: true });
    expect(byPath(all, "/FarLabel")).toMatchObject({ visible: true, on_screen: false });
    expect(byPath(all, "/CoveredButton")?.covered_by).toEqual({ path: "/root/UI/Cover", type: "ColorRect" });
    expect(byPath(all, "/PlayButton")?.covered_by).toBeUndefined();
    const visible = await find();
    expect(byPath(visible, "/HiddenLabel")).toBeUndefined();
    expect(byPath(visible, "/ClippedLabel")).toBeDefined();
  });

  it("filters by text, exact text, type, root and interactive_only, with a limit", async () => {
    expect((await find({ text: "save" })).elements.map((e) => e.path)).toEqual(["/root/UI/SaveA", "/root/UI/SaveB"]);
    expect((await find({ text: "shield" })).elements.map((e) => e.path)).toEqual(["/root/UI/Items"]);
    expect((await find({ text: "Save", exact: true })).total).toBe(2);
    expect((await find({ text: "save", exact: true })).total).toBe(0);
    const labels = await find({ type: "Label" });
    expect(labels.elements.every((e) => e.type === "Label")).toBe(true);
    expect((await find({ type: "BaseButton" })).elements.map((e) => e.type)).toEqual(expect.arrayContaining(["Button", "CheckBox", "LinkButton", "OptionButton"]));
    expect((await find({ root: "TabBox" })).elements.map((e) => e.path)).toEqual(["/root/UI/TabBox", "/root/UI/TabBox/First Tab/InsideLabel"]);
    const interactive = await find({ interactive_only: true });
    expect(interactive.elements.some((e) => e.type === "Label")).toBe(false);
    expect(interactive.elements.some((e) => e.type === "LineEdit")).toBe(true);
    const limited = await find({ limit: 3 });
    expect(limited.elements).toHaveLength(3);
    expect(limited.truncated).toBe(true);
    expect(limited.total).toBeGreaterThan(3);
    expect((await session.fail("find_ui_elements", { type: "NotAClass" })).code).toBe("invalid_params");
    expect((await session.fail("find_ui_elements", { root: "Nowhere" })).code).toBe("not_found");
  });

  it("reports focus", async () => {
    await session.ok("simulate_mouse_click", { node: "NameEdit" });
    expect(byPath(await find({ text: "Alice" }), "/NameEdit")?.focused).toBe(true);
    await inGame(session, 'scene.get_node("NameEdit").release_focus()\nreturn true');
  });
});

describe("click_button_by_text", () => {
  beforeEach(async () => {
    await inGame(session, "scene.presses.clear()\nreturn true");
  });

  it("clicks a button through the input path and reports that pressed fired", async () => {
    const clicked = await session.ok<Clicked>("click_button_by_text", { text: "play" });
    expect(clicked.clicked).toMatchObject({ path: "/root/UI/PlayButton", text: "Play", position: [100, 70] });
    expect(clicked.pressed_emitted).toBe(true);
    expect(await presses()).toEqual({ PlayButton: 1 });
    const check = await session.ok<Clicked>("click_button_by_text", { text: "Music", type: "CheckBox" });
    expect(check.pressed_emitted).toBe(true);
    expect(await inGame(session, 'return scene.get_node("Music").button_pressed')).toBe(true);
    const inner = await session.ok<Clicked>("click_button_by_text", { text: "Inner Button" });
    expect(inner.pressed_emitted).toBe(true);
    expect((await presses()).InnerButton).toBe(1);
    const second = await session.ok<Clicked>("click_button_by_text", { text: "Save", index: 1 });
    expect(second.clicked.path).toBe("/root/UI/SaveB");
  });

  it("clicks tabs and item-list rows", async () => {
    const before = await inGame<number>(session, "return scene.tab_clicks");
    const tab = await session.ok<Clicked>("click_button_by_text", { text: "Map", type: "tab" });
    expect(tab.clicked).toMatchObject({ path: "/root/UI/Tabs", item: 1 });
    expect(tab.pressed_emitted).toBe(true);
    expect(await inGame(session, 'return scene.get_node("Tabs").current_tab')).toBe(1);
    expect(await inGame(session, "return scene.tab_clicks")).toBe(before + 1);
    await session.ok("click_button_by_text", { text: "Second Tab", type: "TabContainer" });
    expect(await inGame(session, 'return scene.get_node("TabBox").current_tab')).toBe(1);
    await session.ok("click_button_by_text", { text: "First Tab", type: "tab" });
    const row = await session.ok<Clicked>("click_button_by_text", { text: "Potion", type: "item" });
    expect(row.clicked).toMatchObject({ path: "/root/UI/Items", item: 2 });
    expect(await inGame(session, 'return scene.get_node("Items").get_selected_items()')).toEqual([2]);
  });

  it("refuses no match, several matches, disabled, covered and off-screen buttons with the reason", async () => {
    const none = await session.fail("click_button_by_text", { text: "Launch" });
    expect(none.code).toBe("not_found");
    const visible = (none.data?.visible_texts as Array<{ text: string }>).map((t) => t.text);
    expect(visible).toEqual(expect.arrayContaining(["Play", "Locked", "Window Text"]));
    expect(visible).not.toContain("Secret");

    const several = await session.fail("click_button_by_text", { text: "Save" });
    expect(several.code).toBe("invalid_params");
    expect((several.data?.matches as unknown[]).length).toBe(2);
    expect((await session.fail("click_button_by_text", { text: "Save", index: 5 })).code).toBe("invalid_params");

    const locked = await session.fail("click_button_by_text", { text: "Locked" });
    expect(locked.code).toBe("invalid_params");
    expect(locked.message).toContain("disabled");

    const covered = await session.fail("click_button_by_text", { text: "Covered Button" });
    expect(covered.code).toBe("invalid_params");
    expect(covered.data?.covered_by).toMatchObject({ path: "/root/UI/Cover" });

    await inGame(session, 'var b = Button.new()\nb.name = "FarButton"\nb.text = "Far Button"\nb.position = Vector2(6000, 10)\nscene.add_child(b)\nreturn true');
    const far = await session.fail("click_button_by_text", { text: "Far Button" });
    expect(far.code).toBe("invalid_params");
    expect(far.message).toContain("not on screen");

    // Labels are not buttons; a type must exist.
    expect((await session.fail("click_button_by_text", { text: "UI Fixture" })).code).toBe("not_found");
    expect((await session.fail("click_button_by_text", { text: "Play", type: "Nonsense" })).code).toBe("invalid_params");
    expect(await presses()).toEqual({});
  });

  it("wait_ms waits for a button to appear", async () => {
    // The button appears 1 s after the game ran the script. Part of that
    // second passes before the click call arrives (the script's reply and
    // the next request; on a loaded CI runner 150 ms), so the click waits at
    // least the rest, less a frame or two.
    const sent = Date.now();
    await inGame(
      session,
      'var b = Button.new()\nb.name = "Late"\nb.text = "Late Button"\nb.position = Vector2(1000, 600)\nb.size = Vector2(150, 40)\nscene.get_tree().create_timer(1.0).timeout.connect(func() -> void: scene.add_child(b))\nreturn true',
    );
    const late = await session.ok<Clicked>("click_button_by_text", { text: "Late Button", wait_ms: 5000 });
    const lag = Date.now() - sent - late.waited_ms;
    expect(late.waited_ms, `${lag} ms passed outside the wait`).toBeGreaterThanOrEqual(Math.max(1, 1000 - lag - 100));
    expect(late.waited_ms).toBeLessThan(5000);
    expect(late.pressed_emitted).toBe(true);
    expect((await session.fail("click_button_by_text", { text: "Never", wait_ms: 200 })).code).toBe("not_found");
  });
});

describe("assert_screen_text", () => {
  it("finds on-screen text of every kind and says what it searched", async () => {
    for (const text of ["UI Fixture", "Bold and red", "Alice", "Type here", "40%", "Gold Coins", "Map", "Inside First", "Inner Button", "Window Text", "Line two"]) {
      const result = await session.ok<TextResult>("assert_screen_text", { text });
      expect(result.passed, text).toBe(true);
    }
    const result = await session.ok<TextResult>("assert_screen_text", { text: "Type here" });
    expect(result.matches[0]).toMatchObject({ path: "/root/UI/EmptyEdit", placeholder: true });
    expect(result.searched).toContain("Label3D");
    expect(result.not_searched).toContain("draw_string");
    const covered = await session.ok<TextResult>("assert_screen_text", { text: "Covered Button" });
    expect(covered.passed).toBe(true);
    expect(covered.matches[0]?.covered_by).toMatchObject({ path: "/root/UI/Cover" });
  });

  it("does not count hidden, clipped, off-screen or custom-drawn text", async () => {
    for (const text of ["Secret", "Clipped Away", "Far Away", "Drawn Text", "Inside Second"]) {
      const result = await session.ok<TextResult>("assert_screen_text", { text });
      expect(result.passed, text).toBe(false);
      expect(result.message).toContain("not shown");
      expect(result.visible_texts?.length).toBeGreaterThan(5);
      expect(result.visible_texts?.length).toBeLessThanOrEqual(50);
      expect((await session.ok<TextResult>("assert_screen_text", { text, absent: true })).passed).toBe(true);
    }
    const shown = await session.ok<TextResult>("assert_screen_text", { text: "Play", absent: true });
    expect(shown.passed).toBe(false);
    expect(shown.message).toContain("should not be");
  });

  it("matches exactly, by regular expression and inside a region", async () => {
    expect((await session.ok<TextResult>("assert_screen_text", { text: "play", exact: true })).passed).toBe(false);
    expect((await session.ok<TextResult>("assert_screen_text", { text: "Play", exact: true })).passed).toBe(true);
    const regex = await session.ok<TextResult>("assert_screen_text", { text: "^\\d+%$", regex: true });
    expect(regex.matches.map((m) => m.text)).toEqual(["40%"]);
    expect((await session.ok<TextResult>("assert_screen_text", { text: "Play", region: [0, 40, 200, 60] })).passed).toBe(true);
    expect((await session.ok<TextResult>("assert_screen_text", { text: "Play", region: [600, 600, 100, 100] })).passed).toBe(false);
    for (const bad of [{ text: "(", regex: true }, { text: "x", exact: true, regex: true }, { text: "x", region: [1, 2] }, {}]) {
      expect((await session.fail("assert_screen_text", bad)).code).toBe("invalid_params");
    }
  });

  it("wait_ms waits for text to appear, and for it to go with absent", async () => {
    const before = Date.now();
    await inGame(session, 'scene.get_tree().create_timer(0.3).timeout.connect(func() -> void: scene.get_node("Title").text = "Ready!")\nreturn true');
    const appeared = await session.ok<TextResult>("assert_screen_text", { text: "Ready!", wait_ms: 3000 });
    expect(appeared.passed).toBe(true);
    // It waited for the 0.3 s timer; the round trips before the call use up
    // part of it on a slow machine, so the wait is checked from the test's
    // clock, which started before the timer.
    expect(appeared.waited_ms).toBeGreaterThan(0);
    expect(Date.now() - before).toBeGreaterThanOrEqual(250);
    await inGame(session, 'scene.get_tree().create_timer(0.3).timeout.connect(func() -> void: scene.get_node("Title").text = "UI Fixture")\nreturn true');
    expect((await session.ok<TextResult>("assert_screen_text", { text: "Ready!", absent: true, wait_ms: 3000 })).passed).toBe(true);
  });

  it("finds a popup's text once it is open, and a HUD label as the score changes", async () => {
    await playGame(session, PLAYTEST_LEVEL, { restart: true });
    expect((await session.ok<TextResult>("assert_screen_text", { text: "Paused" })).passed).toBe(false);
    await session.ok("simulate_key", { key: "Escape" });
    expect((await session.ok<TextResult>("assert_screen_text", { text: "Paused", wait_ms: 1000 })).passed).toBe(true);
    const resume = await session.ok<Clicked>("click_button_by_text", { text: "Resume" });
    expect(resume.pressed_emitted).toBe(true);
    expect((await session.ok<TextResult>("assert_screen_text", { text: "Paused", absent: true, wait_ms: 1000 })).passed).toBe(true);
    await inGame(session, "scene.add_score(5)\nreturn true");
    expect((await session.ok<TextResult>("assert_screen_text", { text: "Score: 5", exact: true })).passed).toBe(true);
    await playGame(session, PLAYTEST_UI, { restart: true });
  });
});
