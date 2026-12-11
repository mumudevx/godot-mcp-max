# M5b spec: recording, UI and world interaction, and playtests

Thirteen new tools: seven in the `input` and `runtime` toolsets and six in a new `testing` toolset. Conventions as in the existing code and earlier specs; windowed runs are allowed for tests gated by `GODOT_MCP_MAX_WINDOWED_TESTS=1`. Everything here acts on the running game through the game bridge and builds on the M5a code (`runtime/game_input.gd`, `runtime/game_observe.gd`, the long-call progress path); do not write a second input path.

## 0. Follow-ups (do these first)

1. **`wait_for` wording.** A timed-out `wait_for` step in `simulate_sequence` says "wait_for: Hero was not met within 300 ms.". Say what was waited for and what was seen, for example "Hero.jumps did not become 7 within 300 ms (last value 1)."
2. **Flaky windowed test.** `runtime-pixels.test.ts` `capture_frames` once timed out after 31.5 s with the windowed game not answering. Find out whether a windowed game that is hidden or covered by another window stops processing frames on macOS (occlusion throttling), and whether the tools can prevent that for a debugged game or must report it. A tool call must not hang for 30 s: detect a game that stopped drawing and say so in the error.
3. **Text typed into a control triggers actions.** `simulate_key {"text": "Hi 5"}` sends a Space key event, which also fires `jump`, `ui_accept` and `ui_select`. That is what a real keyboard does, so keep it, but report `actions_triggered` for typed text too (it is empty today) and say so in the docs.

## 1. Things to find out first

Write the answers in the report.

1. **Recording.** What to record so that a replay reproduces a session: raw events from `_input` on the root viewport against polled state; how frame numbers, physics ticks and wall time relate; which timing base makes a replay deterministic enough for a physics platformer (replay by physics tick, by frame, or by time), and what remains non-deterministic. Whether the real pointer and window focus disturb a recording or a replay in a windowed game.
2. **UI discovery.** How to list what a player can see and use: visibility in the tree, clipping, being covered by another Control (`gui_pick` at the centre or an equivalent), disabled state, focus, Controls inside SubViewports, popups and windows; where each kind keeps its text (Button, Label, RichTextLabel, LineEdit, TextEdit, ItemList, Tree, OptionButton, TabBar, tooltips).
3. **Screen text.** Whether text that is on screen can be found without OCR by walking Controls, `Label3D` and custom `_draw` text; say what cannot be found.
4. **Navigation.** What exists at runtime for path finding in 2D and 3D (`NavigationServer` maps, `NavigationAgent` nodes, whether a map is ready), and what `navigate_to` can do in a game with no navigation data.
5. **Moving a character.** How to drive a `CharacterBody2D`/`3D` to a point with simulated input only (which actions move it, found from the input map or given by the caller) against setting its position; which is honest for a test.
6. **Stress.** Which measurements matter (frame time percentiles, physics time, memory, object and node counts, orphan nodes, draw calls) and how to take them without the measurement dominating.

## 2. Input recording (`input` toolset)

### `start_recording`
Input: `instance?`, `include` (default `["key", "mouse_button", "mouse_motion", "action", "joypad"]`), `max_events` (default 20000), `max_duration_ms` (default 600000).
Result: `{"recording": true, "started_frame", "started_ms"}`. One recording per game; a second start is refused unless `restart: true`.

### `stop_recording`
Input: `instance?`, `save_path?` (a `.json` file under `res://` or `user://`), `discard?`.
Result: `{"events": n, "duration_ms", "frames", "physics_ticks", "path"?, "recording": {...}}`; the recording itself is returned inline when small and always written to `save_path` when given. The format is documented, versioned and readable (one entry per event with frame, tick, time and the event fields), so a person or a tool can edit it.

