# M8 spec: headless runs and export

Eight new tools in two new toolsets: `headless` (4) and `export` (4). Unlike every earlier tool, these start their own Godot process from the Node server. They must work **with no editor connected** (CI, a closed editor) and also beside a running editor on the same project. Conventions as in the existing code and earlier specs.

## 0. First: small things left from M7b

1. `get_project_statistics`: `node_types` is cut to `top` without saying so. Add `node_types_total` (the number of distinct types) or keep the full map; document it.
2. `project_index.roots()` reads `export_presets.cfg`. The export tools share that parser; there is one reader of the file.

## 1. Things to find out first

Write the answers in the report.

1. **The executable.** How the server finds Godot when no editor is connected: `--godot` argument, `GODOT_BIN` / `GODOT` environment variables, the connected editor's `OS.get_executable_path()`, the endpoint file (add the executable path and version to it), `PATH`, the usual install places per platform. Order, and what the result reports (path, version, how it was found, .NET or not, whether export templates for that version are installed and where they are looked for).
2. **A second process beside the editor.** What a headless run does to a project the editor has open: `.godot` cache writes, import races, `uid` cache, `editor_layout`/settings files, the `endpoint.json` of our plugin (a headless *editor-mode* run would load the plugin and overwrite it: prevent that). Which command lines are safe (`--headless --path <p> <scene>`, `-s <script>`, `--import`, `--export-*`), and whether `--export-*` needs the import step first on a fresh checkout.
3. **Process control.** Timeout and stop by pid including children, exit code and signal, stdout and stderr captured apart, output size cap with head and tail kept, a run that never quits (a scene with no `quit()`): `--quit-after <frames>` against a wall-clock timeout. No process may outlive the server: stop them on server exit.
4. **Engine errors in the output.** How `ERROR:`, `SCRIPT ERROR:`, `WARNING:` blocks and GDScript parse errors look on stdout/stderr in 4.5 to 4.7, and parsing them into `{severity, message, file?, line?, function?}` (reuse the editor log parser if one fits).
5. **Getting a result out of a script.** `run_headless_script` needs a return value: a marker line protocol on stdout (a unique token per run so game prints cannot forge it), or a result file. Decide; values use the existing value encoding.
6. **GUT.** Versions that run on Godot 4.5 to 4.7, its command line (`-s addons/gut/gut_cmdln.gd`, `-gdir`, `-gtest`, `-gunit_test_name`, `-gjunit_xml_file`, `-gexit`, config file `.gutconfig.json`), exit codes, and the JUnit XML it writes. The existing `testing` toolset already reads a JUnit report format: reuse the reader if it fits.
7. **Export.** `export_presets.cfg` and `.godot/export_credentials.cfg` layout; `--export-release`, `--export-debug`, `--export-pack`, `--export-patch` and `--patches` (4.4+); which of them need export templates; where templates live per platform and how to tell they are missing *before* starting a long run; how export errors look in the output; what the exit code means (it is 0 on some failures: check the output file as well).

## 2. Headless tools

Every run result has the same base: `{"exit_code", "signal"?, "timed_out", "duration_ms", "command": [<argv, secrets removed>], "output": {"stdout", "stderr", "truncated"}, "errors": [{severity, message, file?, line?}], "warnings": n, "godot": {"path", "version"}}`. `timeout_ms` default 60000, at most 600000. A timed-out run is stopped by pid and reported as a result with `timed_out: true`, not as a tool error.

### `get_godot_executable`
Input: none (`refresh?` to search again).
Result: `{"path", "version", "version_parts", "source": "argument" | "environment" | "editor" | "endpoint" | "path" | "default_location", "dotnet", "export_templates": {"installed", "path", "missing_for"?: [...]}, "candidates": [<other executables found>]}`. Error `godot_not_found` with the places searched and how to set it.

### `run_headless_scene`
Input: `scene?` (default the main scene), `frames?` (quit after n frames) or `seconds?`, `timeout_ms?`, `args?` (user arguments after `--`), `fixed_fps?`, `capture?`: `{"properties": [{"path", "property"}], "at": "end" | [frames]}` (read through a small helper autoload passed on the command line, not by changing the project), `env?`.
Result: base plus `{"frames_run"?, "captured"?}`. Always `--headless` with the dummy audio driver: no window, no sound.

