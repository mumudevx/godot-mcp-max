# M5a spec: input simulation, input map and live observation

Ten new tools: five in a new `input` toolset, two input map tools in the `project` group of tools, and three runtime tools. Conventions as in the existing code and earlier specs; windowed runs are allowed for tests gated by `GODOT_MCP_MAX_WINDOWED_TESTS=1`.

The input tools act on the running game through the game bridge (`runtime/`), like the M3 tools: `game_not_running`, `game_paused`, `game_exited` and `instance` behave the same.

## 0. Follow-ups (do these first)

1. **Flaky windowed test.** `runtime-pixels.test.ts` "record_frames writes frames in which the square moves" once recorded 3 frames where at least 5 were expected. Find the cause (the test's timing or the tool) and fix whichever is wrong.
2. **One-shot particles.** `create_particles` warns that the editor plays a one-shot system and then saves `emitting = false`, so the saved scene never plays in the game. A warning leaves the caller with a broken effect. Find a robust fix (for example: store `emitting = true` in the saved scene regardless of the editor's preview state, or document the one right way to trigger it from a script and return that snippet in the result) and test it in a running game.

## 1. Things to find out first

Write the answers in the report.

1. **Injection point.** `Input.parse_input_event` against `Viewport.push_input` for keys, mouse buttons, motion, actions, joypad and touch: which one reaches `_input`, `_unhandled_input`, `_gui_input`, `Input.is_action_pressed`, `Input.get_vector`, `Input.is_key_pressed` and `Input.get_mouse_position` / `get_global_mouse_position`; headless and windowed.
2. **Coordinates.** How a position given in viewport coordinates maps to what the game sees under stretch modes (`canvas_items`, `viewport`), a window size different from the viewport size, a Camera2D, and the game embedded in the editor against a floating window. The tools take viewport coordinates and report what they sent.
3. **The real mouse.** Whether injected mouse events move the user's pointer (`warp_mouse`) or are disturbed by the real pointer over a windowed game; the tools must not move the real pointer.
4. **Timing.** How to hold an input for a number of frames or milliseconds and guarantee the release even if the client disconnects or the call times out (no stuck keys); what happens to held inputs when the game pauses on an error.
5. **Input map at runtime.** Whether a change to the project's input map made in the editor reaches a running game, and how `InputMap` in the game differs from `ProjectSettings` `input/*` in the editor (built-in `ui_*` actions, deadzone, saved event formats for keys with `physical_keycode`, `keycode` and `key_label`).
6. **Signals with arguments.** How to connect at runtime to a signal of any arity without knowing its argument count, and how to encode the arguments.

## 2. Input tools (`input` toolset)

All take `instance?`. Every tool releases what it pressed, unless `hold: true` is given; held inputs are listed in results (`"held": [...]`) and released by `release_all: true` on any input tool, on game stop, and when the editor plugin is disabled.

### `simulate_key`
Input: `key` (a key name as Godot prints it, for example `"W"`, `"Space"`, `"Escape"`, `"Shift+A"`, or `{"keycode"?, "physical_keycode"?, "unicode"?}`), `action` (`tap` default, `press`, `release`), `duration_ms?` or `frames?` for a tap (decide the default by experiment: the shortest hold that `is_action_just_pressed` reliably sees in both `_process` and `_physics_process`), `modifiers?`, `text?` (type a string into the focused control as key events with unicode).
Result: `{"key", "events_sent", "held", "actions_triggered": [<input map actions this key matches>]}`. An unknown key name gets suggestions.

### `simulate_mouse_click`
Input: `position?` (`[x, y]` in viewport coordinates) or `node?` (a Control or a CanvasItem or Node3D: its centre on screen, 3D through the current camera), `button` (`left` default, `right`, `middle`, `wheel_up`, `wheel_down`), `double?`, `action` (`click` default, `press`, `release`), `modifiers?`.
Result: `{"position", "button", "events_sent", "target"?: <the Control under the point, if any>}`. A node that is off screen or hidden is refused with its rectangle and the viewport size.

### `simulate_mouse_move`
Input: `position?` or `node?`, `relative?` (`[dx, dy]`, for mouse-look), `duration_ms?` and `steps?` (a drag-like glide instead of a jump), `buttons?` (buttons held during the move, for drags).
Result: `{"from", "to", "events_sent"}`.

### `simulate_action`
Input: `action` (an input map action), `strength?` (0 to 1, default 1), `mode` (`tap` default, `press`, `release`), `duration_ms?` or `frames?`.
Result: `{"action", "events_sent", "held"}`. An unknown action gets suggestions from the game's InputMap. Must be visible to `Input.is_action_pressed`, `is_action_just_pressed`, `get_action_strength`, `get_axis` and `get_vector`, and to `_input(event)` as an `InputEventAction`.

### `simulate_sequence`
Input: `steps` (up to 500): each one of `{"key": ...}`, `{"action": ...}`, `{"click": ...}`, `{"move": ...}`, `{"wait_ms": n}`, `{"wait_frames": n}`, `{"wait_for": {"node"?, "property"?, "equals"?, "timeout_ms"}}`, `{"screenshot": true}`, with the fields of the single tools; `stop_on_error` (default true).
Result: `{"steps": [{"index", "ok", "result" or "error", "at_ms", "frame"}], "completed", "held", "duration_ms"}` and the screenshots as images. The whole sequence runs inside the game with frame-accurate timing, not as round trips; everything it pressed is released at the end, also on failure.

## 3. Input map tools (editor side, existing project toolset)

### `get_input_actions`
Input: `filter?`, `include_builtin` (default false: hide the engine's `ui_*` actions unless the project overrides them), `game?` (read the running game's InputMap instead).
Result: `{"actions": [{"name", "deadzone", "builtin", "overridden", "events": [{"type": "key" | "mouse_button" | "joypad_button" | "joypad_motion", "text": "W (Physical)", ...fields}]}], "total"}`.

### `set_input_action`
Input: `action`, `events?` (replace the list; each as returned above, or shorthand strings such as `"W"`, `"Space"`, `"mouse_left"`, `"joy_a"`, `"joy_left_x-"`), `add_events?`, `remove_events?`, `deadzone?`, `remove?` (delete the action), `apply_to_game` (default true when a game runs).
Result: `{"action", "created" | "updated" | "removed", "events", "saved": true, "applied_to_game"}`. Written to `project.godot` the way the editor's Input Map dialog writes it, and the open Project Settings dialog shows it. Removing or changing a built-in action is allowed (it is an override) and reported as such.

## 4. Live observation (runtime toolset)

### `monitor_properties`
Input: `targets` (up to 50 of `{"path", "property"}`), `duration_ms` (up to 60000) or `frames`, `interval_frames` (default 1), `physics?` (sample in the physics step), `only_changes` (default true).
Result: `{"samples": [{"frame", "time_ms", "values": {...}}], "summary": [{"path", "property", "min", "max", "first", "last", "changes"}], "truncated"}`; large results through the existing large-payload path. A node that disappears mid-run is reported, not an error.

### `watch_signals`
Input: `targets` (up to 50 of `{"path", "signal"}`, or `{"path"}` for all signals of a node, or `{"group"}`), `duration_ms` or `until` (`{"signal_count": n}` or `{"path", "signal"}`), `max_events` (default 500).
Result: `{"events": [{"frame", "time_ms", "path", "signal", "args": [...]}], "counts": {...}, "ended_by": "duration" | "until" | "max_events" | "game_exited", "truncated"}`.

### `set_game_speed`
Input: `speed` (`Engine.time_scale`, 0 to 100) and/or `paused` (the scene tree's pause, not the debugger's), `physics_ticks?`.
Result: `{"speed", "paused", "physics_ticks_per_second", "previous": {...}}`. Reset to the previous values by `{"reset": true}`.

`monitor_properties`, `watch_signals` and `simulate_sequence` are long calls: they must not block other tool calls to the editor, and they end cleanly with a partial result when the game stops.

## 5. Tests

- A fixture game (`test/fixtures/input/`): a 2D character moved by actions and by raw keys, a 3D mouse-look camera, a UI with buttons, a LineEdit and a slider, a script that records every event it receives in `_input`, `_unhandled_input` and `_gui_input` so tests can read exactly what arrived.
- Per tool: happy path, every refusal, edge cases. Each input kind is checked against every consumer listed in question 1.
- No stuck inputs: after a timed-out call, after `stop_scene` during a hold, after a script error pause, after a client disconnect.
- Coordinates under two stretch modes, a moved Camera2D and a non-default window size; `node` targets in 2D, UI and 3D.
- `set_input_action`: undo is not expected (project settings), but persistence is: the file content, a fresh editor, and a game started afterwards; a running game sees the change.
- Headless covers everything it can (find out how far); gated windowed tests cover what needs a window, including that the real mouse pointer does not move (read the pointer position before and after through the OS or DisplayServer).
- `simulate_sequence` timing: steps land on the frames requested (the fixture records frame numbers).
- e2e: every new tool once through the MCP client, and `--toolsets input`.
- All default suites green in three consecutive runs, the gated windowed files too; no Godot process left; isolated home kept.

## 6. Docs

`docs/wiki/Input.md`; update `docs/wiki/Runtime.md`, `docs/wiki/Project.md` (or wherever the project settings tools are documented), `docs/wiki/Home.md`, `docs/TOOLS.md`, README. A tool is `stable` only when its tests pass in this environment, including its gated windowed tests.

## 7. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, every Godot process through the isolated-home helpers, headless by default and windowed only in gated tests. The tools never move the user's real mouse pointer or send OS-level input. Report deviations and anything you could not verify.