### `replay_recording`
Input: `instance?`, `path` or `recording`, `speed?`, `timing` (`physics_tick` default, `frame`, `time`), `from?`/`to?` (event range), `wait` (default true: return when the replay ends), `checkpoints?` (`[{"at_ms" or "at_event", "node", "property", "equals"?}]`: values to sample or check during the replay).
Result: `{"events_replayed", "duration_ms", "completed", "checkpoints": [...], "held": []}`. Releases everything at the end, also on failure. Refused while a recording runs.

## 3. UI and world interaction (`runtime` toolset)

### `find_ui_elements`
Input: `instance?`, `root?` (a node to search under), `text?` (substring, case-insensitive; `exact?`), `type?` (a class), `visible_only` (default true), `interactive_only?`, `limit` (default 200).
Result: `{"elements": [{"path", "type", "text", "rect": [x, y, w, h], "visible", "on_screen", "covered_by"?, "disabled"?, "focused"?, "value"?, "tooltip"?}], "total", "truncated", "viewport_size"}`.

### `click_button_by_text`
Input: `instance?`, `text`, `exact?`, `type?` (default any BaseButton; also tabs and item-list rows if you can make it reliable), `index?` (when several match), `wait_ms?` (wait for it to appear).
Result: `{"clicked": {"path", "text", "position"}, "pressed_emitted": bool}`. Clicks through the real input path (`simulate_mouse_click`), not by emitting `pressed`. No match lists the texts that are on screen; several matches without `index` list them; a disabled or covered button is refused with the reason.

### `find_nearby_nodes`
Input: `instance?`, `origin` (a node path or a position), `radius`, `type?`, `group?`, `limit` (default 50), `include_hidden?`.
Result: `{"origin", "dimension": "2d" | "3d", "nodes": [{"path", "type", "distance", "position", "groups"}], "total"}`, sorted by distance. Works for Node2D, Control and Node3D origins; mixing dimensions is refused.

### `navigate_to`
Input: `instance?`, `node` (the character), `target` (a position or a node), `method` (`auto` default, `agent`: drive a NavigationAgent child, `path_input`: follow the navigation path with simulated movement actions, `direct_input`: steer straight at it), `actions?` (`{"left", "right", "up", "down"}` or `{"forward", ...}`; guessed from the input map when missing and reported), `arrive_distance?`, `timeout_ms` (default 15000).
Result: `{"arrived": bool, "distance_left", "duration_ms", "path": [...points...], "method", "actions_used", "stuck"?: {...}}`. A timeout or a character that stops making progress is a normal result with `arrived: false`.

### `move_to`
Input: `instance?`, `node`, `position`, `mode` (`teleport` default: set the position, with `reset_physics?` for bodies; `input`: the `direct_input` steering of `navigate_to`).
Result: `{"node", "from", "to", "mode"}`. The docs say plainly that teleporting is a test set-up shortcut, not a player action.

## 4. Testing tools (`testing` toolset)

### `assert_node_state`
Input: `instance?`, `node`, `checks` (a list of `{"property", "equals"? | "not_equals"? | "greater"? | "less"? | "between"? | "approx"?: {"value", "tolerance"} | "matches"? (regex) | "exists"?}`, property paths as elsewhere), `in_group?`, `visible?`, `wait_ms?` (retry until all pass or time runs out).
Result: `{"passed": bool, "checks": [{"property", "expected", "actual", "passed"}], "waited_ms"}`. A failed assertion is a normal result (`passed: false`), not a tool error; a missing node is a failed check unless `exists: false` was asked.

### `assert_screen_text`
Input: `instance?`, `text`, `exact?`, `regex?`, `absent?` (assert it is not shown), `region?`, `wait_ms?`.
Result: `{"passed", "matches": [{"path", "text", "rect"}], "visible_texts": [...up to 50, when it fails...], "waited_ms"}`. Uses the UI walk of `find_ui_elements` (question 3); the result says which kinds of text were searched.

