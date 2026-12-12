# Input

Simulated keys, mouse and input map actions in the game the editor is running, and recording and replaying input. All eight tools are in the `input` toolset, need Godot 4.5 or newer and a game started from the editor with the game bridge (see [Runtime](Runtime.md#the-game-bridge)). The input map itself (`get_input_actions`, `set_input_action`) is on the [Project](Project.md#input-map) page.

| Tool | Status | Purpose |
|---|---|---|
| [`simulate_key`](#simulate_key) | stable | Press, release or tap a key or a combination, or type text. |
| [`simulate_mouse_click`](#simulate_mouse_click) | stable | Click at a position or on a node, double click, wheel, press or release a button. |
| [`simulate_mouse_move`](#simulate_mouse_move) | stable | Move the pointer to a position or node, glide, drag, or move by a relative amount (mouse-look). |
| [`simulate_action`](#simulate_action) | stable | Press or tap an input map action with a strength. |
| [`simulate_sequence`](#simulate_sequence) | stable | Up to 500 timed steps run inside the game with frame-exact waits. |
| [`start_recording`](#start_recording) | stable | Record every input event the game receives, with frame, physics tick and time. |
| [`stop_recording`](#stop_recording) | stable | End the recording: inline, or a JSON file. |
| [`replay_recording`](#replay_recording) | stable | Send a recording to the game again, on physics ticks, frames or wall time. |

Examples are real results from a headless Godot 4.7.2 editor running the input test fixture (`test/fixtures/input/`) as a headless game; the recording examples use the playtest fixture (`test/fixtures/playtest/`). Scripted playtests that combine input with assertions are on the [Testing](Testing.md) page.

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

`{"key", "events_sent", "held", "actions_triggered", "frame", "was_held"?, "released"?}`. `actions_triggered` lists the game's input map actions the key event matches (`InputMap.event_is_action`). `was_held` (for `release`) says whether the key was held by the tools; the release is sent either way. For `text`: `{"text", "events_sent", "held", "actions_triggered", "frame"}`.

Typed text is real key events, so a character that is bound to an action fires it, as on a real keyboard: `{"text": "Hi 5"}` sends a Space key event, which also triggers `jump`, `ui_accept` and `ui_select` in a game that binds Space to them. `actions_triggered` lists every action the typed characters matched (each once). To fill a `LineEdit` without that, set its `text` property with `set_game_node_property` instead.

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
| `{"wait_for": {"node", "property"?, "equals"?, "gone"?, "timeout_ms"}}` | Wait like [`wait_for_node`](Runtime.md#wait_for_node); not met in time is a `timeout` step error that says what was waited for and what was seen: `Player.jumps did not become 7 within 150 ms (last value 3).`, `Nowhere did not appear within 100 ms.`, `Ghost.hp did not become 1 within 100 ms (the node Ghost does not exist).`, `Player was still there after 100 ms.` |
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

## Recording and replay

`start_recording` and `stop_recording` record every input event the game receives; `replay_recording` sends them again. Recording happens where the root viewport receives events (its `window_input` signal), before any node sees them, so a recording holds the simulated events of every input tool and, in a windowed game, real device input (keys, the real pointer over the window). Events from the input tools carry a marker, so `sources: "simulated"` or `"device"` can keep only one kind; device events have `"device_event": true` in the recording.

### The recording format

A recording is JSON, the same inline and in a file:

```json
{
  "format": "godot-mcp-max/input-recording", "version": 1,
  "godot_version": "4.7.2-stable (official)", "recorded_at": "2026-12-11T12:24:43",
  "scene": "res://playtest_fixture/level.tscn",
  "physics_ticks_per_second": 60, "time_scale": 1, "viewport_size": [1280, 1280],
  "include": ["key", "mouse_button", "mouse_motion", "action", "joypad"], "sources": "all",
  "duration_ms": 525, "frames": 76, "physics_ticks": 32, "ended_by": "stop", "truncated": false,
  "events": [
    {"type": "key", "pressed": true, "echo": false, "keycode": "D", "physical_keycode": "D", "key_label": "D", "unicode": 100, "modifiers": [], "device": 16, "frame": 7, "tick": 3, "ms": 48},
    {"type": "key", "pressed": false, "echo": false, "keycode": "D", "physical_keycode": "D", "key_label": "D", "unicode": 0, "modifiers": [], "device": 16, "frame": 37, "tick": 15, "ms": 255},
    {"type": "key", "pressed": true, "echo": false, "keycode": "Space", "physical_keycode": "Space", "key_label": "Space", "unicode": 32, "modifiers": [], "device": 16, "frame": 38, "tick": 16, "ms": 263},
    {"type": "key", "pressed": false, "echo": false, "keycode": "Space", "physical_keycode": "Space", "key_label": "Space", "unicode": 0, "modifiers": [], "device": 16, "frame": 40, "tick": 17, "ms": 277}
  ]
}
```

Every event has `frame` (process frames since the start), `tick` (physics ticks since the start), `ms` (milliseconds since the start) and `type`, then the fields of its kind:

| `type` | Fields |
|---|---|
| `key` | `pressed`, `echo`, `keycode`, `physical_keycode`, `key_label` (key names as Godot prints them), `unicode`, `modifiers` (`shift`, `ctrl`, `alt`, `meta`) |
| `mouse_button` | `button` (`left`, `right`, `middle`, `wheel_up`, ...), `pressed`, `double_click`, `position` (viewport coordinates), `factor`, `buttons` (held buttons), `modifiers` |
| `mouse_motion` | `position`, `relative`, `velocity`, `buttons`, `pressure`, `modifiers` |
| `action` | `action`, `pressed`, `strength` |
| `joypad_button` | `button`, `pressed`, `pressure` |
| `joypad_motion` | `axis`, `value` |
| `touch` | `index`, `pressed`, `double_tap`, `position` (only with `include: ["touch"]`) |
| `drag` | `index`, `position`, `relative`, `velocity` (only with `include: ["touch"]`) |

All carry `device`; real device events also `device_event: true`. Positions are viewport coordinates, as everywhere on this page, turned back into window coordinates when replayed, so a replay in a window of another size hits the same places (`viewport_size` records the viewport the positions belong to). A recording can be edited (events removed, positions moved) before replaying it; unknown fields are ignored, and a bad event (an unknown `type`, a key name that does not exist) is `invalid_params` naming it (`recording.events[3].type: ...`).

Motion events are recorded as the viewport receives them: `Input` merges consecutive motion events of one frame into one (accumulated input), so a recorded glide has at most one motion event per frame.

### What a replay repeats

Measured on Godot 4.7.2 with the playtest fixture (a `CharacterBody2D` platformer moved in `_physics_process`, 60 physics ticks per second, a headless game at about 140 frames per second). A walk right for 45 frames, a jump and a walk left were recorded once and replayed three times in each timing mode from the same start position; the character's x position afterwards:

| `timing` | Replays matching the recording |
|---|---|
| `physics_tick` (default) | 3 of 3, to the pixel |
| `frame` | 1 of 3; the others 5 pixels off (one physics tick of walking) |
| `time` | 0 of 3; all 5 pixels off |

An event sent during frame N reaches the game at the start of frame N + 1, before that frame's physics ticks. `physics_tick` sends each event at the end of the physics tick after which it arrived in the recording (counted from the start of the replay) and delivers it at once, so a physics-driven game sees the same input, `is_action_just_pressed` included, on the same tick, also when a frame runs several physics ticks (a slow machine or a low frame rate). Events of one tick are sent together. `frame` and `time` keep the process frame or wall clock spacing; since frames and physics ticks do not line up the same way twice, an event can land one tick early or late. Whatever the mode, a replay repeats only the input: randomness, timers, the frame rate and physics that depends on frame timing (`_process` movement with a varying `delta`) can still differ.

`speed` replays faster or slower. With `physics_tick` it scales `Engine.time_scale` and `Engine.physics_ticks_per_second` together during the replay (both restored afterwards), so the same ticks pass faster with the same step each; with `frame` and `time` only the spacing changes.

Godot releases every pressed input when a windowed game loses the focus (`Input.release_pressed_events`); a replay in a window that loses the focus can end up with keys released early. The recording itself records what the game received.

## `start_recording`

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `include` | array of `key`, `mouse_button`, `mouse_motion`, `action`, `joypad`, `touch` | all but `touch` | Event kinds to record. |
| `sources` | `all`, `simulated`, `device` | `all` | Only events from the input tools, or only real device events. |
| `max_events` | integer 1 to 100000 | 20000 | End the recording after this many events (`ended_by: "max_events"`). |
| `max_duration_ms` | integer up to 3600000 | 600000 | End it after this long (`ended_by: "max_duration_ms"`). |
| `restart` | boolean | false | Drop a running recording and start again. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

One recording per game: a second start is `invalid_params` unless `restart`; a start during a replay is `invalid_params`. A game that stops ends its recording (it is lost).

### Result

`{"recording": true, "started_frame", "started_tick", "started_ms", "include", "sources", "max_events", "max_duration_ms", "restarted"?}`.

## `stop_recording`

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `save_path` | string | | A `.json` file under `res://` or `user://` to write the recording to. |
| `discard` | boolean | false | Drop the recording. Not with `save_path`. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

The recording is returned inline when it has at most 2000 events. A larger one without `save_path` is written to `res://.godot/mcp_max/input_recordings/` (the newest 20 files are kept) and only `path` is returned. A recording that ended by itself (`max_events`, `max_duration_ms`) waits for `stop_recording`. No recording is `invalid_params`.

### Result

`{"events", "duration_ms", "frames", "physics_ticks", "ended_by", "inline", "recording"?, "path"?, "discarded"?}`.

### Example

Recorded while `simulate_sequence` ran `[{"key": "D", "frames": 30}, {"key": "Space"}, {"wait_frames": 30}]`, then `{"save_path": "user://run.json"}`:

```json
{"events": 4, "duration_ms": 525, "frames": 76, "physics_ticks": 32, "ended_by": "stop", "path": "user://run.json", "inline": true, "recording": {"format": "godot-mcp-max/input-recording", "...": "as above"}}
```

## `replay_recording`

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | A recording file (`.json` under `res://` or `user://`). |
| `recording` | object | | The recording itself. Exactly one of `path` and `recording`. |
| `timing` | `physics_tick`, `frame`, `time` | `physics_tick` | See [What a replay repeats](#what-a-replay-repeats). |
| `speed` | number 0.1 to 10 | 1 | Pace; 2 is twice as fast. |
| `from`, `to` | integer | | Replay only events `from` to `to` (inclusive), timed from the first of them. |
| `checkpoints` | array, up to 200 | | `{"at_ms" or "at_event", "node", "property", "equals"?}`: read a property at a time since the start or after an event, and check it when `equals` is given. |
| `wait` | boolean | true | `false` starts the replay and returns at once. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

Refused (`invalid_params`) while a recording or another replay runs, for a file that is not a recording (wrong `format` or `version`), and for a bad event (the message names it). Everything the replay pressed is released at the end, also after a failure. A game that stops or pauses ends the call with what was replayed: `{"events_replayed", "completed": false, "ended_by", "error", "held": []}`.

### Result

`{"events_replayed", "duration_ms", "frames", "physics_ticks", "completed", "timing", "speed", "checkpoints": [{"index", "at_ms" | "at_event", "node", "property", "value", "equals"?, "passed"?, "frame", "replay_ms", "events_replayed"}], "released", "held", "source"}`. A failed checkpoint does not stop the replay.

### Example

After moving the character back with `move_to`, `{"path": "user://run.json", "checkpoints": [{"at_event": 3, "node": "Player", "property": "jumps", "equals": 2}]}`:

```json
{"events_replayed": 4, "duration_ms": 537, "frames": 78, "physics_ticks": 32, "completed": true, "timing": "physics_tick", "speed": 1, "checkpoints": [{"index": 0, "node": "Player", "property": "jumps", "frame": 304, "replay_ms": 281, "events_replayed": 4, "at_event": 3, "value": 2, "equals": 2, "passed": true}], "released": [], "held": [], "source": "user://run.json"}
```

The character ended at `Vector2(260, 456.48)`, as after the recorded run.

## Tests

`input-keys`, `input-mouse`, `input-sequence` and `input-map` run the fixture game headless: taps seen once by `_process` and `_physics_process`, holds measured in frames and physics ticks, combinations, text typed into a `LineEdit`, action strengths, clicks on buttons by node and position, double, right and wheel clicks, hover, a slider drag, refusals, a moved `Camera2D`, the `viewport` and `disabled` stretch modes and an 800 x 600 viewport, 3D targets and mouse-look, sequence timing to the frame, and no input left pressed after a call the client gave up on, a `stop_scene` during a hold, a script error pause, a client disconnect and the plugin's release. `input-windowed` (in `npm run test:windowed`) repeats clicks, glides and drags in a game window, checks that the real pointer did not move, resizes the window to 900 x 700, uses the `viewport` stretch mode, a 16:9 3D camera and a sequence screenshot. `playtest-recording` (playtest fixture, headless) records what the input tools send in the documented format, filters by kind and source, ends at `max_events`, saves inline and to files and prunes, replays in each timing mode (the `physics_tick` replay reproducing the recorded trail), with `speed`, ranges and checkpoints, refuses bad files and events, and releases everything after a replay interrupted by `stop_scene`.
