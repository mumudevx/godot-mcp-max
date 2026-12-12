# Headless

Runs Godot as a separate headless process, started by the MCP server itself: scenes, GDScript and GUT tests, with no editor needed. All tools are in the `headless` toolset and need Godot 4.5 or newer. The [export tools](Export.md) work the same way.

| Tool | Status | Purpose |
|---|---|---|
| [`get_godot_executable`](#get_godot_executable) | stable | Which Godot the tools run, its version and where its export templates go. |
| [`run_headless_scene`](#run_headless_scene) | stable | Run a scene for some frames or seconds; output, errors and property values. |
| [`run_headless_script`](#run_headless_script) | stable | Run a GDScript body (or a SceneTree script) on the project and get its return value. |
| [`run_gut_tests`](#run_gut_tests) | stable | Run the project's GUT tests; passing, failing and pending tests with lines. |

Examples are real results on Godot 4.7.2 (macOS, standard build) on a small project, "Coin Run": a `Level1` scene with a `Player` (`CharacterBody2D` moving right at `speed` pixels per second) and two coins, a `Score` autoload, and one GUT test script. Paths are shortened to `/Users/you/coin_run`; long output is cut with `...`.

## No editor needed

These tools do not talk to the editor. They work when no editor is open, when the plugin is not enabled, and in CI. The server needs only the project folder (`--project`) and a Godot executable.

When an editor is connected on the same project:

- A run never disturbs it. Runs use `--headless` with a script or an export flag, never `--editor`, so the plugin does not start in the child process and the editor's endpoint file (`.godot/mcp_max/endpoint.json`) is not touched (a test checks its content and modification time). The editor's open scene, connection and undo history stay as they were.
- When a run wrote files into the project (a scene that saves a file, an export into `res://`), the server asks the editor to rescan. The result says so: `"editor": {"connected": true, "rescanned": true}`. With no editor: `{"connected": false, "rescanned": false}`.
- An export run beside an open editor also rewrites some of the editor's caches in `.godot` (`editor/filesystem_cache10`, `editor/project_metadata.cfg`, `uid_cache.bin`), as any command-line export does. The editor kept working in every test.

Nothing is changed in the project to run something: no setting is written, no autoload is added. Scenes and code run under a runner script that ships with the addon (`res://addons/godot_mcp_max/headless/runner.gd`), so the addon folder must be in the project for `run_headless_scene` and code runs (error `addon_missing` otherwise; the plugin does not need to be enabled). Code to run is handed over in a temp file outside the project (removed afterwards) and compiled in memory; nothing is written into the project.

## Finding Godot

In this order; the first that answers `--version` is used:

1. The server's `--godot <path>` option.
2. The environment variables `GODOT_BIN`, then `GODOT`.
3. The connected editor's own executable (it is in the hello handshake).
4. The `executable` field of the editor's endpoint file (an editor that is open but not connected).
5. `godot`, `godot4` or `Godot` on `PATH`.
6. The usual install places: on macOS `/Applications/Godot*.app` and `~/Applications/Godot*.app`, and Steam; on Windows `Program Files\Godot`, WinGet and Scoop links; on Linux `/usr/local/bin/godot`, `/usr/bin/godot`, `~/.local/bin/godot`, Flatpak and Snap.

Paths that lead to the same file (a symlink and its target) are listed once. If `--godot`, `GODOT_BIN` or `GODOT` names something that is not a Godot executable, that is an error (`godot_not_found`, naming the variable), not a silent fall-through to the next place. The result is cached for the server's lifetime; `refresh: true` searches again.

Export templates are looked for where the editor keeps them: `~/Library/Application Support/Godot/export_templates/<version>` on macOS, `%APPDATA%\Godot\export_templates\<version>` on Windows, `$XDG_DATA_HOME/godot/export_templates/<version>` (default `~/.local/share/...`) on Linux, and `<executable folder>/editor_data/export_templates/<version>` for a self-contained Godot (a `._sc_` or `_sc_` file next to the executable). `<version>` is like `4.7.2.stable`, or `4.5.stable.mono` for .NET builds.

## Runs, timeouts and stopping

- Every run has `timeout_ms` (default 60 000 for scenes and code, 300 000 for GUT, 600 000 for exports; at most 600 000). When it is over the process is stopped by its process id (SIGTERM to Godot and the processes it started, SIGKILL after 2 seconds) and the result has `"timed_out": true`. Nothing is stopped by name, so a Godot you run yourself is never touched.
- Cancelling the MCP request stops the run the same way (error `cancelled`).
- When the server stops (its client closes, SIGINT, SIGTERM) it stops all its runs. If the server is killed outright (SIGKILL), it cannot stop anything: scene runs and `code` runs notice that their standard input closed and quit by themselves within a second; a `script` run, a GUT run or an export runs on until it ends by itself.
- Output is kept up to the first 8 000 and the last 24 000 characters of each stream (`truncated: true` when cut); colour codes are removed.
- Errors and warnings Godot prints (`ERROR:`, `SCRIPT ERROR:`, `WARNING:`, with their `at:` line and GDScript backtrace) come back parsed in `errors`, with `file`, `line` and `function` of the script when there is one. Godot 4.7 prints them on stderr.
- Values of `env` are never returned (`***`), and command line arguments that look like secrets (`--password=x`, `--token x`, `API_KEY=x`) are masked in `command`.
- **Exit code alone is not proof.** Godot can exit with 0 when a `-s` script does not compile (it did on macOS; the Linux build of 4.7.2 exited with 1), and an export with a broken preset file can exit with 0 after logging errors. The tools check the artefact (the return value, the JUnit report, the exported file) and say `success`.

Common result fields: `exit_code` (null when stopped by a signal), `signal?`, `timed_out`, `duration_ms`, `command` (the argv), `output {stdout, stderr, truncated}`, `errors`, `warnings` (count), `godot {path, version}`, `editor {connected, rescanned}`, `files_changed?` (files the run wrote into the project, when an editor may be open).

On a fresh checkout (no `.godot` folder) the scene, code and GUT tools import the project first (`--import`) and say `"imported_first": true`.

## get_godot_executable

Input: `refresh?`.

```json
{"path": "/opt/homebrew/bin/godot", "version": "4.7.2-stable", "version_full": "4.7.2.stable.official.ed1daf0bf",
 "version_parts": {"major": 4, "minor": 7, "patch": 2, "status": "stable", "build": "official", "hash": "ed1daf0bf", "dotnet": false},
 "source": "path", "dotnet": false,
 "export_templates": {"installed": false,
   "path": "/Users/you/Library/Application Support/Godot/export_templates/4.7.2.stable",
   "missing_for": ["Linux"]},
 "candidates": [],
 "searched": ["--godot (not given)", "GODOT_BIN (not set)", "GODOT (not set)", "connected editor (none)",
   "endpoint file (none, or no executable in it)", "PATH: godot, godot4, Godot",
   "default location: /Applications/Godot.app/Contents/MacOS/Godot",
   "default location: /Users/you/Library/Application Support/Steam/steamapps/common/Godot Engine/Godot.app/Contents/MacOS/Godot"]}
```

`/opt/homebrew/bin/godot` is a link to `/Applications/Godot.app/Contents/MacOS/Godot`, so the app is not listed again in `candidates`. `missing_for` names the presets whose release templates are missing. With nothing found, error `godot_not_found` lists every place searched; its hint says to pass `--godot` or set `GODOT_BIN`.

## run_headless_scene

Input: `scene?` (`res://` or `uid://`, default the main scene), `frames?` (process frames), `seconds?` (game time: the sum of frame deltas), `fixed_fps?` (passes `--fixed-fps`: every frame advances by exactly 1/fps and does not wait for real time), `capture?` `{properties: [{path, property}], at?: "end" | [frame numbers]}`, `args?` (after `--`, read with `OS.get_cmdline_user_args()`), `env?`, `timeout_ms?`.

Without `frames` or `seconds` the scene runs until it calls `get_tree().quit()` or the timeout is over. The process runs with `--headless --audio-driver Dummy`: no window, no sound. The project's autoloads run as in the game. The scene runs under the runner script as the main loop, so a project's custom main loop class is not used.

One second of game time at a fixed 60 fps, reading the player, the score autoload and a coin at the end:

```json
{"seconds": 1, "fixed_fps": 60,
 "capture": {"properties": [{"path": "Player", "property": "position:x"},
                            {"path": "/root/Score", "property": "total"},
                            {"path": "Coin2", "property": "position"}]}}
```

```json
{"exit_code": 0, "timed_out": false, "duration_ms": 257,
 "command": ["/opt/homebrew/bin/godot", "--headless", "--audio-driver", "Dummy", "--path", "/Users/you/coin_run",
             "--fixed-fps", "60", "-s", "res://addons/godot_mcp_max/headless/runner.gd"],
 "output": {"stdout": "Godot Engine v4.7.2.stable.official.ed1daf0bf - https://godotengine.org\n\ncoin at 40.0\ncoin at 100.0\n",
            "stderr": "", "truncated": false},
 "errors": [], "warnings": 0,
 "godot": {"path": "/opt/homebrew/bin/godot", "version": "4.7.2-stable"},
 "frames_run": 60, "ended": "seconds",
 "captured": {"frames": [],
   "end": {"frame": 60, "values": [
     {"path": "Player", "property": "position:x", "value": 120},
     {"path": "/root/Score", "property": "total", "value": 20},
     {"path": "Coin2", "property": "position", "error": "No node at Coin2."}]}},
 "editor": {"connected": false, "rescanned": false}}
```

Both coins were picked up (the score is 20 and `Coin2` is gone). `ended` is `frames`, `seconds`, `quit` (the scene quit by itself; `exit_code` is what it passed), `timeout` or `error`. Node paths in `capture` are relative to the scene root (`.` is the root) or absolute (`/root/Score`); values use the [value encoding](Values.md). A property that cannot be read gives `error` for that value only.

`capture.at` reads at given frames instead (1 is the first frame). Without a fixed frame rate, frames follow real time, so the same frame number can show different values from run to run; use `fixed_fps` for repeatable numbers.

A scene that never quits, with `timeout_ms: 2000`: `"timed_out": true, "ended": "timeout", "exit_code": null, "signal": "SIGTERM"`, and the output it printed before.

Errors before starting: `not_found` (no such scene), `invalid_params` (a path outside the project), `addon_missing`, `godot_not_found`.

## run_headless_script

Input: exactly one of `code` (a GDScript function body) and `script` (a `res://` script that extends `SceneTree` or `MainLoop`), plus `args?`, `timeout_ms?`, `load_autoloads?` (code only, default true).

In `code`, `tree` is the `SceneTree` and `args` the user arguments; `return` gives the value back, `await` works. The code runs after the autoloads are ready; `load_autoloads: false` takes them out of the tree before they start. The code does not run inside any scene: load and instance what it needs.

```json
{"code": "var level: Node = load(\"res://levels/level_1.tscn\").instantiate()\nvar coins: Array = []\nfor child in level.get_children():\n\tif child.is_in_group(\"coins\"):\n\t\tcoins.append(child.position)\nlevel.free()\nprint(\"coins: \", coins.size())\nreturn coins"}
```

```json
{"exit_code": 0, "timed_out": false, "duration_ms": 256,
 "command": ["/opt/homebrew/bin/godot", "--headless", "--audio-driver", "Dummy", "--path", "/Users/you/coin_run",
             "-s", "res://addons/godot_mcp_max/headless/runner.gd"],
 "output": {"stdout": "Godot Engine v4.7.2.stable.official.ed1daf0bf - https://godotengine.org\n\ncoins: 2\n", "stderr": "", "truncated": false},
 "errors": [], "warnings": 0, "godot": {"path": "/opt/homebrew/bin/godot", "version": "4.7.2-stable"},
 "success": true, "result": ["Vector2(40, 0)", "Vector2(100, 0)"], "result_type": "Array",
 "prints": ["coins: 2"],
 "editor": {"connected": false, "rescanned": false}}
```

`prints` holds the lines printed while the code ran. Code that does not compile, `{"code": "var n: int = \"three\"\nreturn n"}`:

```json
{"exit_code": 1, "success": false, "compile_error": true, "prints": [],
 "errors": [
   {"severity": "error", "message": "Parse Error: Cannot assign a value of type \"String\" as \"int\".", "file": "<code>", "line": 1, "function": "GDScript::reload"},
   {"severity": "error", "message": "Parse Error: Cannot assign a value of type String to variable \"n\" with specified type int.", "file": "<code>", "line": 1, "function": "GDScript::reload"}],
 ...}
```

Lines in `errors` are lines of your code (`file` is `<code>`), for compile errors and for run-time errors alike. A run-time error (calling a method on `null`, ...) gives `success: false`, `result: null` and the error with its line; GDScript continues after such an error, as in the game.

With `script`, Godot runs it with `-s` and the user arguments; the result has `success` and `prints` but no `result`. A script that does not compile makes Godot print the error and exit with **0**; the tool returns `success: false, load_failed: true` with the parsed error. `load_autoloads` with `script` is `invalid_params`.

## run_gut_tests

Runs [GUT](https://github.com/bitwes/Gut) tests: `res://addons/gut` must be in the project (error `gut_not_installed` otherwise, with where to get it). GUT 9.5 needs Godot 4.5, 9.6 Godot 4.6, 9.7 Godot 4.7; the tests here use GUT 9.7.1.

Input: `dir?` or `dirs?` (test folders; default `res://test` and `res://tests` when they exist, or what the config says), `include_subdirs?` (default true), `file?` (one test script), `test?` (only tests whose name contains this), `inner_class?` (only inner classes whose name contains this), `config?` (a `.gutconfig.json`; default `res://.gutconfig.json` when it exists), `junit_path?` (keep GUT's JUnit XML there; default a temp file that is removed), `timeout_ms?`.

The counts come from GUT's JUnit report, not from its exit code alone. A run with one failing test:

```json
{"exit_code": 1, "timed_out": false, "duration_ms": 1121,
 "command": ["/opt/homebrew/bin/godot", "--headless", "--audio-driver", "Dummy", "--path", "/Users/you/coin_run",
             "-s", "res://addons/gut/gut_cmdln.gd", "-gexit", "-gdir=res://test", "-ginclude_subdirs",
             "-gjunit_xml_file=/var/folders/.../godot-mcp-max-run-c4fRaA/junit.xml"],
 "output": {"stdout": "...res://test/unit/test_score.gd\n* test_add\n* test_starts_at_zero\n    [Failed]:  [0] expected to equal [1]:  a new score\n      at line 12\n* test_bonus\n    [Pending]:  bonus coins are not designed yet\n1/3 passed.\n...", "stderr": "", "truncated": false},
 "errors": [], "warnings": 0, "godot": {"path": "/opt/homebrew/bin/godot", "version": "4.7.2-stable"},
 "summary": {"scripts": 1, "tests": 3, "passing": 1, "failing": 1, "pending": 1, "risky": 0, "asserts": 2, "asserts_passing": 1},
 "failures": [{"script": "res://test/unit/test_score.gd", "test": "test_starts_at_zero",
               "message": "[0] expected to equal [1]:  a new score at line 12", "line": 12}],
 "pending": [{"script": "res://test/unit/test_score.gd", "test": "test_bonus", "message": "bonus coins are not designed yet"}],
 "risky": [], "success": false, "junit_path": null,
 "editor": {"connected": false, "rescanned": false}}
```

After the fix, with `{"junit_path": "res://reports/junit.xml"}`: `"exit_code": 0, "success": true, "summary": {"scripts": 1, "tests": 3, "passing": 2, "failing": 0, "pending": 1, "risky": 0, "asserts": 2}, "junit_path": "res://reports/junit.xml"`.

`risky` lists tests without asserts. `failures` and `pending` carry `inner_class` for tests in an inner class. A test script that does not compile is skipped by GUT with a warning; its parse error is in `errors`. GUT writes its temporary files under the project's `user://` folder.

## Errors

| Code | When |
|---|---|
| `godot_not_found` | No Godot executable found, or `--godot` / `GODOT_BIN` / `GODOT` names something that is not one. |
| `addon_missing` | The addon's runner script is not in the project (scene and code runs). |
| `gut_not_installed` | `res://addons/gut` is missing. |
| `not_found` | No such scene, script, test folder or file. |
| `invalid_params` | Bad input: both or neither of `code` and `script`, a path outside the project, ... |
| `cancelled` | The request was cancelled; the run was stopped. |

A run that started always returns a result, also when it failed or timed out: read `success`, `timed_out` and `errors`.
