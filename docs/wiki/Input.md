# Input

Simulated keys, mouse and input map actions in the game the editor is running. All five tools are in the `input` toolset, need Godot 4.5 or newer and a game started from the editor with the game bridge (see [Runtime](Runtime.md#the-game-bridge)). The input map itself (`get_input_actions`, `set_input_action`) is on the [Project](Project.md#input-map) page.

| Tool | Status | Purpose |
|---|---|---|
| [`simulate_key`](#simulate_key) | stable | Press, release or tap a key or a combination, or type text. |
| [`simulate_mouse_click`](#simulate_mouse_click) | stable | Click at a position or on a node, double click, wheel, press or release a button. |
| [`simulate_mouse_move`](#simulate_mouse_move) | stable | Move the pointer to a position or node, glide, drag, or move by a relative amount (mouse-look). |
| [`simulate_action`](#simulate_action) | stable | Press or tap an input map action with a strength. |
| [`simulate_sequence`](#simulate_sequence) | stable | Up to 500 timed steps run inside the game with frame-exact waits. |

Examples are real results from a headless Godot 4.7.2 editor running the input test fixture (`test/fixtures/input/`) as a headless game.

## How input reaches the game

The tools build `InputEvent` objects inside the game and hand them to `Input.parse_input_event`, the path real device events take. Measured on Godot 4.7.2:

- **Polling and callbacks alike.** The events update the input state the game polls (`Input.is_action_pressed`, `is_action_just_pressed`, `get_action_strength`, `get_axis`, `get_vector`, `is_key_pressed`, `is_physical_key_pressed`, `is_mouse_button_pressed`, `get_mouse_button_mask`) and reach `_input`, the controls' `_gui_input` and `_unhandled_input`. (`Viewport.push_input`, the other way in, reaches the callbacks in the same frame but does not change `Input`'s state, so a game that polls would not see it.)
- **One frame later.** `Input` buffers events and delivers them at the start of the next frame: an event sent in frame N reaches the game in frame N + 1. Every tool returns after its events have arrived. `frame` in results is the engine frame in which the tool sent its first event.
- **Keys carry every key code.** A key event has `keycode`, `physical_keycode` and `key_label` set alike (a US layout), and `unicode` for printable keys, so it matches input map events of every key mode ("Keycode", "Physical Keycode", "Key Label") and types into a focused `LineEdit`.
- **Combinations press the modifier keys.** `"Shift+A"` sends Shift down, A down with `shift_pressed`, A up, Shift up, as a keyboard does. The Shift key's own press carries the shift flag too (its `as_text()` is `"Shift+Shift"`, like a real one).
- **Actions.** `simulate_action` sends an `InputEventAction`, which sets the action and its strength directly; `_input` receives the `InputEventAction` (its `as_text()` is the first key of the action, for example `"Space"`).
- **Joypads and touch** are not simulated by these tools; an `InputEventScreenTouch` sent the same way also produces emulated mouse events (`emulate_mouse_from_touch`).

### How long a tap is held

A press and a release in the same frame make `is_action_just_pressed` and `is_action_just_released` true together for one frame while `is_action_pressed` is never true; a press held for one frame is seen by `_process` but often not by `_physics_process` (60 ticks per second against a faster frame rate). The default tap therefore holds until both have seen it: at least two process frames and one physics tick after the press arrived. `frames` or `duration_ms` hold longer. With the default, a jump that a game checks in either `_process` or `_physics_process` with `is_action_just_pressed` is counted exactly once in each.

### Positions

`position` is in viewport coordinates: `[0, 0]` is the top left of the game's viewport and the size is `get_viewport().get_visible_rect().size`, the coordinates Controls use (the project's viewport size, widened by stretch aspect `expand`). The tools convert a position for the window with the root viewport's final transform (`get_final_transform()`), so the same position hits the same control under every stretch mode (`disabled`, `canvas_items`, `viewport`), every aspect and every window size. In a headless game the window is 64 x 64 pixels: with stretch mode `canvas_items` and aspect `expand` the 1280 x 720 fixture becomes a 1280 x 1280 viewport; without stretching the viewport is 64 x 64.

`node` aims at a node's centre on screen:

| Node | Point |
|---|---|
| `Control` | The centre of its rectangle on screen (`get_global_transform_with_canvas()`), so a control inside a `CanvasLayer` or a scaled container is hit where it is drawn. |
| `Node2D` and other `CanvasItem`s | Its origin through its canvas, so a moved or zoomed `Camera2D` is taken into account. |
| `Node3D` | Its origin through the viewport's current `Camera3D` (`unproject_position`). |

Refusals (`invalid_params`): a position outside the viewport (`data: {"position", "viewport_size"}`); a node that is hidden (not visible in the tree), off screen (`data: {"node", "rect" or "position", "viewport_size"}`), behind the 3D camera, in a `SubViewport`, a 3D node with no current camera, or a node without a position (a plain `Node`). A path that does not resolve is `not_found` with close paths in `data.suggestions`.

A game embedded in the editor's Game tab was not tested: the tools inject inside the game process in its own window coordinates, which should not depend on where the window is shown.

### The real mouse and keyboard

The tools never move the real pointer, never send OS-level input and never call `Input.warp_mouse`; the windowed tests check that `DisplayServer.mouse_get_position()` (the real pointer) is the same before and after clicks, glides and drags. Two consequences in a windowed game:

- `get_viewport().get_mouse_position()` keeps reporting the real pointer, not the simulated one (in a headless game it follows the simulated events). Read `event.position` in input callbacks, or keep the last motion event's position, when a game should follow simulated motion.
- The real pointer moving over the game window sends real motion events at the same time, which a mouse-look camera or a drag also sees. Keep the pointer away from the window during a test that depends on motion.

Godot also releases every pressed input when the game window loses focus (`Input.release_pressed_events`), so a long hold in a windowed game can end early if another window is focused.

### Held inputs and how they are released

A tap (the default) releases everything it pressed before the tool returns. `action: "press"` (keys and buttons), `mode: "press"` (actions) or `hold: true` keep the input held across calls; every result lists what is held in `held`, and `release_all: true` on any input tool releases everything (alone it only releases and returns `released`). Held inputs are also released:

- when the game stops (a new game starts with nothing held);
- when the editor plugin is disabled, and when its last client disconnects (with several clients connected, a client that disconnects leaves the others' holds alone);
- at the end of a `simulate_sequence`, for everything the sequence pressed, also after a failed step.

The waiting runs inside the game, so a timed tap still ends on time when the client gave up waiting, the connection dropped or the editor's call timed out. A game stopped in the Godot debugger (a script error or breakpoint) is frozen with its inputs as they were; the call answers `game_paused` at once, and when the game is continued the timed taps finish and release. A paused scene tree (`get_tree().paused`) does not stop the tools.

### Errors

Every tool can return the [runtime errors](Runtime.md#errors-every-runtime-tool-can-return): `game_not_running`, `game_paused`, `game_exited`, `timeout`, and `invalid_params` with `data.instances` for a game instance that does not run.

## `simulate_key`

Taps, presses or releases a key or a combination, or types text into the focused control.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `key` | string or object | | A key name as Godot prints it (`"W"`, `"Space"`, `"Escape"`, `"Enter"`, `"Left"`, `"F1"`, `"Kp 5"`; a few aliases such as `"Esc"` work), a combination (`"Shift+A"`, `"Ctrl+S"`), or `{"keycode"?, "physical_keycode"?, "unicode"?}` (names or numbers; `unicode` a character or its code). |
| `action` | `tap`, `press`, `release` | `tap` | |
| `frames` | integer 0 to 3600 | | Hold a tap for this many process frames. |
| `duration_ms` | integer 0 to 60000 | | Hold a tap for this many milliseconds (not with `frames`). |
| `hold` | boolean | false | Keep the key held after the press (same as `action: "press"`). |
| `modifiers` | array | | `shift`, `ctrl`, `alt`, `meta` (aliases `cmd`, `command`, `control`, `option`): pressed around the key and set on its event. |
| `text` | string, up to 1000 characters | | Type this text: a press and release with `unicode` per character, all in one frame. Not with `key`. |
| `release_all` | boolean | false | Release every held simulated input first; alone, only release. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"key", "events_sent", "held", "actions_triggered", "frame", "was_held"?, "released"?}`. `actions_triggered` lists the game's input map actions the key event matches (`InputMap.event_is_action`). `was_held` (for `release`) says whether the key was held by the tools; the release is sent either way. For `text`: `{"text", "events_sent", "held", "frame"}`.

### Examples

`{"key": "Space"}`:

```json
{"key": "Space", "actions_triggered": ["jump", "ui_accept", "ui_select"], "frame": 123, "events_sent": 2, "held": []}
```

`{"key": "W", "action": "press"}`, then `{"release_all": true}`:

```json
{"key": "W", "actions_triggered": ["move_up"], "frame": 145, "events_sent": 1, "held": ["W"]}
{"released": ["W"], "events_sent": 1, "held": []}
```

An unknown key, `{"key": "Spcae"}`:

```json
{"code": "invalid_params", "message": "key: Spcae is not a key name.", "hint": "Use a key name as Godot prints it, for example \"W\", \"Space\", \"Escape\", \"Enter\", \"Left\" or \"F1\".", "data": {"key": "Spcae", "suggestions": ["Space"]}}
```

## `simulate_mouse_click`

Moves the simulated pointer to a position or a node (a motion event first, so hover and focus follow) and clicks, or only presses or releases a button.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `position` | `[x, y]` | | Viewport coordinates. |
| `node` | string | | A node to aim at (see [Positions](#positions)). Not with `position`. Without either, the button acts where the simulated pointer is (for `release`). |
| `button` | `left`, `right`, `middle`, `wheel_up`, `wheel_down`, `wheel_left`, `wheel_right`, `xbutton1`, `xbutton2` | `left` | Wheel buttons send a press and a release in the same frame, like a wheel. |
| `double` | boolean | false | A second press with `double_click` set (only with `action: "click"`). |
| `action` | `click`, `press`, `release` | `click` | |
| `hold` | boolean | false | Keep the button held (same as `action: "press"`). |
| `modifiers` | array | | Modifier flags on the events. |
| `frames`, `duration_ms` | | | How long a click is held (see [How long a tap is held](#how-long-a-tap-is-held)). |
| `release_all` | boolean | false | As for `simulate_key`. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"position", "button", "node"?, "events_sent", "held", "target"?, "frame"}`. `position` is what was sent, in viewport coordinates; `node` the absolute path aimed at; `target` (`{"path", "type"}`) the control under the pointer after the click (`Viewport.gui_get_hovered_control()`), absent when no control is there.

### Examples

`{"node": "UI/StartButton"}` (a `Button` from (100, 100) to (300, 160) in a `CanvasLayer`):

```json
{"position": [200, 130], "button": "left", "frame": 168, "node": "/root/Main/UI/StartButton", "target": {"path": "/root/Main/UI/StartButton", "type": "Button"}, "events_sent": 3, "held": []}
```

The button's `pressed` signal fires once; its `_gui_input` receives the press at local position (100, 30).

`{"position": [99999, 5]}`:

```json
{"code": "invalid_params", "message": "position [99999.0, 5.0] is outside the viewport (1280.0 x 1280.0).", "hint": "Positions are viewport coordinates from [0, 0] to the viewport size.", "data": {"position": [99999, 5], "viewport_size": [1280, 1280]}}
```

## `simulate_mouse_move`

Moves the simulated pointer: to a position or a node, or by `relative` (events carry `relative` and `velocity`, for mouse-look). With `duration_ms` or `steps` the move glides in several motion events; with `buttons` it drags (buttons pressed at the start and released at the end unless `hold`).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `position` | `[x, y]` | | Where to move to. |
| `node` | string | | A node to move to. |
| `relative` | `[dx, dy]` | | Move by this much instead; the position is not checked against the viewport. |
| `duration_ms` | integer 0 to 60000 | | Glide over this time (one event per frame unless `steps`). |
| `steps` | integer 0 to 1000 | | Number of motion events of the glide. |
| `buttons` | array of `left`, `right`, `middle`, `xbutton1`, `xbutton2` | | Buttons held during the move (a drag). |
| `hold` | boolean | false | Keep the drag's buttons held at the end. |
| `modifiers` | array | | Modifier flags on the events. |
| `release_all` | boolean | false | As for `simulate_key`. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

Exactly one of `position`, `node` and `relative`.

### Result

`{"from", "to", "node"?, "events_sent", "held", "frame"}` in viewport coordinates.

### Examples

`{"position": [200, 200], "duration_ms": 100}`:

```json
{"from": [636.67, 630], "to": [200, 200], "events_sent": 6, "held": [], "frame": 212}
```

A slider drag: `{"position": [250, 315]}`, then `{"position": [399, 315], "buttons": ["left"], "steps": 10}` moves an `HSlider` from 100 to 400 pixels to its maximum. A mouse-look camera turning by `relative.x * 0.005` turns by -0.5 radians for `{"relative": [100, 0]}`; `{"relative": [-100, 0], "steps": 5}` turns it back in five events.

## `simulate_action`

Presses (and releases) an input map action as an `InputEventAction`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `action` | string | | An action of the running game's input map. |
| `strength` | number 0 to 1 | 1 | Seen by `get_action_strength`, `get_axis` and `get_vector`. |
| `mode` | `tap`, `press`, `release` | `tap` | |
| `hold` | boolean | false | Same as `mode: "press"`. |
| `frames`, `duration_ms` | | | How long a tap is held. |
| `release_all` | boolean | false | As for `simulate_key`. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"action", "strength", "events_sent", "held", "frame", "was_held"?}`.

### Examples

`{"action": "move_right", "strength": 0.5, "mode": "press"}` makes `Input.get_axis("move_left", "move_right")` 0.5 until the action is released.

An unknown action, `{"action": "jmp"}`:

```json
{"code": "not_found", "message": "The game's input map has no action jmp (action).", "hint": "Did you mean jump?", "data": {"action": "jmp", "suggestions": ["jump"]}}
```

## `simulate_sequence`

Runs up to 500 steps inside the game, one after the other, with no round trip between them, so waits are exact to the frame.

### Steps

| Step | Meaning |
|---|---|
| `{"key": ..., fields of simulate_key}` | A key step, for example `{"key": "W", "frames": 10}` or `{"key": "Shift", "action": "press"}`. |
| `{"action": "jump", fields of simulate_action}` | An action step. |
| `{"click": {fields of simulate_mouse_click} \| [x, y] \| "NodePath"}` | A click. |
| `{"move": {fields of simulate_mouse_move} \| [x, y] \| "NodePath"}` | A move. |
| `{"wait_ms": n}` | Wait n milliseconds (whole frames). |
| `{"wait_frames": n}` | Wait exactly n process frames. |
| `{"wait_for": {"node", "property"?, "equals"?, "gone"?, "timeout_ms"}}` | Wait like [`wait_for_node`](Runtime.md#wait_for_node); not met in time is a `timeout` step error. |
| `{"screenshot": true}` | Capture the frame (a windowed game only; a headless game fails the step with `headless_game`). |

Every step's fields and action names are checked before the first step runs (an error names the step: `"Step 1: ..."`, `data.step`). Positions and node targets are checked when their step runs, since a node may appear during the sequence.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `steps` | array, 1 to 500 | | The steps. |
| `stop_on_error` | boolean | true | Stop at the first failed step. |
| `release_all` | boolean | false | Release every held simulated input first. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"steps": [{"index", "kind", "ok", "result" | "error", "at_ms", "frame"}], "completed", "held", "released_at_end", "duration_ms", "frames", "screenshots": [{"path", "width", "height", "frame"}]}`, plus one image block per screenshot (inlined up to 5 MB each; larger ones are listed in `not_inlined`). `at_ms` is the time since the sequence started, `frame` the engine frame in which the step started; a step's events reach the game in `frame + 1`. Screenshots are PNG files in `.godot/mcp_max/captures/sequences/`.

A game that exits, stops in the debugger or does not answer in time ends the call with the steps done so far: `{"steps", "completed": false, "ended_by": "game_exited" | "game_paused" | "timeout", "error"}`. A sequence interrupted by the debugger finishes in the game when it is continued and releases what it pressed.

### Example

```json
{"steps": [{"key": "Space"}, {"wait_frames": 3}, {"click": "UI/StartButton"}, {"wait_ms": 50}, {"action": "jump"}, {"wait_for": {"node": "Player", "timeout_ms": 100}}]}
```

```json
{
  "steps": [
    {"index": 0, "kind": "key", "at_ms": 0, "frame": 251, "ok": true, "result": {"key": "Space", "actions_triggered": ["jump", "ui_accept", "ui_select"], "frame": 251, "events_sent": 2, "held": []}},
    {"index": 1, "kind": "wait_frames", "at_ms": 19, "frame": 254, "ok": true, "result": {"frames": 3}},
    {"index": 2, "kind": "click", "at_ms": 40, "frame": 257, "ok": true, "result": {"position": [200, 130], "button": "left", "frame": 257, "node": "/root/Main/UI/StartButton", "target": {"path": "/root/Main/UI/StartButton", "type": "Button"}, "events_sent": 3, "held": []}},
    {"index": 3, "kind": "wait_ms", "at_ms": 61, "frame": 260, "ok": true, "result": {"waited_ms": 50, "frames": 8}},
    {"index": 4, "kind": "action", "at_ms": 117, "frame": 268, "ok": true, "result": {"action": "jump", "strength": 1, "frame": 268, "events_sent": 2, "held": []}},
    {"index": 5, "kind": "wait_for", "at_ms": 136, "frame": 271, "ok": true, "result": {"found": true, "waited_ms": 0, "path": "/root/Main/Player"}}
  ],
  "completed": true, "held": [], "released_at_end": [], "duration_ms": 136, "frames": 20, "screenshots": []
}
```

## Tests

`input-keys`, `input-mouse`, `input-sequence` and `input-map` run the fixture game headless: taps seen once by `_process` and `_physics_process`, holds measured in frames and physics ticks, combinations, text typed into a `LineEdit`, action strengths, clicks on buttons by node and position, double, right and wheel clicks, hover, a slider drag, refusals, a moved `Camera2D`, the `viewport` and `disabled` stretch modes and an 800 x 600 viewport, 3D targets and mouse-look, sequence timing to the frame, and no input left pressed after a call the client gave up on, a `stop_scene` during a hold, a script error pause, a client disconnect and the plugin's release. `input-windowed` (only with `GODOT_MCP_MAX_WINDOWED_TESTS=1`) repeats clicks, glides and drags in a game window, checks that the real pointer did not move, resizes the window to 900 x 700, uses the `viewport` stretch mode, a 16:9 3D camera and a sequence screenshot.
