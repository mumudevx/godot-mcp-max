# Testing

Assertions, scripted playtests, stress tests and reports for the game the editor is running. All five tools are in the `testing` toolset, need Godot 4.5 or newer and a game started from the editor with the game bridge (see [Runtime](Runtime.md#the-game-bridge)); `run_test_scenario` can start the game itself.

| Tool | Status | Purpose |
|---|---|---|
| [`assert_node_state`](#assert_node_state) | stable | Check a node's properties, groups and visibility. |
| [`assert_screen_text`](#assert_screen_text) | stable | Check that a text is (or is not) on screen, without OCR. |
| [`run_test_scenario`](#run_test_scenario) | stable | Run a scripted playtest of up to 500 steps and store the result. |
| [`run_stress_test`](#run_stress_test) | stable | Run the game under random input and spawned instances and measure it against a budget. |
| [`get_test_report`](#get_test_report) | stable | Report the stored runs as JSON, Markdown or JUnit XML. |

The tools build on the [Input](Input.md) tools (keys, clicks, actions, sequences, recordings) and the UI and world tools on the [Runtime](Runtime.md) page (`find_ui_elements`, `click_button_by_text`, `find_nearby_nodes`, `navigate_to`, `move_to`). Examples are real results from a headless Godot 4.7.2 editor running the playtest fixture (`test/fixtures/playtest/`: a menu, a 2D platformer level with coins and a score label, a 3D world with a navigation mesh, a UI scene) as a headless game.

## A worked playtest

The fixture's main scene is a menu with a "Start Game" button. Its level has a player (`CharacterBody2D`, moved with `move_left` / `move_right` in `_physics_process`), a coin worth 10 points 400 pixels to its right, and a HUD label "Score: N". The playtest: start from the menu, click the button by its text, walk to the coin with simulated input, and check the score both in the game state and on screen.

Nothing runs before the call; `run_test_scenario` starts the main scene, runs the steps inside the game and stops the game afterwards (it started it):

```json
{
  "name": "menu to first coin",
  "steps": [
    {"assert_text": "Playtest Fixture"},
    {"click_text": "Start Game"},
    {"wait_for": {"node": "/root/Level/Player", "timeout_ms": 5000}},
    {"wait_frames": 20},
    {"navigate": {"node": "Player", "target": "Coin", "actions": {"left": "move_left", "right": "move_right"}}},
    {"assert_node": {"node": ".", "checks": [{"property": "score", "equals": 10}]}},
    {"assert_text": {"text": "Score: 10", "exact": true}}
  ]
}
```

Result (step results shortened):

```json
{
  "kind": "scenario", "name": "menu to first coin", "passed": true, "completed": true,
  "started_at": "2026-12-11T12:24:37", "duration_ms": 2549, "scene": "res://playtest_fixture/menu.tscn", "started_game": true,
  "steps": [
    {"index": 0, "kind": "assert_text", "at_ms": 0, "frame": 98, "duration_ms": 1, "ok": true, "result": {"passed": true, "text": "Playtest Fixture", "matches": [{"path": "/root/Menu/Title", "type": "Label", "text": "Playtest Fixture", "rect": [40, 30, 400, 30]}], "waited_ms": 1}},
    {"index": 1, "kind": "click_text", "at_ms": 1, "frame": 98, "duration_ms": 19, "ok": true, "result": {"clicked": {"path": "/root/Menu/StartButton", "type": "Button", "text": "Start Game", "position": [160, 125]}, "pressed_emitted": true, "frame": 98, "events_sent": 3, "waited_ms": 0, "target": {"path": "/root/Menu/StartButton", "type": "Button"}}},
    {"index": 2, "kind": "wait_for", "at_ms": 20, "frame": 101, "duration_ms": 16, "ok": true, "result": {"found": true, "waited_ms": 16, "path": "/root/Level/Player"}},
    {"index": 3, "kind": "wait_frames", "at_ms": 36, "frame": 102, "duration_ms": 132, "ok": true, "result": {"frames": 20}},
    {"index": 4, "kind": "navigate", "at_ms": 168, "frame": 122, "duration_ms": 1276, "ok": true, "result": {"node": "/root/Level/Player", "arrived": true, "ended_by": "arrived", "method": "direct_input", "target": [600, 556], "distance_left": 15, "position": [585, 555.993], "released": ["action move_right"], "held": [], "horizontal_only": true, "...": "..."}},
    {"index": 5, "kind": "assert_node", "at_ms": 1444, "frame": 307, "duration_ms": 1, "ok": true, "result": {"passed": true, "node": "/root/Level", "found": true, "checks": [{"property": "score", "expected": {"equals": 10}, "actual": 10, "passed": true}], "waited_ms": 0}},
    {"index": 6, "kind": "assert_text", "at_ms": 1445, "frame": 307, "duration_ms": 1, "ok": true, "result": {"passed": true, "text": "Score: 10", "matches": [{"path": "/root/Level/HUD/ScoreLabel", "type": "Label", "text": "Score: 10", "rect": [20, 20, 200, 30]}], "waited_ms": 1}}
  ],
  "errors": [], "screenshots": [], "released_at_end": [], "stopped_game": true, "id": 1
}
```

The same playtest with a wrong expectation (`"equals": 20` in step 5) fails at that step, and the run ends there (`stop_on_failure` defaults to true):

```json
{
  "name": "menu to first coin (wrong score)", "passed": false, "completed": false,
  "steps": ["... steps 0 to 4 ok ...",
    {"index": 5, "kind": "assert_node", "at_ms": 1455, "frame": 307, "duration_ms": 1, "ok": false,
     "failure": {"code": "assertion_failed", "message": "/root/Level.score: expected equals 20, got 10"},
     "result": {"passed": false, "node": "/root/Level", "found": true, "checks": [{"property": "score", "expected": {"equals": 20}, "actual": 10, "passed": false}], "waited_ms": 1}}
  ],
  "failed_step": 5, "failure": {"code": "assertion_failed", "message": "/root/Level.score: expected equals 20, got 10"},
  "errors": [], "started_game": true, "stopped_game": true, "id": 2
}
```

Then `get_test_report` with `{"format": "markdown"}`:

```markdown
# Test report

2 runs: 1 passed, 1 failed (2 scenarios, 0 stress tests).

## PASS Scenario: menu to first coin

Run 1 at 2026-12-11T12:24:37, 2549 ms.

| Step | Kind | Result | ms | Detail |
| --- | --- | --- | --- | --- |
| 0 | assert_text | ok | 1 |  |
| 1 | click_text | ok | 19 |  |
| 2 | wait_for | ok | 16 |  |
| 3 | wait_frames | ok | 132 |  |
| 4 | navigate | ok | 1276 |  |
| 5 | assert_node | ok | 1 |  |
| 6 | assert_text | ok | 1 |  |

## FAIL Scenario: menu to first coin (wrong score)

Run 2 at 2026-12-11T12:24:39, 2552 ms.

Failure at step 5: /root/Level.score: expected equals 20, got 10

| Step | Kind | Result | ms | Detail |
| --- | --- | --- | --- | --- |
| 0 | assert_text | ok | 1 |  |
| 1 | click_text | ok | 19 |  |
| 2 | wait_for | ok | 20 |  |
| 3 | wait_frames | ok | 132 |  |
| 4 | navigate | ok | 1282 |  |
| 5 | assert_node | FAILED | 1 | /root/Level.score: expected equals 20, got 10 |
```

and with `{"format": "junit"}`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<testsuites name="godot-mcp-max" tests="13" failures="1" errors="0" time="5.101">
  <testsuite name="scenario: menu to first coin" tests="7" failures="0" errors="0" time="2.549" timestamp="2026-12-11T12:24:37">
    <testcase classname="scenario: menu to first coin" name="step 0: assert_text" time="0.001"/>
    <testcase classname="scenario: menu to first coin" name="step 1: click_text" time="0.019"/>
    <testcase classname="scenario: menu to first coin" name="step 2: wait_for" time="0.016"/>
    <testcase classname="scenario: menu to first coin" name="step 3: wait_frames" time="0.132"/>
    <testcase classname="scenario: menu to first coin" name="step 4: navigate" time="1.276"/>
    <testcase classname="scenario: menu to first coin" name="step 5: assert_node" time="0.001"/>
    <testcase classname="scenario: menu to first coin" name="step 6: assert_text" time="0.001"/>
  </testsuite>
  <testsuite name="scenario: menu to first coin (wrong score)" tests="6" failures="1" errors="0" time="2.552" timestamp="2026-12-11T12:24:39">
    <testcase classname="scenario: menu to first coin (wrong score)" name="step 0: assert_text" time="0.001"/>
    <testcase classname="scenario: menu to first coin (wrong score)" name="step 1: click_text" time="0.019"/>
    <testcase classname="scenario: menu to first coin (wrong score)" name="step 2: wait_for" time="0.020"/>
    <testcase classname="scenario: menu to first coin (wrong score)" name="step 3: wait_frames" time="0.132"/>
    <testcase classname="scenario: menu to first coin (wrong score)" name="step 4: navigate" time="1.282"/>
    <testcase classname="scenario: menu to first coin (wrong score)" name="step 5: assert_node" time="0.001">
      <failure type="assertion_failed" message="/root/Level.score: expected equals 20, got 10">{&quot;code&quot;:&quot;assertion_failed&quot;,&quot;message&quot;:&quot;/root/Level.score: expected equals 20, got 10&quot;}</failure>
    </testcase>
  </testsuite>
</testsuites>
```

The same playtest in a windowed game can end with `{"screenshot": "at the coin"}`; the screenshot comes back as an image in the tool result, and a failed step saves one too (`screenshot_on_failure`, on by default in a windowed game). This is the M5 acceptance test (`m5-acceptance.test.ts`, headless, and `windowed/m5-acceptance.test.ts` in `npm run test:windowed`).

Tips for writing playtests:

- **Prefer what a player does.** `click_text` and `navigate` go through simulated input, so a button that is covered, disabled or off screen, or a wall in the way, fails the playtest as it would block a player. `set`, `call` and `move_to` teleporting are set-up shortcuts; use them to reach a state, not to test the way there.
- **Wait for state, not time.** `wait_for` (a node, a property value) and `wait_ms` on assertions retry every frame; a fixed `wait_ms` step is only right for timing that is itself under test.
- **Name the movement actions for a platformer.** Without `actions`, `navigate` guesses from the input map; a platformer that also binds `move_up` / `move_down` should pass only left and right, or the vertical distance counts.
- **Headless runs differ.** A headless game runs unthrottled (about 140 frames per second here against 60 physics ticks), draws nothing (screenshot steps are skipped) and has a 64 x 64 window, so viewport sizes follow the project's stretch settings.

## Assertions

A failed assertion is a normal result with `passed: false`, the expected and actual values and the reason; it is not a tool error. The tool errors are reserved for calls that could not be made: malformed checks (`invalid_params`), no game (`game_not_running`), a game stopped in the debugger (`game_paused`).

## `assert_node_state`

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `node` | string | | The node, absolute (`/root/Level/Player`) or relative to the current scene (`Player`, `.`). |
| `checks` | array, up to 100 | | Property checks; all must pass. |
| `in_group` | string | | The node must be in this group. |
| `visible` | boolean | | The node must be visible in the tree (`true`) or hidden (`false`). |
| `wait_ms` | integer 0 to 60000 | 0 | Check again every frame until all pass or the time is up. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

At least one of `checks`, `in_group` and `visible` is required. A check is `{"property", one operator}`:

| Operator | Passes when |
|---|---|
| `equals`, `not_equals` | The value equals (does not equal) the expected one. The expected value is parsed for the property's type (`"Vector2(1, 2)"`, `[1, 2]`, `{"x": 1, "y": 2}`, see [Values](Values.md)); floats and float vectors compare approximately. |
| `greater`, `less` | A number is greater (less) than the bound. |
| `between: [low, high]` | A number is within the bounds (inclusive). |
| `approx: {"value", "tolerance"}` | A number, vector or colour is within `tolerance` of `value` (by distance); `difference` reports it. |
| `matches` | The value as text matches a regular expression. |
| `exists` | `true`: the property (or, without `property`, the node) exists; `false`: it does not. |

`property` is a property path as in the other tools (`"position:x"`, `"hp"`, `"material:albedo_color"`). A missing node fails every check except `exists: false`, with `reason: "the node ... does not exist"`.

### Result

`{"passed", "node", "found", "checks": [{"property", "expected", "actual", "passed", "reason"?, "difference"?}], "waited_ms"}`. `in_group` and `visible` appear as checks named `(in_group)` and `(visible)`.

### Example

```json
{"node": "Player", "checks": [{"property": "jumps", "equals": 2}, {"property": "position:x", "between": [150, 250]}]}
```

```json
{"passed": false, "node": "/root/Level/Player", "found": true, "checks": [
  {"property": "jumps", "expected": {"equals": 2}, "actual": 1, "passed": false},
  {"property": "position:x", "expected": {"between": [150, 250]}, "actual": 200, "passed": true}
], "waited_ms": 1}
```

## `assert_screen_text`

Checks that a text is on screen by walking the game's UI like [`find_ui_elements`](Runtime.md#find_ui_elements): only text that is on screen counts (inside the viewport, visible, not clipped). Text covered by another control still counts and carries `covered_by`. Text drawn by scripts in `_draw` or inside textures is not found; `searched` and `not_searched` in every result say what is looked at.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `text` | string | | The text (case-insensitive substring). |
| `exact` | boolean | false | The whole text of an element, case-sensitive. |
| `regex` | boolean | false | `text` is a regular expression. An invalid one is `invalid_params`. |
| `absent` | boolean | false | Pass when the text is not shown. |
| `region` | `[x, y, width, height]` | | Only text overlapping this viewport rectangle. |
| `wait_ms` | integer 0 to 60000 | 0 | Check again every frame. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"passed", "text", "matches": [{"path", "type", "text", "rect", "item"?, "covered_by"?, "placeholder"?, "kind"?}], "waited_ms", "searched", "not_searched", "visible_texts"? (on failure, up to 50), "message"?, "absent"?, "region"?}`.

### Example

`{"text": "Game Over"}` in the level:

```json
{"passed": false, "text": "Game Over", "matches": [], "waited_ms": 1,
 "searched": ["Label", "RichTextLabel", "Button and every BaseButton with text", "OptionButton (selected item)", "LineEdit", "TextEdit", "SpinBox", "ProgressBar (percentage)", "ItemList items", "Tree items", "TabBar and TabContainer tabs", "PopupMenu items (no rectangles)", "Label3D"],
 "not_searched": "Text drawn by scripts (draw_string in _draw), text inside textures or images, tooltips that are not shown, and Label3D nodes in a SubViewport are not found.",
 "visible_texts": [{"path": "/root/Level/HUD/ScoreLabel", "text": "Score: 0"}], "message": "\"Game Over\" is not shown on screen."}
```

## `run_test_scenario`

Runs a playtest: up to 500 steps inside the game, one after the other, and stores the result for `get_test_report`.

### Steps

Every [`simulate_sequence`](Input.md#simulate_sequence) step (`key`, `action`, `click`, `move`, `wait_ms`, `wait_frames`, `wait_for`), plus:

| Step | Meaning |
|---|---|
| `{"assert_node": {"node", "checks"?, "in_group"?, "visible"?, "wait_ms"?}}` | As `assert_node_state`; not passing fails the step with `assertion_failed`. |
| `{"assert_text": "text" \| {"text", "exact"?, "regex"?, "absent"?, "region"?, "wait_ms"?}}` | As `assert_screen_text`. |
| `{"click_text": "text" \| {"text", "exact"?, "type"?, "index"?, "wait_ms"?}}` | As [`click_button_by_text`](Runtime.md#click_button_by_text); a refusal fails the step with its code. |
| `{"navigate": {"node", "target", "method"?, "actions"?, "arrive_distance"?, "timeout_ms"?, "stuck_ms"?}}` | As [`navigate_to`](Runtime.md#navigate_to); not arriving fails the step. |
| `{"set": {"node", "property", "value"}}` | Set a property (a set-up shortcut). |
| `{"call": {"node", "method", "args"?}}` | Call a method; its return value is in the step result. |
| `{"screenshot": "label"}` | Save the frame (`true` works too). Skipped in a headless game (`skipped` says why), so the same playtest runs headless and windowed. |
| `{"speed": n}` | Set `Engine.time_scale` (0 to 100); restored at the end. |

Every step is checked before the first one runs (`"Step 3: ..."`, `data.step`); node paths and targets are resolved when their step runs.

### The game

- `scene` starts that scene first (restarting a running game).
- Without `scene`, the running game is used; when none runs, the project's main scene is started.
- `stop_game_after` (default: `true` when the tool started the game) stops it at the end.
- Errors the game logs during a step (script errors, `push_error`) fail that step with code `script_error` and are listed in `errors` with file and line. A script error that stops the game in the debugger is continued so the run can finish, as the editor's Continue button would. The bridge's own messages are not counted.
- A game that exits or stops answering ends the run with the steps done so far: `completed: false`, `ended_by: "game_exited"` (or `"game_paused"`, `"timeout"`).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `name` | string | | Name of the playtest, for the report. |
| `scene` | string | | Start this scene first (`res://` path). |
| `steps` | array, 1 to 500 | | The steps. |
| `stop_on_failure` | boolean | true | End at the first failed step; `false` runs every step and reports all failures. |
| `timeout_ms` | integer 1000 to 900000 | 120000 | Give up after this long. |
| `stop_game_after` | boolean | started | Stop the game at the end. |
| `screenshot_on_failure` | boolean | windowed | Save the frame of a failed step (`steps[i].screenshot`). |
| `instance` | integer 0 to 63 | 0 | Which running game. |

Everything the steps pressed is released at the end (`released_at_end`), also after a failure.

### Result

`{"name", "passed", "completed", "steps": [{"index", "kind", "ok", "duration_ms", "at_ms", "frame", "result" | "failure": {"code", "message", "data"?}, "screenshot"?}], "failed_step"?, "failure"?, "duration_ms", "errors": [{"message", "file", "line", "function"}], "screenshots": [{"label", "path", "width", "height", "frame"}], "released_at_end", "scene", "started_game", "stopped_game", "ended_by"?, "id"}`, plus the screenshots as images (up to 8). Screenshots are PNG files in `.godot/mcp_max/captures/scenarios/`.

A script error during a step, from the scenario tests (`{"call": {"node": ".", "method": "explode"}}`, a method that reads past the end of an array):

```json
{"index": 0, "kind": "call", "ok": false, "failure": {"code": "script_error", "message": "The game logged 1 error during this step: Out of bounds get index '3' (on base: 'Array')", "data": {"errors": [{"message": "Out of bounds get index '3' (on base: 'Array')", "file": "res://playtest_fixture/level.gd", "line": 28, "function": "explode"}]}}}
```

(Each error also carries `seq`, its position in the game's log.)

## `run_stress_test`

Runs the game under load for `duration_ms` and measures it.

- **Random input.** `actions: {"names"?, "keys"?, "rate"?, "hold_ms"?}` presses actions (default: the game's own input map actions, `ui_*` excluded) and keys at `rate` presses per second (default 10), each held `hold_ms` (default 100), chosen by a seeded generator. `seed` is reported; the same seed gives the same input sequence, so a run is as reproducible as the game itself is.
- **Spawning.** `spawn: {"scene", "count", "parent"?, "area"?, "over_ms"?}` instances a scene `count` times under `parent` (default the current scene), at random spots in `area` (`[x, y, w, h]` in 2D, `[x, y, z, w, h, d]` in 3D), spread over `over_ms` (default all at once). The instances are removed at the end unless `keep_spawned`.
- **Measured** every `sample_interval_frames` frames from the `Performance` monitors and frame times: frame time percentiles, physics process time, static memory, objects, nodes, orphan nodes and draw calls. The measuring costs microseconds per frame. A headless game draws nothing (draw calls 0) and runs unthrottled, so its fps is not a windowed game's.
- **Budget.** `{"fps_min"?, "frame_ms_p95"?, "memory_mb"?, "nodes_max"?, "orphans_max"?}`; a violation fails the run with a message per limit, as do errors the game logs during the run.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `name` | string | `"stress test"` | Name for the report. |
| `duration_ms` | integer 100 to 300000 | 5000 | How long. |
| `actions` | object | | Random input, see above. |
| `spawn` | object | | Instances, see above. A scene that does not exist is `not_found`. |
| `seed` | integer | random | Seed of the random input. |
| `sample_interval_frames` | integer 1 to 600 | 10 | Read the monitors every n frames. |
| `budget` | object | | Limits that fail the run. An unknown limit is `invalid_params`. |
| `keep_spawned` | boolean | false | Leave the instances in the game. |
| `instance` | integer 0 to 63 | 0 | Which running game. |

### Result

`{"passed", "completed", "duration_ms", "frames", "fps": {"avg", "min", "p5"}, "frame_ms": {"avg", "p50", "p95", "p99", "max"}, "physics_ms": {"avg", "max"}, "memory": {"start", "end", "peak", "unit": "MB"}, "nodes", "objects", "orphans": {"start", "end", "peak"}, "draw_calls": {"avg", "max"}, "samples", "seed", "spawned", "spawned_removed", "inputs", "headless", "errors", "budget": {"passed", "violations": [{"budget", "limit", "actual", "message"}], "limits"}, "name", "id"}`.

### Example

```json
{"name": "crates", "duration_ms": 2000, "seed": 7, "actions": {"names": ["move_left", "move_right", "jump"], "rate": 10},
 "spawn": {"scene": "res://playtest_fixture/crate.tscn", "count": 100, "area": [100, 100, 900, 300]},
 "budget": {"fps_min": 30, "nodes_max": 1000, "orphans_max": 0}}
```

```json
{"duration_ms": 2002, "frames": 290, "fps": {"avg": 144.86, "min": 80.35, "p5": 108.48},
 "frame_ms": {"avg": 6.903, "p50": 6.984, "p95": 9.218, "p99": 10.852, "max": 12.446}, "physics_ms": {"avg": 2.224, "max": 2.718},
 "memory": {"start": 47.55, "end": 49.54, "peak": 49.54, "unit": "MB"}, "nodes": {"start": 27, "end": 327, "peak": 327},
 "objects": {"start": 1647, "end": 2154, "peak": 2154}, "orphans": {"start": 0, "end": 0, "peak": 0}, "draw_calls": {"avg": 0, "max": 0},
 "samples": 31, "seed": 7, "spawned": 100, "spawned_removed": 100, "inputs": 21, "headless": true, "errors": [],
 "budget": {"passed": true, "violations": [], "limits": {"fps_min": 30, "nodes_max": 1000, "orphans_max": 0}},
 "completed": true, "kind": "stress", "name": "crates", "started_at": "2026-12-11T12:24:02", "passed": true, "id": 1}
```

(`nodes` counts the 100 crates with their children; `end` is read before they are removed.)

## `get_test_report`

Reports the runs of `run_test_scenario` and `run_stress_test` in this editor session. The editor plugin keeps them (the newest 500), so they survive game restarts, not an editor restart.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `format` | `json`, `markdown`, `junit` | `json` | `json` returns the runs as data; `markdown` and `junit` return text in `report`. |
| `save_path` | string | | Write the report to a file under `res://` or `user://`: `.json` for json, `.md`, `.markdown` or `.txt` for markdown, `.xml` for junit. |
| `last` | integer 0 to 500 | | Only the newest n runs. |
| `clear` | boolean | false | Empty the store after reporting. |

### Result

`{"format", "totals": {"runs", "passed", "failed", "scenarios", "stress_tests", "steps", "failed_steps"}, "generated_at", "runs"? (json), "report"? (markdown, junit), "path"?, "cleared"?}`.

**JUnit XML.** One `testsuite` per run (`scenario: <name>`, `stress: <name>`), one `testcase` per step; a stress test has one `budget` testcase. A failed step is a `failure` with the code as `type` and the message (a failed stress test: type `budget` with the violations); game errors appear in `system-err`. A scenario that failed outside any step (a game that exited, errors between steps) gets one testcase `scenario` for the whole run. The output is escaped for XML and parsed by the tests as XML. CI tools that read JUnit (GitHub Actions reporters, GitLab, Jenkins) can show it directly.

## Tests

`playtest-testing` (playtest fixture, headless) checks every assertion operator, missing nodes, `wait_ms`, malformed checks, a passing scenario in a running game with every step kind, a failing assertion with `stop_on_failure` on and off, a script error that stops the game in the debugger (the run continues it and reports the error), a scenario that starts the main scene itself and one with `scene`, a game stopped during a scenario, a stress test with spawned instances, seeded input and budgets, and the three report formats (the JUnit output parsed as XML), files and `clear`. `m5-acceptance` runs the worked playtest above headless, and windowed with screenshots in `npm run test:windowed`.
