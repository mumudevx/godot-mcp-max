# Export

Reads export presets and exports the project by running Godot headless (`--export-release`, `--export-debug`, `--export-pack`, `--export-patch`), with no editor needed. All tools are in the `export` toolset and need Godot 4.5 or newer (`export_patch_pck`: 4.4 or newer). How Godot is found, timeouts, stopping and the common result fields are described in [Headless](Headless.md).

| Tool | Status | Purpose |
|---|---|---|
| [`list_export_presets`](#list_export_presets) | stable | Every preset in `export_presets.cfg`, with what keeps it from exporting. |
| [`get_export_info`](#get_export_info) | stable | Godot, templates and one preset in detail; credentials masked. |
| [`export_project`](#export_project) | stable | A release or debug build, or a pack (`.pck` / `.zip`) of the game data. |
| [`export_patch_pck`](#export_patch_pck) | stable | A `.pck` with only what changed since earlier packs. |

Examples are real results on Godot 4.7.2 (macOS) on the "Coin Run" project of [Headless](Headless.md), with one preset, `Linux`, and no export templates installed. Paths are shortened to `/Users/you/coin_run`.

## Presets, templates and credentials

- **One reader.** The server reads `export_presets.cfg` itself (no editor needed). The [analysis tools](Analysis.md) use the same reader for the files presets list. The file is never written: create and edit presets in the editor (Project > Export).
- **Credentials are never returned.** The editor keeps keystore passwords, the script encryption key and similar values out of `export_presets.cfg`, in `.godot/export_credentials.cfg`. Every key from that file, and every option whose name looks like a credential (`*password*`, `*_user`, `keystore/*`, `*key*`, `*token*`, ...), is shown as `{"set": true}` or `{"set": false}`, never with its value.
- **Templates.** Release and debug exports need the export templates of exactly this Godot version (`4.7.2.stable`), in the folder [get_godot_executable](Headless.md#get_godot_executable) reports. Pack, zip and patch exports need none, for any platform. Template file names per platform, as Godot 4.7 looks for them: Linux `linux_<mode>.<arch>`, Windows `windows_<mode>_<arch>.exe`, macOS `macos.zip`, Web `web_[dlink_][nothreads_]<mode>.zip`, Android `android_<mode>.apk` (or `android_source.zip` with a Gradle build), iOS `ios.zip`. A custom template set in the preset replaces these.
- **Check the artefact.** Godot's exit code is not enough: `success` is true only when Godot exited with 0, the output file exists and was written by this run, and the output has no export error.
- **Fresh checkouts.** An export on a project that was never opened (no `.godot` folder) imports it first by itself; no separate import step is needed.
- **Exports into the project.** Godot creates `.uid` files for scripts that lack one when it exports. An open editor is asked to rescan when the output is inside the project. The output's folder is created when missing (Godot does not do that itself).

## list_export_presets

No input.

```json
{"presets": [
   {"index": 0, "name": "Linux", "platform": "Linux", "runnable": true,
    "export_path": "build/linux/coin_run.x86_64", "export_filter": "all_resources",
    "include_filter": "", "exclude_filter": "test/*, addons/gut/*",
    "custom_features": "", "dedicated_server": false, "templates_installed": false,
    "problems": [
      "Export templates for release are missing: /Users/you/Library/Application Support/Godot/export_templates/4.7.2.stable/linux_release.x86_64.",
      "Export templates for debug are missing: /Users/you/Library/Application Support/Godot/export_templates/4.7.2.stable/linux_debug.x86_64."]}],
 "total": 1, "file_exists": true}
```

`problems` also names an empty export path or one with the wrong extension for the platform, a custom template or Android release keystore that is missing, and a platform whose template names are not known to the server (templates are not checked then). With no `export_presets.cfg`: `{"presets": [], "total": 0, "file_exists": false}`. `templates_installed` is null when no Godot executable is found; the presets are still listed.

## get_export_info

Input: `preset?` (name or index). Without it: Godot, the templates and the number of presets.

```json
{"preset": "Linux"}
```

```json
{"godot": {"path": "/opt/homebrew/bin/godot", "version": "4.7.2-stable", "dotnet": false},
 "templates": {"installed": false,
   "path": "/Users/you/Library/Application Support/Godot/export_templates/4.7.2.stable",
   "version_needed": "4.7.2.stable"},
 "presets": 1, "file_exists": true,
 "preset": {"index": 0, "name": "Linux", "platform": "Linux",
   "values": {"name": "Linux", "platform": "Linux", "runnable": true, "advanced_options": false, "dedicated_server": false,
              "custom_features": "", "export_filter": "all_resources", "include_filter": "",
              "exclude_filter": "test/*, addons/gut/*", "export_path": "build/linux/coin_run.x86_64", "patches": [],
              "encryption_include_filters": "", "encryption_exclude_filters": "", "seed": 0,
              "encrypt_pck": false, "encrypt_directory": false, "script_export_mode": 2},
   "options": {"custom_template/debug": "", "custom_template/release": "", "debug/export_console_wrapper": 1,
               "binary_format/embed_pck": false, "texture_format/s3tc_bptc": true, "texture_format/etc2_astc": false,
               "binary_format/architecture": "x86_64"},
   "files": {"count": 121, "bytes": 2382397,
             "by_type": {"gd": {"count": 120, "bytes": 2382012}, "tscn": {"count": 1, "bytes": 385}},
             "approximate": true,
             "note": "Source files by extension; the export holds imported data instead of sources, so sizes differ."},
   "ready": false,
   "blockers": ["Export templates for release are missing: /Users/you/Library/Application Support/Godot/export_templates/4.7.2.stable/linux_release.x86_64."]}}
```

`files` is an estimate from the source files, applying the preset's export filter and its include and exclude filters as Godot does (case-insensitive, `*` also matches `/`). Most of the 120 scripts here are the addon's; see [Runtime](Runtime.md#keeping-the-addon-out-of-an-export) to keep it out. An Android preset with a release keystore shows `"keystore/release": {"set": true}, "keystore/release_password": {"set": true}` and never the values.

Error `not_found` for a preset that does not exist (the hint lists the presets) or a project without `export_presets.cfg`.

## export_project

Input: `preset` (name or index), `mode?` (`release` default, `debug`, `pack`), `path?` (`res://` or absolute; default the preset's export path, relative to the project), `overwrite?` (default false), `timeout_ms?` (default 600 000).

A pack of the game data, no templates needed:

```json
{"preset": "Linux", "mode": "pack", "path": "res://build/coin_run_1.0.pck"}
```

```json
{"exit_code": 0, "timed_out": false, "duration_ms": 1910,
 "command": ["/opt/homebrew/bin/godot", "--headless", "--path", "/Users/you/coin_run",
             "--export-pack", "Linux", "/Users/you/coin_run/build/coin_run_1.0.pck"],
 "output": {"stdout": "...[   0% ] savepack | Started Packing (102 steps)\n...[  98% ] savepack | Storing File: res://scripts/player.gd.remap\n[  98% ] savepack | Storing File: res://scripts/score.gd.remap\n[  98% ] savepack | Storing File: res://levels/level_1.tscn.remap\n...[ DONE ] savepack\n\n",
            "stderr": "", "truncated": false,
            "path": "/Users/you/coin_run/build/coin_run_1.0.pck", "res_path": "res://build/coin_run_1.0.pck",
            "exists": true, "size_bytes": 1636004,
            "files": ["/Users/you/coin_run/build/coin_run_1.0.pck"]},
 "errors": [], "warnings": 0, "godot": {"path": "/opt/homebrew/bin/godot", "version": "4.7.2-stable"},
 "preset": "Linux", "success": true, "editor": {"connected": false, "rescanned": false},
 "mode": "pack", "files_in_pack": 245}
```

`output.files` lists everything written beside the output (a Windows export with a console wrapper writes two files, a macOS one an `.app` or `.zip`, ...). `files_in_pack` counts the entries of the `.pck` (scripts are stored compiled, as `.gdc` with a `.remap`). The game runs from the pack with any Godot of the same version:

```sh
godot --headless --main-pack build/coin_run_1.0.pck
```

A release export without templates is refused before Godot starts:

```json
{"error": {"code": "templates_missing",
  "message": "A release export of \"Linux\" (Linux) needs export templates that are not installed: /Users/you/Library/Application Support/Godot/export_templates/4.7.2.stable/linux_release.x86_64.",
  "hint": "Install the export templates for Godot 4.7.2-stable: in the editor, Editor > Manage Export Templates > Download and Install; or download the .tpz from https://godotengine.org/download/archive/4.7.2-stable/ and unpack its templates folder into 4.7.2.stable under the export_templates folder. A pack export (mode \"pack\") needs no templates.",
  "data": {"missing": ["/Users/you/Library/Application Support/Godot/export_templates/4.7.2.stable/linux_release.x86_64"],
           "templates_dir": "/Users/you/Library/Application Support/Godot/export_templates/4.7.2.stable",
           "version_needed": "4.7.2.stable"}}}
```

Also refused before starting: `already_exists` (the output exists and `overwrite` is not true), `invalid_params` (no path and an empty export path, a pack path that is not `.pck` or `.zip`), `not_found` (no such preset). A failed export that Godot started (a folder in the way of the output, an invalid preset) returns a result with `success: false` and the parsed `errors`.

## export_patch_pck

Input: `preset`, `path` (`.pck`), `base_packs?` (earlier packs the patch is made against; default the preset's `patches` list), `overwrite?`, `timeout_ms?`.

After changing the player's speed from 120 to 150:

```json
{"preset": "Linux", "path": "res://build/coin_run_1.0.1.pck", "base_packs": ["res://build/coin_run_1.0.pck"]}
```

```json
{"exit_code": 0, "timed_out": false, "duration_ms": 2113,
 "command": ["/opt/homebrew/bin/godot", "--headless", "--path", "/Users/you/coin_run",
             "--export-patch", "Linux", "/Users/you/coin_run/build/coin_run_1.0.1.pck",
             "--patches", "/Users/you/coin_run/build/coin_run_1.0.pck"],
 "output": {"stdout": "...[   0% ] savepack | Started Packing (102 steps)\n[  96% ] savepack | Storing File: res://scripts/player.gdc\n[ DONE ] savepack\n\n",
            "stderr": "", "truncated": false,
            "path": "/Users/you/coin_run/build/coin_run_1.0.1.pck", "res_path": "res://build/coin_run_1.0.1.pck",
            "exists": true, "size_bytes": 736, "files": ["/Users/you/coin_run/build/coin_run_1.0.1.pck"]},
 "errors": [], "warnings": 0, "godot": {"path": "/opt/homebrew/bin/godot", "version": "4.7.2-stable"},
 "preset": "Linux", "success": true, "editor": {"connected": false, "rescanned": false},
 "base_packs": ["/Users/you/coin_run/build/coin_run_1.0.pck"],
 "files_in_patch": ["res://scripts/player.gdc"]}
```

The game applies a patch with `ProjectSettings.load_resource_pack("res://.../coin_run_1.0.1.pck")` (or by listing it in the preset's patches for a full export); a test loads a patch over its base pack and checks that the changed script runs. Errors: `not_found` (a base pack that does not exist), `invalid_params` (no base packs given and none in the preset), `already_exists`, `unsupported_version` (Godot older than 4.4).

## CI example

The server is an MCP server, so CI runs the same steps with Godot directly. This is what the tools run, for a GitHub Actions job on Linux with GUT in `addons/gut`; the commands are the same on any CI:

```yaml
jobs:
  test-and-pack:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Install Godot 4.7.2
        run: |
          curl -fsSLO https://github.com/godotengine/godot-builds/releases/download/4.7.2-stable/Godot_v4.7.2-stable_linux.x86_64.zip
          unzip -q Godot_v4.7.2-stable_linux.x86_64.zip
          echo "GODOT=$PWD/Godot_v4.7.2-stable_linux.x86_64" >> "$GITHUB_ENV"
      - name: Import
        # A fresh checkout has no .godot folder; GUT needs the imported project.
        run: $GODOT --headless --path . --import
      - name: Run the GUT tests
        # -gexit is required, or GUT never quits. Exit code 1 means a failing test.
        run: $GODOT --headless --path . -s res://addons/gut/gut_cmdln.gd -gexit -gdir=res://test -ginclude_subdirs -gjunit_xml_file=res://reports/junit.xml
      - name: Export a pack (no export templates needed)
        run: |
          mkdir -p build
          $GODOT --headless --path . --export-pack "Linux" build/game.pck
          test -s build/game.pck
      - uses: actions/upload-artifact@v4
        with:
          name: game-pack
          path: |
            build/game.pck
            reports/junit.xml
```

`test -s` checks the artefact, because an exit code alone is not proof (the tools check the same way). With the MCP server in an agent's loop the same steps are `run_gut_tests` (which imports a fresh checkout first) and `export_project` with `mode: "pack"`; set `GODOT_BIN` or pass `--godot` so the server finds Godot:

```sh
node server/dist/index.js --project . --godot "$GODOT" --toolsets headless,export
```

A release build in CI needs the export templates too: download `Godot_v4.7.2-stable_export_templates.tpz` from the same release and unpack its `templates` folder into `~/.local/share/godot/export_templates/4.7.2.stable`.

## Errors

| Code | When |
|---|---|
| `not_found` | No `export_presets.cfg`, no such preset, or a base pack that does not exist. |
| `templates_missing` | A release or debug export needs templates that are not installed; `data` has the files, the folder and the version. |
| `already_exists` | The output exists and `overwrite` is not true. |
| `invalid_params` | No output path, a pack path that is not `.pck` / `.zip`, no base packs for a patch. |
| `invalid_file` | `export_presets.cfg` cannot be read. |
| `unsupported_version` | Patch exports need Godot 4.4. |
| `godot_not_found` | See [Headless](Headless.md#finding-godot). |