### `run_headless_script`
Input: `code` (GDScript source of a function body, as `execute_editor_script` takes it) or `script` (a res:// path of a `SceneTree`/`MainLoop` script), `args?`, `timeout_ms?`, `load_autoloads?` (default true).
Result: base plus `{"result"?: <the returned value, encoded>, "prints": [...]}`. A compile error is a result with `errors` filled and `exit_code` non-zero, carrying line numbers mapped back to the given `code`. Temp scripts are written outside the project (or under `.godot/mcp_max/tmp` if the engine needs them inside) and removed.

### `run_gut_tests`
Input: `dir?` / `dirs?`, `file?`, `test?` (one test name), `inner_class?`, `include_subdirs?` (default true), `config?` (a `.gutconfig.json` path), `timeout_ms?` (default 300000), `junit_path?`.
Result: base plus `{"summary": {"scripts", "tests", "passing", "failing", "pending", "risky"?, "asserts"}, "failures": [{"script", "test", "message", "line"?}], "pending": [...], "junit_path"}`. Error `gut_not_installed` when `res://addons/gut` is missing, with the install hint.
GUT is not vendored in the repo. Tests fetch a pinned release into a git-ignored cache (`npm run fetch:gut`, checksum checked) and skip with a clear message when it is absent.

## 3. Export tools

### `list_export_presets`
Input: none.
Result: `{"presets": [{"index", "name", "platform", "runnable", "export_path", "export_filter", "include_filter", "exclude_filter", "custom_features", "dedicated_server", "templates_installed", "problems": [...]}], "total", "file_exists"}`. Read from the file: works with no editor and no Godot process.

### `get_export_info`
Input: `preset?` (name or index).
Result: `{"godot", "templates": {"installed", "path", "version_needed"}, "presets": n, "preset"?: {<all options of one preset, credentials masked>, "files": {"count", "bytes", "by_type"}?, "ready": bool, "blockers": [<missing templates, empty export_path, missing keystore, unknown platform, ...>]}}`. Values from `.godot/export_credentials.cfg` are never returned: only `"set": true|false`.

### `export_project`
Input: `preset` (name or index), `path?` (default the preset's `export_path`), `mode`: `"release"` (default) | `"debug"` | `"pack"` (a `.pck`/`.zip` only), `timeout_ms?` (default 600000), `overwrite?` (default false: refuse when the output exists).
Result: base plus `{"preset", "mode", "output": {"path", "exists", "size_bytes", "files": [<everything written beside it>]}, "success"}`. `success` needs exit code 0, the output file present and newer than the start of the run, and no export error in the output. Refused before starting, with `templates_missing` and where to get them, when the mode needs templates that are not installed.

### `export_patch_pck`
Input: `preset`, `path`, `base_packs`: [<earlier .pck files the patch is made against>], `timeout_ms?`, `overwrite?`.
Result: as `export_project`, plus `{"base_packs", "files_in_patch"?}`. Error `unsupported_version` below Godot 4.4.

## 4. Rules for these tools

- The project is the server's `--project`. Runs never use `--editor`, never load our plugin's server side, and never write `endpoint.json`.
- Nothing is started when the executable cannot be found; the error names how to set it.
- Arguments are passed as an argv list, never through a shell.
- `env` values and credential-looking arguments are masked in `command` and in errors.
- With an editor connected, after an export or a run that wrote files into the project, ask the editor to rescan (`EditorFileSystem.scan`) and say so in the result.
- Every process is stopped on timeout, on tool cancel, and on server exit, by pid.

## 5. Tests

- Unit: executable search order (with a fake filesystem/env), output cap, engine-output parser on recorded 4.7 samples, preset file reader (several presets, quoting, missing file), credential masking.
- Integration, with no editor: each headless tool on the fixture project (a scene that quits, a scene that never quits → `timed_out`, a script that returns a value, a script with a compile error, a script that errors at run time, captured properties); with an editor connected: the same run leaves `endpoint.json`, the editor connection and the open scene untouched.
- GUT: passing, failing and pending tests, one test by name, missing addon.
- Export: `pack` mode and `export_patch_pck` really run (no templates needed; verify the pack by running the project from it headless), `release` without templates is refused with `templates_missing`, `overwrite` refusal, a preset with a bad path, the credentials mask. If templates are found on the machine, a gated test exports a real binary.
- Test helpers: processes the server starts are found by the M7b sweep (they run in the test's temp project); a test proves that a run stopped by timeout leaves no process, and that killing the server stops its runs.
- e2e: one run through the stdio server with no editor at all.
- Tests stay headless and silent; isolated `HOME` as everywhere.

## 6. Docs

`docs/wiki/Headless.md`, `docs/wiki/Export.md` (with a CI example: import, run tests, export a pack), `Home.md`, `README.md` (toolset table, the no-editor mode), `docs/TOOLS.md` (8 tools `stable`; the six deferred ones stay `deferred` with their reason).
