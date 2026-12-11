# Resource

Tools for resource files: read them, create them, change them, preview them, and wait for assets to be imported. All are in the `resource` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`read_resource`](#read_resource) | stable | Properties and sub-resources of a resource file, and the files that use it. |
| [`create_resource`](#create_resource) | stable | Create a `.tres` or `.res` of an engine class or a project `class_name`. |
| [`edit_resource`](#edit_resource) | stable | Change properties of a resource file; one undo step, saved by default. |
| [`get_resource_preview`](#get_resource_preview) | stable | The editor's thumbnail of a resource, as an image (windowed editor only). |
| [`wait_for_import`](#wait_for_import) | stable | Wait until copied-in assets are imported, and report each one. |

Paths follow the [path rules](Project.md#paths). Scenes and scripts are refused with a hint that names their tools (`get_scene_tree`, the node tools, `read_script`, `edit_script`); `edit_resource` also refuses shaders (use `edit_shader`). Values are read as `update_property` reads them (see [Values](Values.md)).

All examples are real results from a headless Godot 4.7.2 editor on the resource test fixture (`test/fixtures/resources/`, copied to `res://resource_fixture/`), except the preview, which needs a windowed editor.

## The loaded copy

A resource saved in its own file is loaded once by the editor and shared: every open scene that uses `red.tres` holds the same object. The resource tools read and change that object, not the file:

- `read_resource` shows changes that are not saved yet, and says so with `"unsaved": true` (the loaded copy is compared, property by property and built-in sub-resource by built-in sub-resource, with a fresh load of the file);
- `edit_resource` changes what every open scene shows at once (`used_by_open_scenes` lists them). The scenes themselves are not marked unsaved: the change belongs to the resource file.

## Undo

An `edit_resource` call is one step of the editor's global undo history, the one for changes that do not belong to a scene (the editor files a change of a resource saved in its own file there). With `save` (the default) the step writes the file after the change, and undo and redo write it again, so the file always matches what the editor shows. Ctrl+Z in the editor undoes it while no scene step is more recent in the focused history.

## Property paths

Property paths are those of `update_property`: a property name, optionally followed by `:`-separated parts. A part that names a property of a resource built into the file continues on it, so `material:albedo_texture:gradient:colors` reaches the colours of a gradient inside a texture inside a material. A part through a resource saved in another file is refused with that file's path (`data.resource`): change that file instead.

## `read_resource`

Reads a resource file: `.tres`, `.res`, `.material`, a `.gdshader`, an imported asset (`.png`, `.glb`, ...) or any other file Godot loads as a resource (a `.json` is a `JSON` resource).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | The resource file. |
| `names` | string[] | | Read exactly these properties (paths allowed). |
| `changed_only` | boolean | true | Only properties that differ from their default. |
| `depth` | integer 0 to 4 | 1 | How deep to expand built-in sub-resources. |
| `limit` | integer 1 to 1000 | 200 | Most properties returned. |

### Result

`{"path", "uid", "type", "script"?, "script_class"?, "properties", "total", "truncated", "sub_resources", "used_by", "imported", "unsaved"}`. `properties` are as in [`get_node_properties`](Node.md#get_node_properties); the resource's own `resource_path` is left out. `sub_resources` lists the resources the file holds: a built-in one with its changed properties (and its own `sub_resources` while `depth` allows, else `sub_resources_omitted` with their count), a resource of another file with its `path`. `used_by` lists up to 50 scenes, resources and shaders of the project that depend on the file. `imported` is true for an imported asset.

### Example

`{"path": "res://resource_fixture/red.tres"}`:

```json
{
  "path": "res://resource_fixture/red.tres",
  "uid": null,
  "type": "StandardMaterial3D",
  "properties": {
    "albedo_color": {"value": "Color(1, 0, 0, 1)", "type": "Color", "changed": true, "category": "BaseMaterial3D", "default": "Color(1, 1, 1, 1)"},
    "roughness": {"value": 0.5, "type": "float", "changed": true, "category": "BaseMaterial3D", "default": 1, "hint": "range", "hint_string": "0,1,0.01"}
  },
  "total": 2,
  "truncated": false,
  "sub_resources": [],
  "used_by": ["res://resource_fixture/user_a.tscn", "res://resource_fixture/user_b.tscn", "res://resource_fixture/uses_red.tres"],
  "imported": false,
  "unsaved": false
}
```

`uid` is null for a file that has none yet; the editor gives it one the first time it saves it. A file that references `red.tres` lists it as `{"property": "material", "class": "StandardMaterial3D", "path": "res://resource_fixture/red.tres"}` in `sub_resources`. A resource of a project class (`loot.tres`) reports `"type": "Resource"`, `"script": "res://resource_fixture/loot.gd"` and `"script_class": "FixtureLoot"`; its exported variables are in category `script` (`"title": {"value": "Gem", "default": "Coin", ...}`).

### Errors

`not_found` with close paths in `data.suggestions`; `invalid_params` for a scene, a script, a folder, a file Godot cannot load (a `.txt`), or a path outside the project.

## `create_resource`

Creates a resource and saves it. `type` is an engine class (`StandardMaterial3D`, `Gradient`, `Curve`, `Environment`, ...) or a project `class_name` that extends `Resource`. A path without an extension gets `.tres`; `.res` saves the binary format. The extension must be one Godot can save that class as; parent folders are created.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | The file to create. |
| `type` | string | | Resource class. |
| `properties` | object | | Initial values, `{"albedo_color": "blue"}`; paths allowed. |
| `overwrite` | boolean | false | Replace an existing file. |

### Result

`{"path", "uid", "type", "created": true, "overwritten"}`. When an existing file is replaced, open scenes that use it see the new values (a replacement of a different class shows after the scenes are reopened).

### Example

`{"path": "res://resource_fixture/new_mat", "type": "StandardMaterial3D", "properties": {"albedo_color": "blue"}}`:

```json
{"path": "res://resource_fixture/new_mat.tres", "uid": "uid://cmu2r6xmtq6hq", "type": "StandardMaterial3D", "created": true, "overwritten": false}
```

`{"path": "res://resource_fixture/bad.tres", "type": "Node3D"}` fails with `invalid_params`: "type must be an instantiable Resource class: Node3D is not a Resource class.", with close resource class names in `data.suggestions`.

### Errors

`already_exists` without `overwrite`; `invalid_params` for a class that is not a resource or cannot be created (abstract) with close names in `data.suggestions`, for `PackedScene`, scripts and shaders (the hint names `create_scene`, `create_script`, `create_shader`), for an extension the class cannot be saved as (`data.extensions` lists the ones it can), and for a bad property value; `not_found` for an unknown property with close names. Nothing is written when a call fails.

## `edit_resource`

Sets one property (`property` + `value`) or several (`properties`, all or nothing) of a resource file, as one undo step (see [Undo](#undo)).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | The resource file. |
| `property` | string | | Property path. |
| `value` | any | | The new value (`null` clears an object property). |
| `properties` | object | | Several at once, `{"size": [3, 1, 1], "material:roughness": 0.3}`. |
| `save` | boolean | true | Write the file. With `false` the change stays in the editor (`read_resource` shows `"unsaved": true`) until the resource is saved, for example by saving a scene that uses it. |

### Result

`{"path", "changes": [{"property", "old_value", "value", "type", "unchanged"?}], "saved", "used_by_open_scenes", "undo_action"}`. A value equal to the current one is reported with `unchanged: true`; when nothing changes there is no undo step (`undo_action: null`).

### Example

With `user_a.tscn` and `user_b.tscn` open, both using `red.tres`: `{"path": "res://resource_fixture/red.tres", "property": "albedo_color", "value": "#00ff00"}`:

```json
{
  "path": "res://resource_fixture/red.tres",
  "changes": [{"property": "albedo_color", "old_value": "Color(1, 0, 0, 1)", "value": "Color(0, 1, 0, 1)", "type": "Color"}],
  "saved": true,
  "used_by_open_scenes": ["res://resource_fixture/user_a.tscn", "res://resource_fixture/user_b.tscn"],
  "undo_action": "Set albedo_color on red.tres"
}
```

A path through a resource of another file: `{"path": "res://resource_fixture/uses_red.tres", "property": "material:roughness", "value": 0.1}` fails with `invalid_params`, "material:roughness goes through a resource saved in another file (res://resource_fixture/red.tres); change that file instead.", `data.resource` is that file. A nested built-in path works: `{"path": "res://resource_fixture/nested.tres", "property": "material:albedo_texture:gradient:colors", "value": ["red", "white"]}` changes `["Color(1, 1, 0, 1)", "Color(0, 1, 1, 1)"]` to `["Color(1, 0, 0, 1)", "Color(1, 1, 1, 1)"]` (type `PackedColorArray`) and saves `nested.tres`.

Saving rewrites the whole file the way the editor's own save writes it (formatting, ordering, a `uid` where the editor gives one), so the file can differ in more lines than the property changed; the values are the same.

### Errors

`invalid_params` for an imported asset (a `.png` texture, a `.glb`): its resource is made from the source file by the importer, so the hint points to the import settings; for scenes, scripts and shaders (the hint names their tools); for a path through a resource saved in another file (`data.resource`); for `resource_path`, `resource_scene_unique_id` and `script`; for a bad value; `not_found` for an unknown property with close names. A call that fails leaves every file byte-identical and adds no undo step.

## `get_resource_preview`

Returns the editor's thumbnail of a resource as an image. A texture gives its own pixels (`"source": "texture"`); other resources get the preview the editor renders for the FileSystem dock (`"source": "editor_preview"`): materials (on a sphere), meshes, gradients and others. The preview is of the loaded copy, so unsaved changes show. Images are scaled down so the longer side is at most `size`, never up: editor previews are 128 pixels on a normal display (the thumbnail size setting at the editor's scale).

Needs a windowed editor: a headless editor makes no previews (they are rendered, and its renderer draws nothing).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string | | The resource. |
| `size` | integer 1 to 1024 | 256 | Longest side in pixels. |

### Result

An image block plus `{"path" (the PNG written, in .godot/mcp_max/screenshots/), "width", "height", "original_width", "original_height", "resource", "type", "source"}`. For `res://resource_fixture/flat_material.tres` (a blue flat-colour shader material) in a windowed editor: `{"width": 128, "height": 128, "original_width": 128, "original_height": 128, "resource": "res://resource_fixture/flat_material.tres", "type": "ShaderMaterial", "source": "editor_preview"}`, a blue sphere.

### Errors

`headless_editor` in a headless editor; `invalid_params` when the editor makes no preview for the file (a plain data resource such as a custom `Resource` class, a scene not saved in a windowed editor); `not_found`.

## `wait_for_import`

Waits until the editor has imported files that were copied into the project or changed outside the editor, and reports each one. With `rescan` (default true) the editor first scans the project for changes, as it does when its window gets focus.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `paths` | string[] | | Files to wait for. Default: every importable file without an import yet when the call starts, and every file imported during the wait. |
| `timeout_ms` | integer 0 to 300000 | 30000 | Longest wait. |
| `rescan` | boolean | true | Scan for changed files first. |

### Result

`{"done", "files": [{"path", "state", "type"?, "error"?}], "waited_ms"}`. States: `imported` (`type` is the resource type the import makes), `failed` (`error` is what the importer logged about the file; `type` is what the import would have made), `pending` (still waiting when the time ran out), `not_found`, `not_importable` (a file Godot loads without importing, such as a `.tres`). A timeout is a normal result with `done: false`. A failed import is detected from its `.import` file (`valid=false`), so it is reported even when it failed before the call; `error` then says so.

### Example

After copying `red.png`, `triangle.glb` and a broken `broken.png` into `res://incoming/`: `{"paths": ["res://incoming/red.png", "res://incoming/triangle.glb", "res://incoming/broken.png", "res://incoming/none.png", "res://resource_fixture/red.tres"]}`:

```json
{
  "done": true,
  "files": [
    {"path": "res://incoming/red.png", "state": "imported", "type": "CompressedTexture2D"},
    {"path": "res://incoming/triangle.glb", "state": "imported", "type": "PackedScene"},
    {"path": "res://incoming/broken.png", "state": "failed", "error": "Error loading image: 'res://incoming/broken.png'. Error importing 'res://incoming/broken.png'.", "type": "CompressedTexture2D"},
    {"path": "res://incoming/none.png", "state": "not_found"},
    {"path": "res://resource_fixture/red.tres", "state": "not_importable", "type": "StandardMaterial3D"}
  ],
  "waited_ms": 31
}
```

The importer's errors also go to the editor log (`get_editor_errors`).

### Errors

`invalid_params` for a path outside the project or a `timeout_ms` out of range.