### `run_test_scenario`
Input: `name`, `scene?` (start this scene first; default: use the running game or the main scene), `steps` (up to 500: the `simulate_sequence` steps plus `{"assert_node": {...}}`, `{"assert_text": {...}}`, `{"click_text": "..."}`, `{"navigate": {...}}`, `{"set": {"node", "property", "value"}}`, `{"call": {"node", "method", "args"}}`, `{"screenshot": "label"}`, `{"speed": n}`), `stop_on_failure` (default true), `timeout_ms`, `stop_game_after` (default: true when the tool started it), `screenshot_on_failure` (default true when the game is windowed).
Result: `{"name", "passed", "steps": [...per step: ok, kind, duration, result or failure...], "failed_step"?, "duration_ms", "errors": [<game errors logged during the run>], "screenshots": [...]}`. Game script errors during the run fail the scenario. The result is stored for `get_test_report`.

### `run_stress_test`
Input: `instance?`, `duration_ms` (up to 300000), `actions?` (random input: which actions and keys, a seed, a rate), `spawn?` (`{"scene", "count", "parent", "area"?}`: instance a scene many times), `sample_interval_frames?`, `budget?` (`{"fps_min"?, "frame_ms_p95"?, "memory_mb"?, "nodes_max"?, "orphans_max"?}`).
Result: `{"duration_ms", "frames", "fps": {"avg", "min", "p5"}, "frame_ms": {"avg", "p50", "p95", "p99", "max"}, "physics_ms", "memory": {"start", "end", "peak"}, "nodes": {"start", "end", "peak"}, "orphans": {...}, "errors": [...], "budget": {"passed", "violations": [...]}, "seed"}`. Reproducible given the seed as far as the game is. Stored for `get_test_report`.

### `get_test_report`
Input: `format` (`json` default, `markdown`, `junit`), `save_path?`, `clear?`, `last?` (only the last n runs).
Result: the report of the scenarios and stress tests run in this editor session: totals, per-run results, failures with their step, error text and screenshot paths. Kept on the editor side so it survives game restarts; `clear` empties it.

Long calls (`replay_recording`, `navigate_to`, `run_test_scenario`, `run_stress_test`) follow the M5a rules: they do not block other tool calls, and they end with a partial result when the game exits or pauses.

## 5. Tests

- Extend the input fixture into a small playable game (`test/fixtures/playtest/`): a 2D platformer character with gravity and jump, a 3D character on a navigation mesh with an obstacle, a menu with buttons, a HUD with a score label, a pause popup, a pickup that changes the score.
- Per tool: happy path, every refusal, edge cases.
- Record a played sequence (driven by the M5a tools), replay it in a fresh game, and compare the character's path within a tolerance, for each timing mode; say which modes are reliable.
- `find_ui_elements` and `assert_screen_text` against hidden, clipped, covered, disabled and SubViewport controls and every text-bearing Control type listed in question 2.
- `navigate_to` with and without navigation data, around the obstacle, to an unreachable target, with a character that gets stuck.
- `run_test_scenario`: a passing playtest, a failing assertion with `stop_on_failure` on and off, a scenario during which the game throws a script error, a scenario that starts the game itself.
- `get_test_report` in all three formats; the JUnit output parses as XML.
- **M5 acceptance scenario** (one test, headless as far as possible and a gated windowed variant with screenshots): a scripted playtest starts the game from the menu with `click_button_by_text`, drives the character with simulated input to a pickup, asserts the node state and the score text on screen, and produces a report with all steps passed; a second run with a deliberately wrong assertion fails at the right step with the right message.
- e2e: every new tool once through the MCP client, and `--toolsets testing`.
- All default suites green in three consecutive runs, the gated windowed files too; no Godot process left; isolated home kept.

## 6. Docs

`docs/wiki/Testing.md` (with one complete worked playtest), update `docs/wiki/Input.md`, `docs/wiki/Runtime.md`, `docs/wiki/Home.md`, `docs/TOOLS.md`, README. A tool is `stable` only when its tests pass in this environment, including its gated windowed tests.

## 7. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, every Godot process through the isolated-home helpers, headless by default and windowed only in gated tests. The tools never move the user's real mouse pointer or send OS-level input. Report deviations and anything you could not verify.
