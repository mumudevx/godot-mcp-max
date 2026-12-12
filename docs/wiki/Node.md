# Node

Tools that change the nodes of an open scene: add, delete, duplicate, move and rename nodes, read and set properties, put resources on properties, lay out Controls, connect signals, manage groups, and read or change the editor selection. All are in the `scene` toolset and need Godot 4.5 or newer.

| Tool | Purpose |
|---|---|
| [`add_node`](#add_node) | Create a node of an engine class or a `class_name` script class. |
| [`delete_node`](#delete_node) | Delete a node and its descendants. |
| [`duplicate_node`](#duplicate_node) | Copy a node with its descendants, as the editor's Duplicate does. |
| [`move_node`](#move_node) | Reparent a node or change its position among its siblings. |
| [`rename_node`](#rename_node) | Rename a node. |
| [`update_property`](#update_property) | Set one or several properties, also inside vectors and resources. |
| [`get_node_properties`](#get_node_properties) | Read properties as the Inspector shows them, with defaults and options. |
| [`add_resource`](#add_resource) | Create a resource (shape, mesh, material, ...) on a property, or assign a resource file. |
| [`set_anchor_preset`](#set_anchor_preset) | Apply a layout preset to a Control. |
| [`connect_signal`](#connect_signal) | Connect a signal to a method; saved with the scene. |
| [`disconnect_signal`](#disconnect_signal) | Remove a saved connection. |
| [`get_node_groups`](#get_node_groups) | The groups of a node and where each comes from. |
| [`set_node_groups`](#set_node_groups) | Replace, add or remove groups. |
| [`find_nodes_in_group`](#find_nodes_in_group) | The nodes of the scene in a group. |
| [`get_editor_selection`](#get_editor_selection) | The nodes selected in the Scene dock. |
| [`select_nodes`](#select_nodes) | Select nodes and show one in the Inspector. |
| [`clear_editor_selection`](#clear_editor_selection) | Deselect everything. |

Node paths, the optional `scene` parameter, the change fields (`scene`, `unsaved`, `undo_action`) and undo work as described on the [Scene](Scene.md) page: see [node paths](Scene.md#node-paths), [scene targeting](Scene.md#scene-targeting), [results of changes](Scene.md#results-of-changes) and [undo](Scene.md#undo). Every tool that changes the scene is exactly one undo step; a call that fails changes nothing and adds no step. Results name nodes by their path after the change, so a moved or renamed node is reported at its new path. Values use the [value encoding](Values.md).

All examples are real results from a headless Godot 4.7.2 editor, on the node test fixture (`test/fixtures/nodes`, copied to `res://node_fixture/`). Its `nodes.tscn`:

```
Nodes (Node3D)
├── World (Node3D, at x = 10)
│   └── Mover (Node3D, receiver.gd, group "movers")
│       └── Child (Node3D)
├── Other (Node3D, scale 2, at y = 5)
├── Follower (RemoteTransform3D, remote_path = ../World/Mover)
├── Receiver (Node, receiver.gd, target_path = ../World/Mover/Child)
├── Timer (Timer)
├── Anim (AnimationPlayer, animation "spin" with a track on World/Mover:position)
├── Shape (CollisionShape3D, built-in BoxShape3D)
├── Mesh (MeshInstance3D)
├── Widget (instance of widget.tscn, editable children)
│   └── Button (Button)
└── UI (Control, 400 x 300)
    ├── Panel (Panel)
    └── Box (VBoxContainer)
        └── Item (Label)
```

Saved connections: `Timer.timeout` to `Receiver._on_timeout` and to `World/Mover._on_timeout`, `World/Mover.fired` to `Receiver._on_fired`, `World/Mover/Child.visibility_changed` to `World/Mover._on_timeout`; `widget.tscn` itself connects `Button.pressed` to its root with a bind.

## What can be edited

The rules follow what Godot 4.7's own Scene dock allows:

| Node | Properties, groups, signals | Delete, move, rename | Duplicate |
|---|---|---|---|
| The scene root | yes | rename only | no |
| A node of this scene | yes | yes | yes |
| An instance root (a node that instances another scene) | yes | yes | yes, as an instance again |
| A node inside an instance **with** editable children | yes (saved as overrides) | no | yes: the copy belongs to this scene |
| A node inside an instance **without** editable children | not reachable | not reachable | not reachable |
| A node an inherited scene gets from its base scene | yes (saved as overrides) | no | yes |

Groups and connections that an instanced or inherited scene brings from its own file are saved in that file and cannot be removed here; add new ones instead, or open that scene.

A node inside an instance without editable children cannot be addressed at all (`level.tscn` of the scene fixture, where `World/Enemy` is an instance of `enemy.tscn`):

```json
{
  "code": "invalid_params",
  "message": "World/Enemy/Body is inside an instanced scene and is not part of this scene: World/Enemy is an instance of res://scene_fixture/enemy.tscn without editable children.",
  "hint": "Address the instance root World/Enemy itself, enable editable children on it in the editor (right-click > Editable Children), or open res://scene_fixture/enemy.tscn and edit it there.",
  "data": {
    "path": "World/Enemy/Body",
    "instance_root": "World/Enemy",
    "instance": "res://scene_fixture/enemy.tscn"
  }
}
```

With editable children the node is reachable, but structure changes are refused:

```json
{
  "code": "invalid_params",
  "message": "Widget/Button belongs to the instanced scene res://node_fixture/widget.tscn (instance root Widget); Godot only allows overriding their properties, so they cannot be renamed.",
  "hint": "Open res://node_fixture/widget.tscn with open_scene and change it there, or rename the instance root Widget itself.",
  "data": {
    "path": "Widget/Button",
    "instance_root": "Widget",
    "instance": "res://node_fixture/widget.tscn"
  }
}
```

Nodes of a base scene (`boss.tscn` inherits `enemy.tscn`) get `data.inherited_from` instead of `instance_root`.

## References to moved and renamed nodes

`move_node` and `rename_node` update what points at the node and its descendants in the same undo step, as the editor's own move and rename do (Node.reparent() and Node.set_name() alone fix nothing):

- NodePath properties of every node in the scene (exported script variables too), including NodePaths in arrays and dictionaries and in built-in resources of the scene;
- animation tracks of AnimationPlayer and AnimationTree nodes;
- signal connections need nothing: they hold the nodes, and the saved file is written from them.

`updated_references` lists what was changed as `{"node", "property"}`. NodePaths inside resource files (`.tres`) are not changed, because other scenes share the file; they and tracks of imported or read-only animations are listed in `stale_references` with a reason:

```json
"stale_references": [
  {"node": "Receiver", "property": "stats:focus", "reason": "inside the resource file res://node_fixture/focus.tres"}
]
```

## `add_node`

Creates a node and adds it to the edited scene.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | Scene to change; see [scene targeting](Scene.md#scene-targeting). |
| `parent` | string | `"."` | Parent node. |
| `type` | string, required | | An engine class (`Sprite2D`, `MeshInstance3D`, `Button`, ...) or a global script class (`class_name`) of the project. A script class is created from its native base class with the script attached. |
| `name` | string | the class name, with the project's node name casing | Name of the node. A name a sibling already has gets a number (`Node3D2`), as in the editor. |
| `properties` | object | | Properties to set, each parsed for its type ([Values](Values.md)). |
| `index` | integer ≥ 0 | last | Position among the parent's children. |
| `script` | string | | Script file to attach. Not with a script class `type`. |

A new Control gets the size the editor gives one: its minimum size, or 40 pixels on an axis where the minimum is below 4, unless `properties` sets `size`.

### Result

`{"path", "name", "type", "parent", "index", "script"?}`; `type` is the engine class.

### Examples

`{"parent": "World", "type": "MeshInstance3D", "name": "Crate", "properties": {"position": [0, 1, 0], "cast_shadow": "off"}}`:

```json
{
  "path": "World/Crate",
  "name": "Crate",
  "type": "MeshInstance3D",
  "parent": "World",
  "index": 1,
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Add node Crate"
}
```

A script class, `{"type": "FixtureTurret", "properties": {"power": 9}}` (`turret.gd` has `class_name FixtureTurret` and `extends Node3D`):

```json
{
  "path": "FixtureTurret",
  "name": "FixtureTurret",
  "type": "Node3D",
  "parent": ".",
  "index": 10,
  "script": "res://node_fixture/turret.gd",
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Add node FixtureTurret"
}
```

A class name with a typo:

```json
{
  "code": "invalid_params",
  "message": "type must be an instantiable Node class: there is no engine class or global script class (class_name) named Sprite2d.",
  "hint": "Did you mean Sprite2D, Sprite3D, AnimatedSprite2D, AnimatedSprite3D, SpringArm3D?",
  "data": {"type": "Sprite2d", "suggestions": ["Sprite2D", "Sprite3D", "AnimatedSprite2D", "AnimatedSprite3D", "SpringArm3D"]}
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Unknown, abstract, editor-only or non-Node `type` (with suggestions); invalid `name`; `index` out of range; an unknown property or a value that does not parse; a `script` that does not fit the class, or `script` together with a script class. |
| `not_found` | `parent` or `script` does not exist. |

## `delete_node`

Deletes a node and its descendants. Undo puts the subtree back exactly: owners, groups, editable-children flags, signal connections from and to it, and its position among its siblings. Saved connections from the rest of the scene into the subtree are taken off with it (so the saved scene has no dangling connection) and come back with undo. The scene root cannot be deleted.

### Parameters

`scene`, `path` (required).

### Result

`{"path", "type", "descendants", "connections_removed"}`. `descendants` counts the scene's nodes below it; `connections_removed` counts the saved connections that started or ended in the subtree.

### Example

`{"path": "World"}` (World, Mover, Child and the Crate added above; Timer → Mover, Mover → Receiver and Child → Mover):

```json
{
  "path": "World",
  "type": "Node3D",
  "descendants": 3,
  "connections_removed": 3,
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Delete node World"
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | The root; a node of an instance or base scene (see [what can be edited](#what-can-be-edited)). |
| `not_found` | No such node. |

## `duplicate_node`

Copies a node with its descendants, as the editor's Duplicate does: scripts, groups and stored properties are copied; an instance stays an instance of its file, with only its overrides copied; signal connections between copied nodes are re-targeted to the copies, and connections from copied nodes to other nodes are copied as they are. Connections from other nodes into the original are not copied, as in the editor.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | |
| `path` | string, required | | Node to copy; not the root. |
| `name` | string | the original's name | Made unique among the new siblings (`Mover2`). |
| `parent` | string | the original's parent | Parent of the copy. |
| `index` | integer ≥ 0 | right after the original (last under another parent) | |

### Result

`{"path", "name", "source", "descendants"}`.

### Example

`{"path": "World/Mover"}`:

```json
{
  "path": "World/Mover2",
  "name": "Mover2",
  "source": "World/Mover",
  "descendants": 1,
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Duplicate node World/Mover"
}
```

The saved file then has `[connection signal="visibility_changed" from="World/Mover2/Child" to="World/Mover2" ...]` and `[connection signal="fired" from="World/Mover2" to="Receiver" ...]`.

### Errors

`invalid_params` (the root, invalid `name`, `index` out of range), `not_found` (`path` or `parent`).

## `move_node`

Moves a node to another parent, to another position among its siblings, or both. Ownership is kept so the node and its descendants are still saved with the scene; [references](#references-to-moved-and-renamed-nodes) are updated.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | |
| `path` | string, required | | Node to move; not the root. |
| `parent` | string | the current parent | New parent. Not the node itself or one of its descendants. |
| `index` | integer ≥ 0 | last | New position among the siblings. |
| `keep_global_transform` | boolean | `true` | A Node2D, Node3D or Control keeps its global position, rotation and scale when the parent changes. |

At least one of `parent` and `index` is required.

### Result

`{"path", "old_path", "parent", "index", "kept_global_transform", "updated_references", "stale_references"}`. When the node already is there, the result has `"unchanged": true`, `undo_action` is `null` and no undo step is added.

### Examples

`{"path": "World/Mover", "parent": "Other"}`: Mover was at (11, 2, 3) in the world; under Other (scale 2 at y = 5) its local transform becomes scale 0.5 at (5.5, -1.5, 1.5), so it stays where it was. With `"keep_global_transform": false` it keeps its local transform (1, 2, 3) and moves with its new parent.

```json
{
  "path": "Other/Mover",
  "old_path": "World/Mover",
  "parent": "Other",
  "index": 0,
  "kept_global_transform": true,
  "updated_references": [
    {"node": "Follower", "property": "remote_path"},
    {"node": "Receiver", "property": "target_path"},
    {"node": "Receiver", "property": "targets"},
    {"node": "Anim", "property": "animation spin, track 0"}
  ],
  "stale_references": [],
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Move node World/Mover"
}
```

Into its own subtree:

```json
{
  "code": "invalid_params",
  "message": "Other cannot be moved into itself or one of its own descendants (Other/Mover).",
  "hint": "Choose a parent outside the subtree of Other."
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | The root; into its own subtree; neither `parent` nor `index`; `index` out of range; a node of an instance or base scene. |
| `already_exists` | The new parent already has a child with the node's name. |
| `not_found` | `path` or `parent` does not exist. |

## `rename_node`

Renames a node, the scene root included. The name is checked as the editor checks it: not empty, no `.` `:` `@` `/` `"` `%`, no leading or trailing spaces. A sibling with that name, or another node with the same unique name, is `already_exists`; the tool never picks another name. [References](#references-to-moved-and-renamed-nodes) are updated.

### Parameters

`scene`, `path` (required), `name` (required).

### Result

`{"path", "old_path", "name", "old_name", "updated_references", "stale_references"}`; the same name gives `"unchanged": true` and no undo step.

### Examples

`{"path": "Other/Mover", "name": "Walker"}`:

```json
{
  "path": "Other/Walker",
  "old_path": "Other/Mover",
  "name": "Walker",
  "old_name": "Mover",
  "updated_references": [
    {"node": "Follower", "property": "remote_path"},
    {"node": "Receiver", "property": "target_path"},
    {"node": "Receiver", "property": "targets"},
    {"node": "Anim", "property": "animation spin, track 0"}
  ],
  "stale_references": [],
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Rename node Other/Mover to Walker"
}
```

An invalid name:

```json
{
  "code": "invalid_params",
  "message": "a/b is not a valid node name: the characters . : @ / \" % are not allowed.",
  "hint": "For example a_b.",
  "data": {"name": "a/b", "suggestion": "a_b"}
}
```

### Errors

`invalid_params` (invalid name; a node of an instance or base scene), `already_exists` (a sibling has the name), `not_found`.

## `update_property`

Sets one property (`property` + `value`) or several (`properties`), all in one undo step. Every entry is checked and parsed before anything changes.

- Names may be indexed: `position:x`, `modulate:a`, `transform:origin`.
- A path through a resource edits that resource in place: `shape:size`, `mesh:material:albedo_color`. This works for resources that belong to the scene (built-in sub-resources and resources created with `add_resource`). A resource saved in its own file is refused, because the change would reach every scene that uses the file; give the node its own resource with `add_resource` first.
- Values are parsed for the property's type and hint ([Values](Values.md)): enum names (`"physics"`, `"Shadows Only"`), flag names (`["Fire", "Earth"]`), colours, vectors, `res://` paths for resources, `null` to clear.
- `name` is set with `rename_node`, `owner` is managed by the tools; read-only properties and properties that are neither shown in the Inspector nor saved are refused with the reason.

### Result

`{"path", "changes": [{"property", "old_value", "old_type", "value", "type", "unchanged"?}]}`. An entry whose value equals the current one has `"unchanged": true`; when nothing changes at all, no undo step is added and `undo_action` is `null`.

### Examples

`{"path": "Other", "properties": {"position:y": 8, "visible": false}}`:

```json
{
  "path": "Other",
  "changes": [
    {"property": "position:y", "old_value": 5, "old_type": "float", "value": 8, "type": "float"},
    {"property": "visible", "old_value": true, "old_type": "bool", "value": false, "type": "bool"}
  ],
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Set 2 properties on Other"
}
```

A built-in resource, `{"path": "Shape", "property": "shape:size", "value": [4, 1, 4]}`:

```json
{
  "path": "Shape",
  "changes": [
    {"property": "shape:size", "old_value": "Vector3(2, 2, 2)", "old_type": "Vector3", "value": "Vector3(4, 1, 4)", "type": "Vector3"}
  ],
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Set shape:size on Shape"
}
```

An enum by name, `{"path": "Timer", "property": "process_callback", "value": "physics"}`, gives `"old_value": 1, "value": 0`. A typo:

```json
{
  "code": "not_found",
  "message": "Timer has no property wait_tme.",
  "hint": "Did you mean wait_time?",
  "data": {"property": "wait_tme", "suggestions": ["wait_time"]}
}
```

### Errors

| Code | When |
|---|---|
| `not_found` | Unknown property or part of a value (with `data.suggestions`); no such node. |
| `invalid_params` | A value that does not parse (the message lists enum options); read-only or not editable; `name` or `owner`; a path through a resource file or an empty resource; both or neither of `property` and `properties`. |

## `get_node_properties`

Reads properties as the Inspector shows them.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | |
| `path` | string, required | | |
| `names` | array of strings | | Exactly these properties; indexed names (`position:x`) and properties the Inspector hides (`global_position`) are allowed here. |
| `changed_only` | boolean | `true` | Only properties whose value differs from the class or script default. |
| `category` | string | | One Inspector section: a class such as `Node3D` or `CanvasItem`, or `script` for the script's exported variables. |
| `limit` | integer 1–1000 | 200 | |

### Result

`{"path", "type", "script"?, "properties": {name: {"value", "type", "default"?, "changed", "category", "hint"?, "hint_string"?, "options"?, "read_only"?}}, "total", "truncated"}`. `options` lists the names of an enum or flags property.

### Examples

`{"path": "Other"}` after the change above:

```json
{
  "path": "Other",
  "type": "Node3D",
  "properties": {
    "position": {"value": "Vector3(0, 8, 0)", "type": "Vector3", "changed": true, "category": "Node3D", "default": "Vector3(0, 0, 0)", "hint": "range", "hint_string": "-99999,99999,or_greater,or_less,hide_control,suffix:m"},
    "scale": {"value": "Vector3(2, 2, 2)", "type": "Vector3", "changed": true, "category": "Node3D", "default": "Vector3(1, 1, 1)", "hint": "link"},
    "visible": {"value": false, "type": "bool", "changed": true, "category": "Node3D", "default": true}
  },
  "total": 3,
  "truncated": false
}
```

Script exports, `{"path": "Receiver", "category": "script", "changed_only": false}` (abridged):

```json
{
  "path": "Receiver",
  "type": "Node",
  "properties": {
    "speed": {"value": 2.5, "type": "float", "changed": false, "category": "script", "default": 2.5},
    "target_path": {"value": "../Other/Walker/Child", "type": "NodePath", "changed": true, "category": "script", "default": ""},
    "mode": {"value": 0, "type": "int", "changed": false, "category": "script", "default": 0, "hint": "enum", "hint_string": "Idle:0,Patrol:1,Chase:2", "options": ["Idle", "Patrol", "Chase"]},
    "elements": {"value": 0, "type": "int", "changed": false, "category": "script", "default": 0, "hint": "flags", "hint_string": "Fire,Water,Earth", "options": ["Fire", "Water", "Earth"]}
  },
  "total": 7,
  "truncated": false,
  "script": "res://node_fixture/receiver.gd"
}
```

### Errors

`invalid_params` (a `category` the node does not have; `data.categories` lists its categories), `not_found` (unknown name in `names`, no such node).

## `add_resource`

Creates a resource and assigns it to a property, or assigns a resource file.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | |
| `path` | string, required | | |
| `property` | string, required | | A resource property; may go through resources (`mesh:material`). |
| `type` | string | | Resource class to create: an engine class (`BoxShape3D`, `StandardMaterial3D`, `BoxMesh`) or a `class_name` resource script. |
| `properties` | object | | Properties of the new resource. Only with `type`. |
| `resource` | string | | Resource file to assign instead. |

Exactly one of `type` and `resource`. The class must be instantiable and fit what the property takes.

### Result

`{"path", "property", "resource": {"class", "path"?}, "replaced"}`. `path` is there for a resource file; `replaced` tells whether the property held a resource before.

### Examples

`{"path": "Mesh", "property": "mesh", "type": "BoxMesh", "properties": {"size": [2, 1, 2]}}`:

```json
{
  "path": "Mesh",
  "property": "mesh",
  "resource": {"class": "BoxMesh"},
  "replaced": false,
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Add BoxMesh to Mesh:mesh"
}
```

`{"path": "Mesh", "property": "material_override", "resource": "res://node_fixture/red.tres"}` gives `"resource": {"class": "StandardMaterial3D", "path": "res://node_fixture/red.tres"}`. A class that does not fit:

```json
{
  "code": "invalid_params",
  "message": "BoxMesh does not fit shape, which takes Shape3D.",
  "hint": "Compatible classes: BoxShape3D, CapsuleShape3D, ConcavePolygonShape3D, ConvexPolygonShape3D, CylinderShape3D, HeightMapShape3D, SeparationRayShape3D, SphereShape3D, WorldBoundaryShape3D.",
  "data": {
    "accepted": ["Shape3D"],
    "compatible": ["BoxShape3D", "CapsuleShape3D", "ConcavePolygonShape3D", "ConvexPolygonShape3D", "CylinderShape3D", "HeightMapShape3D", "SeparationRayShape3D", "SphereShape3D", "WorldBoundaryShape3D"]
  }
}
```

### Errors

`invalid_params` (class unknown, abstract or not fitting; not a resource property; a file that does not exist or does not fit; both or neither of `type` and `resource`), `not_found` (unknown property of the node or of the new resource).

## `set_anchor_preset`

Applies a layout preset to a Control, as the editor's anchor menu does: switches the Control to anchors layout and sets anchors, offsets and grow directions.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | |
| `path` | string, required | | A Control whose parent is not a Container. |
| `preset` | string, required | | `top_left`, `top_right`, `bottom_left`, `bottom_right`, `center_left`, `center_top`, `center_right`, `center_bottom`, `center`, `left_wide`, `top_wide`, `right_wide`, `bottom_wide`, `vcenter_wide`, `hcenter_wide`, `full_rect`. |
| `resize_mode` | string | `minsize` | `minsize` (shrink to the minimum size, as the editor's menu does), `keep_width`, `keep_height`, `keep_size`. Stretched axes always fill the parent. |
| `margin` | integer | 0 | Distance from the anchors, in pixels. |

### Result

`{"path", "preset", "anchors": {"left", "top", "right", "bottom"}, "offsets": {"left", "top", "right", "bottom"}}`.

### Examples

`{"path": "UI/Panel", "preset": "center", "resize_mode": "keep_size"}` on the 40 x 40 Panel:

```json
{
  "path": "UI/Panel",
  "preset": "center",
  "anchors": {"left": 0.5, "top": 0.5, "right": 0.5, "bottom": 0.5},
  "offsets": {"left": -20, "top": -20, "right": 20, "bottom": 20},
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Set anchor preset center on UI/Panel"
}
```

Inside a Container:

```json
{
  "code": "invalid_params",
  "message": "UI/Box/Item is inside the VBoxContainer UI/Box, which controls its children's layout; anchors have no effect there.",
  "hint": "Use the container's own settings (size flags on the child, alignment on the container), or move the node out of the container."
}
```

### Errors

`invalid_params` (not a Control; parent is a Container; unknown preset or resize mode), `not_found`.

## `connect_signal`

Connects a signal of `source` to a method of `target`, saved with the scene (the persist flag) and shown in the editor's Node dock.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | |
| `source` | string, required | | Node that emits the signal. |
| `signal` | string, required | | Must exist on `source` (close names in `data.suggestions` otherwise). |
| `target` | string, required | | Node whose method is called. |
| `method` | string, required | | Must exist on the target's script or class unless `allow_missing_method`. |
| `flags` | array | `[]` | `deferred`, `one_shot`, `reference_counted`. |
| `binds` | array | `[]` | Extra arguments passed after the signal's own. |
| `unbinds` | integer 0–32 | 0 | Signal arguments to drop (from the end). |
| `allow_missing_method` | boolean | `false` | Connect even if the method does not exist yet. |

### Result

`{"source", "signal", "target", "method", "flags", "binds", "unbinds", "method_exists"}`.

### Examples

`{"source": "Other", "signal": "visibility_changed", "target": "Receiver", "method": "_on_pressed", "flags": ["deferred"], "binds": ["extra"]}`:

```json
{
  "source": "Other",
  "signal": "visibility_changed",
  "target": "Receiver",
  "method": "_on_pressed",
  "flags": ["deferred"],
  "binds": ["extra"],
  "unbinds": 0,
  "method_exists": true,
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Connect Other.visibility_changed to Receiver._on_pressed"
}
```

Saved as `[connection signal="visibility_changed" from="Other" to="Receiver" method="_on_pressed" flags=3 binds= ["extra"]]`. A method that does not exist:

```json
{
  "code": "invalid_params",
  "message": "Receiver (Node with res://node_fixture/receiver.gd) has no method _on_timeot.",
  "hint": "Did you mean _on_timeout, _on_toggled, _on_fired, _on_pressed? Add the method to the target's script first, or pass allow_missing_method: true to connect anyway.",
  "data": {"method": "_on_timeot", "suggestions": ["_on_timeout", "_on_toggled", "_on_fired", "_on_pressed"]}
}
```

With `"allow_missing_method": true` the connection is made and the result has `"method_exists": false`.

### Errors

| Code | When |
|---|---|
| `not_found` | Unknown signal, `source` or `target`. |
| `invalid_params` | Missing method; invalid method name; unknown flag; `binds` or `unbinds` out of range. |
| `already_exists` | The same source, signal, target and method are already connected (`data.connection`). |
| `unsupported_version` | `binds` together with `unbinds` on Godot 4.5 (`data.needed`: `"4.6"`): a 4.5 scene keeps only one of them, so the binds would be lost when the scene is saved or loaded. Either alone works. |

## `disconnect_signal`

Removes a saved connection.

### Parameters

`scene`, `source`, `signal`, `target`, `method` (all but `scene` required).

### Result

The removed connection: `{"source", "signal", "target", "method", "flags", "binds", "unbinds"}`.

### Examples

When there is no such connection, `data.connections` lists the signal's connections (abridged to one):

```json
{
  "code": "not_found",
  "message": "Timer.timeout is not connected to Receiver._on_timeout.",
  "hint": "The signal's connections are listed in data.connections.",
  "data": {
    "connections": [
      {"source": "Timer", "signal": "timeout", "target": "Other/Walker", "method": "_on_timeout", "flags": [], "binds": [], "unbinds": 0}
    ]
  }
}
```

A connection the instanced scene makes in its own file:

```json
{
  "code": "invalid_params",
  "message": "This connection comes from the scene file res://node_fixture/widget.tscn and is saved there, not in this scene; it cannot be removed here.",
  "hint": "Open res://node_fixture/widget.tscn with open_scene and disconnect it there.",
  "data": {
    "connection": {"source": "Widget/Button", "signal": "pressed", "target": "Widget", "method": "_on_pressed", "flags": [], "binds": ["inner"], "unbinds": 0, "inherited": true},
    "defined_in": "res://node_fixture/widget.tscn"
  }
}
```

## `get_node_groups`

### Parameters

`scene`, `path` (required).

### Result

`{"path", "groups": [{"name", "source", "global"}]}`, sorted by name. `source` is `scene` (saved in this scene), `instance` (from the node's instanced scene file) or `inherited` (from the base of an inherited scene). `global` is true for groups registered in the project's global groups. Internal engine groups (names starting with `_`) are left out.

### Example

`{"path": "World/Enemy"}` in the scene fixture's `level.tscn`:

```json
{
  "path": "World/Enemy",
  "groups": [
    {"name": "enemies", "source": "scene", "global": false},
    {"name": "mobs", "source": "instance", "global": false}
  ]
}
```

## `set_node_groups`

Changes the groups of a node: `groups` is the complete new list, or `add` and/or `remove` change it. Group names may not be empty, start or end with spaces, or start with `_` (reserved for engine groups). Groups from an instance or base scene cannot be removed; the call is refused naming them.

### Parameters

`scene`, `path` (required), and `groups` or `add`/`remove` (arrays of up to 200 names).

### Result

`{"path", "groups", "added", "removed"}`; when nothing changes, no undo step (`undo_action` is `null`).

### Examples

`{"path": "Other", "add": ["solid", "props"]}`:

```json
{
  "path": "Other",
  "groups": [
    {"name": "props", "source": "scene", "global": false},
    {"name": "solid", "source": "scene", "global": false}
  ],
  "added": ["props", "solid"],
  "removed": [],
  "scene": "res://node_fixture/nodes.tscn",
  "unsaved": true,
  "undo_action": "Set groups of Other"
}
```

Removing a group the instance brings:

```json
{
  "code": "invalid_params",
  "message": "mobs cannot be removed from World/Enemy: the group(s) come from the scene's instanced file, where they are saved.",
  "hint": "Remove them in that scene instead (open it with open_scene); nothing was changed.",
  "data": {"groups": ["mobs"], "sources": {"mobs": "instance"}}
}
```

## `find_nodes_in_group`

### Parameters

`scene`, `group` (required), `limit` (1–2000, default 200).

### Result

`{"group", "nodes": [{"path", "name", "type"}], "total", "truncated"}`, in tree order (breadth-first). When no node is in the group, `known_groups` lists the groups the scene uses:

```json
{
  "group": "ghosts",
  "nodes": [],
  "total": 0,
  "truncated": false,
  "known_groups": ["movers", "props", "widgets"]
}
```

(`widgets` is the group of `widget.tscn`'s root, on the `Widget` instance.)

## `get_editor_selection`

Returns `{"scene", "nodes": [{"path", "name", "type"}]}`: the nodes selected in the Scene dock, in selection order.

## `select_nodes`

Selects nodes in the Scene dock. Selection is not an undo step and does not mark the scene unsaved.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | |
| `paths` | array of 1–200 strings, required | | |
| `inspect` | boolean | `true` | Show the first node in the Inspector. |
| `add` | boolean | `false` | Add to the current selection instead of replacing it. |

### Result

`{"selected": [paths], "inspected": path or null}`; `selected` is the whole selection afterwards. Example: `{"paths": ["World/Mover", "Timer"]}` gives `{"selected": ["World/Mover", "Timer"], "inspected": "World/Mover"}`.

Focusing the 2D or 3D viewport on the selection needs a windowed editor and comes with the editor tools.

## `clear_editor_selection`

Deselects every node. Returns `{"cleared": <number of nodes that were selected>}`.
