# Scene

Tools that read, create, change, save and run scenes. All are in the `scene` toolset:

| Tool | Purpose |
|---|---|
| [`get_scene_tree`](#get_scene_tree) | The node tree of an open scene, including unsaved changes. |
| [`get_scene_file_content`](#get_scene_file_content) | The text of a `.tscn` file as it is on disk. |
| [`get_scene_exports`](#get_scene_exports) | The `@export` variables of every scripted node in a scene file. |
| [`create_scene`](#create_scene) | Create and save a new scene, or an inherited scene. |
| [`open_scene`](#open_scene) | Open a scene in the editor, or switch to its tab. |
| [`save_scene`](#save_scene) | Save an open scene, or save it under a new path. |
| [`add_scene_instance`](#add_scene_instance) | Add an instance of a scene file to the edited scene (undoable). |
| [`delete_scene`](#delete_scene) | Delete a scene file, by default to the system trash. |
| [`play_scene`](#play_scene) | Run the main, the current or a given scene from the editor. |
| [`stop_scene`](#stop_scene) | Stop the game started from the editor. |

The node tools of the same toolset (add, delete, move, rename, properties, resources, signals, groups, selection) are on the [Node](Node.md) page.

All examples on this page are real results from the scene test fixture (`test/fixtures/scenes`, copied to `res://scene_fixture/` of the test project) in a headless Godot 4.7.2 editor. Values that are not plain JSON use the [value encoding](Values.md). Paths follow the [path rules](Project.md#path-rules); files are only created, saved or deleted at [write targets](Project.md#write-targets).

The fixture's `level.tscn`, used in most examples:

```
Level (Node2D)
├── World (Node2D)
│   ├── Player (Node2D, player.gd, group "players")
│   │   ├── Sprite (Sprite2D)
│   │   └── Camera (Camera2D)
│   ├── Enemy (instance of enemy.tscn, group "enemies")
│   └── EditableEnemy (instance of enemy.tscn, editable children)
│       ├── Body (Sprite2D)
│       └── Hitbox (Area2D)
│           └── Shape (CollisionShape2D)
└── UI (CanvasLayer)
    └── ScoreLabel (Label, unique name %ScoreLabel)
```

## Node paths

Tools that take a node (`root` of `get_scene_tree`, `parent` of `add_scene_instance`) address it by its path relative to the scene root, the way the Scene dock shows it:

| You pass | Means |
|---|---|
| `"."`, `""` or `"./"` | The scene root. |
| `"World/Player"` or `"./World/Player"` | A descendant of the root. |
| `"Level/World/Player"` | The same: a leading root name is accepted. |
| `"%ScoreLabel"` | The node with that unique name (`unique_name_in_owner`). |
| `"/root/Level/World"` | Refused (`invalid_params`): absolute paths depend on the editor's own tree. |

Results always return paths in the first form (`"."` for the root, otherwise without a leading `./`).

Only nodes that belong to the scene can be addressed. The children of an instanced sub-scene belong to that sub-scene unless its children are editable (Editable Children in the editor), so `World/EditableEnemy/Hitbox` works but `World/Enemy/Body` does not:

```json
{
  "error": {
    "code": "invalid_params",
    "message": "World/Enemy/Body is inside an instanced scene and is not part of this scene: World/Enemy is an instance of res://scene_fixture/enemy.tscn without editable children.",
    "hint": "Address the instance root World/Enemy itself, enable editable children on it in the editor (right-click > Editable Children), or open res://scene_fixture/enemy.tscn and edit it there.",
    "data": {
      "path": "World/Enemy/Body",
      "instance_root": "World/Enemy",
      "instance": "res://scene_fixture/enemy.tscn"
    }
  }
}
```

A path that does not resolve is `not_found`, with up to five close node paths:

```json
{
  "error": {
    "code": "not_found",
    "message": "No node at World/Playr in the scene Level.",
    "hint": "Did you mean World/Player, World/Player/Camera, World/Player/Sprite, World, World/Enemy?",
    "data": {
      "path": "World/Playr",
      "suggestions": [
        "World/Player",
        "World/Player/Camera",
        "World/Player/Sprite",
        "World",
        "World/Enemy"
      ]
    }
  }
}
```

## Scene targeting

Tools that work on an open scene (`get_scene_tree`, `add_scene_instance`, `save_scene` and the [node tools](Node.md)) take an optional `scene`:

- Without `scene`, the tool works on the scene currently edited.
- A `scene` that is open in another tab is switched to; the result has `"scene_switched": true`.
- A `scene` that is not open is opened first; the result has `"scene_opened": true`.
- Without `scene` and with no scene open, the tool fails with `no_scene_open`:

```json
{
  "error": {
    "code": "no_scene_open",
    "message": "No scene is open in the editor.",
    "hint": "Open one with open_scene, create one with create_scene, or pass scene: \"res://...\"."
  }
}
```

`scene` is a `res://` path of a `.tscn`, `.scn` or `.escn` file. A scene with missing dependencies or a file that does not parse is `invalid_params` naming the cause, before the editor is asked to open it, so the editor never shows its own error dialogs (see [open_scene](#open_scene)).

`play_scene` with mode `"current"` also needs an open, saved scene.

## Results of changes

Tools that change a scene in the editor without saving it (`add_scene_instance` and the [node tools](Node.md)) add the same three fields to their result:

| Field | Meaning |
|---|---|
| `scene` | The `res://` path of the changed scene, or `null` for a scene that was never saved. |
| `unsaved` | Always `true`: the change is in the editor, not on disk yet. Save it with `save_scene`. |
| `undo_action` | The name of the step in the editor's undo history, as Edit > Undo shows it. |

## Undo

Each change is one step in the editor's undo history of that scene, so Ctrl+Z in the editor (or the editor's undo) takes it back in one go, and redo applies it again. Undoing back to the last save clears the scene's unsaved mark, as with the editor's own edits. A call that fails changes nothing and adds no step.

Example: `add_scene_instance` adds one step, `"Add instance of enemy.tscn"`. After an undo the history is:

```json
{
  "done": true,
  "action": "Add instance of enemy.tscn",
  "history": {
    "history_count": 1,
    "current_action": "",
    "current_index": -1,
    "has_undo": false,
    "has_redo": true
  },
  "unsaved": false
}
```

(`internal.undo` and `internal.redo` are test-only methods that run the editor's undo and redo; they are not MCP tools.)

## Dialogs

A headless or unattended editor cannot answer dialogs, so the scene tools avoid every editor dialog they could cause: files are checked before they are opened, scenes are saved without the file dialog, and `play_scene` never lets the editor ask where to save a new scene. If a dialog appears anyway, the tool closes it and fails with `editor_busy`, with the dialog's title and text in `data.dialogs`.

## `get_scene_tree`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Returns the node tree of an open scene as the editor has it, including unsaved changes.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | Scene to read; see [scene targeting](#scene-targeting). |
| `root` | string | `"."` | Node to start from; see [node paths](#node-paths). |
| `max_depth` | integer, 1 to 64 | 8 | Levels to list, counting the start node as 1. |
| `max_nodes` | integer, 1 to 5000 | 500 | Most nodes to return. |
| `include_properties` | string[], at most 100 | | Properties to read on every node that has them. A node without the property leaves it out. |

### Result

`{"scene", "unsaved", "root", "total_nodes", "returned_nodes", "truncated"}` plus the targeting flags. `total_nodes` counts every node of the scene below `root`, including those `max_depth` and `max_nodes` leave out; `truncated` is true when any node was left out.

A node:

| Field | When | Meaning |
|---|---|---|
| `name`, `type`, `path` | always | Node name, engine class, [node path](#node-paths). |
| `script` | the node has a script | The script's `res://` path. |
| `instance` | an instanced sub-scene | The scene file it instances. |
| `inherits` | the root of an inherited scene | The base scene. |
| `groups` | it has groups saved in this scene | Group names. Groups that come from the instanced or base scene are not repeated. |
| `unique_name` | it has a unique name | `true`: address it as `%Name`. |
| `children` | always | Child nodes, in order. |
| `children_omitted` | children were left out | How many, because of `max_depth` or `max_nodes`. |
| `instance_children` | an instanced sub-scene without editable children | Its child count; those children are not listed, as in the Scene dock. |
| `properties` | `include_properties` was given | The values, in the [value encoding](Values.md). |

Nodes are collected breadth-first: a small `max_nodes` keeps the top levels of the tree and cuts the deep ones.

### Examples

`{"scene": "res://scene_fixture/level.tscn"}`, with the scene not open yet:

```json
{
  "scene": "res://scene_fixture/level.tscn",
  "unsaved": false,
  "root": {
    "name": "Level",
    "type": "Node2D",
    "path": ".",
    "children": [
      {
        "name": "World",
        "type": "Node2D",
        "path": "World",
        "children": [
          {
            "name": "Player",
            "type": "Node2D",
            "path": "World/Player",
            "script": "res://scripts/player.gd",
            "groups": [
              "players"
            ],
            "children": [
              {
                "name": "Sprite",
                "type": "Sprite2D",
                "path": "World/Player/Sprite",
                "children": []
              },
              {
                "name": "Camera",
                "type": "Camera2D",
                "path": "World/Player/Camera",
                "children": []
              }
            ]
          },
          {
            "name": "Enemy",
            "type": "Node2D",
            "path": "World/Enemy",
            "script": "res://scene_fixture/enemy.gd",
            "instance": "res://scene_fixture/enemy.tscn",
            "groups": [
              "enemies"
            ],
            "children": [],
            "instance_children": 2
          },
          {
            "name": "EditableEnemy",
            "type": "Node2D",
            "path": "World/EditableEnemy",
            "script": "res://scene_fixture/enemy.gd",
            "instance": "res://scene_fixture/enemy.tscn",
            "children": [
              {
                "name": "Body",
                "type": "Sprite2D",
                "path": "World/EditableEnemy/Body",
                "children": []
              },
              {
                "name": "Hitbox",
                "type": "Area2D",
                "path": "World/EditableEnemy/Hitbox",
                "children": [
                  {
                    "name": "Shape",
                    "type": "CollisionShape2D",
                    "path": "World/EditableEnemy/Hitbox/Shape",
                    "children": []
                  }
                ]
              }
            ]
          }
        ]
      },
      {
        "name": "UI",
        "type": "CanvasLayer",
        "path": "UI",
        "children": [
          {
            "name": "ScoreLabel",
            "type": "Label",
            "path": "UI/ScoreLabel",
            "unique_name": true,
            "children": []
          }
        ]
      }
    ]
  },
  "total_nodes": 12,
  "returned_nodes": 12,
  "truncated": false,
  "scene_opened": true
}
```

A subtree with two levels and a property (`{"root": "World", "max_depth": 2, "include_properties": ["position"]}`):

```json
{
  "scene": "res://scene_fixture/level.tscn",
  "unsaved": false,
  "root": {
    "name": "World",
    "type": "Node2D",
    "path": "World",
    "properties": {
      "position": "Vector2(0, 0)"
    },
    "children": [
      {
        "name": "Player",
        "type": "Node2D",
        "path": "World/Player",
        "script": "res://scripts/player.gd",
        "groups": [
          "players"
        ],
        "properties": {
          "position": "Vector2(10, 20)"
        },
        "children": [],
        "children_omitted": 2
      },
      {
        "name": "Enemy",
        "type": "Node2D",
        "path": "World/Enemy",
        "script": "res://scene_fixture/enemy.gd",
        "instance": "res://scene_fixture/enemy.tscn",
        "groups": [
          "enemies"
        ],
        "properties": {
          "position": "Vector2(100, 0)"
        },
        "children": [],
        "instance_children": 2
      },
      {
        "name": "EditableEnemy",
        "type": "Node2D",
        "path": "World/EditableEnemy",
        "script": "res://scene_fixture/enemy.gd",
        "instance": "res://scene_fixture/enemy.tscn",
        "properties": {
          "position": "Vector2(0, 0)"
        },
        "children": [],
        "children_omitted": 2
      }
    ]
  },
  "total_nodes": 9,
  "returned_nodes": 4,
  "truncated": true
}
```

`{"max_nodes": 4}` keeps the first two levels:

```json
{
  "scene": "res://scene_fixture/level.tscn",
  "unsaved": false,
  "root": {
    "name": "Level",
    "type": "Node2D",
    "path": ".",
    "children": [
      {
        "name": "World",
        "type": "Node2D",
        "path": "World",
        "children": [
          {
            "name": "Player",
            "type": "Node2D",
            "path": "World/Player",
            "script": "res://scripts/player.gd",
            "groups": [
              "players"
            ],
            "children": [],
            "children_omitted": 2
          }
        ],
        "children_omitted": 2
      },
      {
        "name": "UI",
        "type": "CanvasLayer",
        "path": "UI",
        "children": [],
        "children_omitted": 1
      }
    ]
  },
  "total_nodes": 12,
  "returned_nodes": 4,
  "truncated": true
}
```

A unique name (`{"root": "%ScoreLabel"}`):

```json
{
  "scene": "res://scene_fixture/level.tscn",
  "unsaved": false,
  "root": {
    "name": "ScoreLabel",
    "type": "Label",
    "path": "UI/ScoreLabel",
    "unique_name": true,
    "children": []
  },
  "total_nodes": 1,
  "returned_nodes": 1,
  "truncated": false
}
```

An inherited scene (`{"scene": "res://scene_fixture/boss.tscn"}`):

```json
{
  "scene": "res://scene_fixture/boss.tscn",
  "unsaved": false,
  "root": {
    "name": "Boss",
    "type": "Node2D",
    "path": ".",
    "script": "res://scene_fixture/enemy.gd",
    "inherits": "res://scene_fixture/enemy.tscn",
    "children": [
      {
        "name": "Body",
        "type": "Sprite2D",
        "path": "Body",
        "children": []
      },
      {
        "name": "Hitbox",
        "type": "Area2D",
        "path": "Hitbox",
        "children": [
          {
            "name": "Shape",
            "type": "CollisionShape2D",
            "path": "Hitbox/Shape",
            "children": []
          }
        ]
      },
      {
        "name": "Crown",
        "type": "Sprite2D",
        "path": "Crown",
        "children": []
      }
    ]
  },
  "total_nodes": 5,
  "returned_nodes": 5,
  "truncated": false,
  "scene_opened": true
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | A limit out of range; an absolute node path; a node inside a sub-scene without editable children; `scene` is not a scene file, is outside `res://`, has missing dependencies or does not parse. |
| `not_found` | `root` does not resolve (`data.suggestions` has close node paths); `scene` does not exist (`data.suggestions` has close file paths). |
| `no_scene_open` | No `scene` given and none is open. |
| `editor_busy` | An editor dialog appeared while opening the scene. |

## `get_scene_file_content`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Returns the text of a `.tscn` or `.escn` file as it is on disk. Use `get_scene_tree` for what the editor has, including unsaved changes.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | A `.tscn` or `.escn` file. |
| `max_bytes` | integer, 1024 to 2097152 | 262144 | Most bytes of `content` to return. |

### Result

| Field | Type | Description |
|---|---|---|
| `path` | string | The `res://` path. |
| `content` | string | The file text, cut at a line boundary when the file is larger than `max_bytes`. |
| `size` | integer | Size of the whole file in bytes. |
| `lines` | integer | Lines in `content`. |
| `truncated` | boolean | True when `content` is not the whole file. |
| `format_version` | integer or null | `format=` of the `[gd_scene]` header. |
| `uid` | string | The header's `uid://`, when it has one. |
| `open_with_unsaved_changes` | `true` | Present when the scene is open in the editor with changes not saved yet, so the file is behind the editor. |

### Example

`{"path": "res://scene_fixture/enemy.tscn"}`:

```json
{
  "path": "res://scene_fixture/enemy.tscn",
  "content": "[gd_scene format=3 uid=\"uid://cmcpsfenemy01\"]\n\n[ext_resource type=\"Script\" path=\"res://scene_fixture/enemy.gd\" id=\"1_enemy\"]\n\n[node name=\"Enemy\" type=\"Node2D\" groups=[\"mobs\"]]\nscript = ExtResource(\"1_enemy\")\n\n[node name=\"Body\" type=\"Sprite2D\" parent=\".\"]\n\n[node name=\"Hitbox\" type=\"Area2D\" parent=\".\"]\n\n[node name=\"Shape\" type=\"CollisionShape2D\" parent=\"Hitbox\"]\n",
  "size": 363,
  "lines": 12,
  "truncated": false,
  "format_version": 3,
  "uid": "uid://cmcpsfenemy01"
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Not a `.tscn` or `.escn` file (a binary `.scn` names `get_scene_tree` in the hint); outside `res://`; `max_bytes` out of range. |
| `not_found` | The file does not exist; `data.suggestions` lists similar paths. |

## `get_scene_exports`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Lists the `@export` variables of every scripted node in a scene file. It reads the saved file and the scripts' declarations; the scene is not opened and not instanced, so no script code (not even a `@tool` script's) runs.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | A scene file (`.tscn`, `.scn`, `.escn`). |

### Result

`{"path", "nodes"}`. `nodes` lists, in scene order, every node of the scene that has a script with exported variables: `{"path", "type", "script", "exports"}`. Nodes inside instanced sub-scenes are not listed; the sub-scene's root is, with the values this scene gives it. A scene without such nodes returns `"nodes": []`.

An export:

| Field | Meaning |
|---|---|
| `name`, `type` | Property name and type (the class name for objects, for example `Texture2D`). |
| `value` | The value in this scene. |
| `default` | The script's default. |
| `overridden` | True when this scene file (or, for an inherited scene, its base) sets the value. |
| `hint`, `hint_string` | The export hint, for example `range` with `"0.0,5.0,0.5"`, `enum` with `"Grunt:0,Archer:1,Brute:2"`, `resource_type`. Left out when there is none. |
| `group` | The `@export_category`, `@export_group` and `@export_subgroup` the variable is under, joined with `/`. Left out when there is none. |

### Examples

`{"path": "res://scene_fixture/exports.tscn"}`, a scene with an instanced enemy that changes `health` and `look_tint`, and a node whose material is a resource file:

```json
{
  "path": "res://scene_fixture/exports.tscn",
  "nodes": [
    {
      "path": "Grunt",
      "type": "Node2D",
      "script": "res://scene_fixture/enemy.gd",
      "exports": [
        {
          "name": "health",
          "type": "int",
          "value": 25,
          "default": 10,
          "overridden": true
        },
        {
          "name": "kind",
          "type": "int",
          "value": 0,
          "default": 0,
          "overridden": false,
          "hint": "enum",
          "hint_string": "Grunt:0,Archer:1,Brute:2"
        },
        {
          "name": "attack_speed",
          "type": "float",
          "value": 1.5,
          "default": 1.5,
          "overridden": false,
          "hint": "range",
          "hint_string": "0.0,5.0,0.5",
          "group": "Combat"
        },
        {
          "name": "look_tint",
          "type": "Color",
          "value": "Color(1, 0, 0, 1)",
          "default": "Color(1, 1, 1, 1)",
          "overridden": true,
          "group": "Combat/Looks"
        },
        {
          "name": "look_texture",
          "type": "Texture2D",
          "value": null,
          "default": null,
          "overridden": false,
          "hint": "resource_type",
          "hint_string": "Texture2D",
          "group": "Combat/Looks"
        },
        {
          "name": "look_scale",
          "type": "float",
          "value": 1,
          "default": 1,
          "overridden": false,
          "group": "Combat/Looks/Extra"
        }
      ]
    },
    {
      "path": "Holder",
      "type": "Node",
      "script": "res://scene_fixture/holder.gd",
      "exports": [
        {
          "name": "material",
          "type": "StandardMaterial3D",
          "value": {
            "$resource": "res://resources/materials/red.tres",
            "class": "StandardMaterial3D"
          },
          "default": null,
          "overridden": true,
          "hint": "resource_type",
          "hint_string": "StandardMaterial3D"
        },
        {
          "name": "label",
          "type": "String",
          "value": "hello",
          "default": "hello",
          "overridden": false
        }
      ]
    }
  ]
}
```

An inherited scene reads through its base (`{"path": "res://scene_fixture/boss.tscn"}`):

```json
{
  "path": "res://scene_fixture/boss.tscn",
  "nodes": [
    {
      "path": ".",
      "type": "Node2D",
      "script": "res://scene_fixture/enemy.gd",
      "exports": [
        {
          "name": "health",
          "type": "int",
          "value": 50,
          "default": 10,
          "overridden": true
        },
        {
          "name": "kind",
          "type": "int",
          "value": 2,
          "default": 0,
          "overridden": true,
          "hint": "enum",
          "hint_string": "Grunt:0,Archer:1,Brute:2"
        },
        {
          "name": "attack_speed",
          "type": "float",
          "value": 1.5,
          "default": 1.5,
          "overridden": false,
          "hint": "range",
          "hint_string": "0.0,5.0,0.5",
          "group": "Combat"
        },
        {
          "name": "look_tint",
          "type": "Color",
          "value": "Color(1, 1, 1, 1)",
          "default": "Color(1, 1, 1, 1)",
          "overridden": false,
          "group": "Combat/Looks"
        },
        {
          "name": "look_texture",
          "type": "Texture2D",
          "value": {
            "$resource": "res://icon.svg",
            "class": "CompressedTexture2D"
          },
          "default": null,
          "overridden": true,
          "hint": "resource_type",
          "hint_string": "Texture2D",
          "group": "Combat/Looks"
        },
        {
          "name": "look_scale",
          "type": "float",
          "value": 1,
          "default": 1,
          "overridden": false,
          "group": "Combat/Looks/Extra"
        }
      ]
    }
  ]
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Not a scene file; outside `res://`; missing dependencies (`data.missing_dependencies`); the file does not parse. |
| `not_found` | The file does not exist. |

## `create_scene`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Creates and saves a new scene and, by default, opens it. The file gets a UID and is known to the editor at once (`search_files`, `project_path_to_uid` and `uid_to_project_path` find it).

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | Where to save; must end in `.tscn`. Missing folders are created. |
| `root_type` | string | | Engine class of the root: instantiable, inheriting `Node`, not editor-only. |
| `inherits` | string | | Scene to inherit from, instead of `root_type`. |
| `root_name` | string | the file name in PascalCase | Name of the root node (`level_two.tscn` gives `LevelTwo`). |
| `open` | boolean | true | Open the new scene in the editor. |
| `overwrite` | boolean | false | Replace an existing file. A replaced scene that is open is reloaded; the file keeps its UID. |

Exactly one of `root_type` and `inherits` is required.

### Result

`{"path", "uid", "root": {"name", "type"}, "opened", "overwritten"}`.

### Examples

`{"path": "res://scenes/arena.tscn", "root_type": "Node3D"}`:

```json
{
  "path": "res://scenes/arena.tscn",
  "uid": "uid://d1o4nxspdwcwv",
  "root": {
    "name": "Arena",
    "type": "Node3D"
  },
  "opened": true,
  "overwritten": false
}
```

An inherited scene (`{"path": "res://scenes/elite_enemy.tscn", "inherits": "res://scene_fixture/enemy.tscn", "open": false}`):

```json
{
  "path": "res://scenes/elite_enemy.tscn",
  "uid": "uid://c5ertibj3pvuo",
  "root": {
    "name": "EliteEnemy",
    "type": "Node2D"
  },
  "opened": false,
  "overwritten": false
}
```

The file it wrote:

```ini
[gd_scene format=3 uid="uid://c5ertibj3pvuo"]

[ext_resource type="PackedScene" uid="uid://cmcpsfenemy01" path="res://scene_fixture/enemy.tscn" id="1_base"]

[node name="EliteEnemy" instance=ExtResource("1_base")]
```

An unknown class (`{"path": "res://scenes/x.tscn", "root_type": "Nod2D"}`):

```json
{
  "error": {
    "code": "invalid_params",
    "message": "root_type must be an instantiable Node class: there is no engine class named Nod2D.",
    "hint": "Did you mean Node2D, Node, Node3D, XRNode3D, GraphNode?",
    "data": {
      "root_type": "Nod2D",
      "suggestions": [
        "Node2D",
        "Node",
        "Node3D",
        "XRNode3D",
        "GraphNode"
      ]
    }
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Not exactly one of `root_type` and `inherits`; the class is unknown (with `data.suggestions`), abstract, not a `Node` or editor-only; `root_name` is not a valid node name; `path` does not end in `.tscn` or is not a write target; the base scene is the file itself, has missing dependencies or does not parse. |
| `not_found` | The base scene does not exist. |
| `already_exists` | The file exists and `overwrite` is false. |

## `open_scene`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Opens a scene in the editor, or switches to its tab when it is already open, and returns once it is the current scene.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | A scene file. |

### Result

`{"path", "root": {"name", "type"}, "already_open", "open_scenes", "node_count"}`. `open_scenes` lists the paths of all open scenes in tab order; `node_count` counts the scene's nodes.

### Examples

`{"path": "res://scene_fixture/level.tscn"}`, already open in a tab:

```json
{
  "path": "res://scene_fixture/level.tscn",
  "root": {
    "name": "Level",
    "type": "Node2D"
  },
  "already_open": true,
  "open_scenes": [
    "res://main.tscn",
    "res://scene_fixture/level.tscn",
    "res://scene_fixture/boss.tscn",
    "res://scenes/arena.tscn"
  ],
  "node_count": 12
}
```

The editor would show a dependency dialog for a scene with a missing file and an error dialog for a file that does not parse. `open_scene` checks first and reports the cause instead:

```json
{
  "error": {
    "code": "invalid_params",
    "message": "res://scene_fixture/missing_dep.tscn has missing dependencies: res://scene_fixture/does_not_exist.png.",
    "hint": "Restore the missing files or fix the paths in the scene file; the editor would only show a dependency error dialog.",
    "data": {
      "path": "res://scene_fixture/missing_dep.tscn",
      "missing_dependencies": [
        "res://scene_fixture/does_not_exist.png"
      ]
    }
  }
}
```

```json
{
  "error": {
    "code": "invalid_params",
    "message": "res://scene_fixture/broken.tscn could not be loaded: res://scene_fixture/broken.tscn:1 - Parse Error: Expected '['.",
    "hint": "Read the file with get_scene_file_content to see what is wrong with it.",
    "data": {
      "path": "res://scene_fixture/broken.tscn",
      "errors": [
        "res://scene_fixture/broken.tscn:1 - Parse Error: Expected '['.",
        "Failed loading resource: res://scene_fixture/broken.tscn.",
        "Error loading resource: 'res://scene_fixture/broken.tscn'."
      ]
    }
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Not a scene file; outside `res://`; missing dependencies; the file does not parse. |
| `not_found` | The file does not exist; `data.suggestions` lists similar paths. |
| `editor_busy` | An editor dialog appeared; it was closed, and `data.dialogs` has its title and text. |

## `save_scene`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Saves an open scene through the editor, without a dialog, and clears its unsaved mark.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | Scene to save; see [scene targeting](#scene-targeting). |
| `save_as` | string | | Save to this new path (`.tscn` or `.scn`). The editor tab follows the new file, as with Save Scene As. |
| `overwrite` | boolean | false | With `save_as`: replace an existing file. |

A scene that was never saved needs `save_as`.

### Result

`{"path", "saved": true, "was_unsaved", "saved_as"?}` plus the targeting flags. `path` is where the scene was saved; `was_unsaved` tells whether it had unsaved changes.

### Examples

`{}` after an `add_scene_instance`:

```json
{
  "path": "res://scene_fixture/level.tscn",
  "saved": true,
  "was_unsaved": true
}
```

`{"save_as": "res://scenes/level_copy.tscn"}`:

```json
{
  "path": "res://scenes/level_copy.tscn",
  "saved": true,
  "was_unsaved": false,
  "saved_as": "res://scenes/level_copy.tscn"
}
```

A path that is open in another tab (`{"save_as": "res://scene_fixture/boss.tscn"}`):

```json
{
  "error": {
    "code": "invalid_params",
    "message": "res://scene_fixture/boss.tscn is open in another editor tab.",
    "hint": "Choose another path; saving over a scene that is open would leave two tabs for one file."
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | `save_as` does not end in `.tscn` or `.scn`, is not a write target, or is open in another tab; a never-saved scene without `save_as`. |
| `already_exists` | `save_as` exists and `overwrite` is false. |
| `no_scene_open` | No `scene` given and none is open. |
| `editor_busy` | An editor dialog appeared while saving. |

## `add_scene_instance`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Adds an instance of a scene file as a child of a node in the edited scene, as one [undo](#undo) step. The scene is marked unsaved; save it with `save_scene`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | the current scene | Scene to change; see [scene targeting](#scene-targeting). |
| `instance` | string, required | | Scene file to instance. |
| `parent` | string | `"."` | Node to add the instance under; see [node paths](#node-paths). It may be an instance root, or a node under editable children. |
| `name` | string | the instanced scene's root name | Name of the new node. A name a sibling already has gets a number (`Enemy2`), as in the editor. |
| `properties` | object | | Properties to set on the instance root, parsed for each property's type (see [Values](Values.md)). |
| `index` | integer ≥ 0 | last | Position among the parent's children (0 to the child count). |

All properties are checked before anything changes: an unknown property or a value that does not parse fails the call with nothing added.

### Result

`{"path", "name", "type", "instance", "parent", "index"}` plus the [change fields](#results-of-changes) and the targeting flags.

### Examples

`{"instance": "res://scene_fixture/enemy.tscn", "parent": "World", "properties": {"health": 33, "position": [5, 6]}}`, in `level.tscn`, which already has a node named `Enemy` under `World`:

```json
{
  "path": "World/Enemy2",
  "name": "Enemy2",
  "type": "Node2D",
  "instance": "res://scene_fixture/enemy.tscn",
  "parent": "World",
  "index": 3,
  "scene": "res://scene_fixture/level.tscn",
  "unsaved": true,
  "undo_action": "Add instance of enemy.tscn"
}
```

After `save_scene`, the file has a `[node name="Enemy2" parent="World" ... instance=ExtResource(...)]` section with `position = Vector2(5, 6)` and `health = 33` under it.

A typo in a property:

```json
{
  "error": {
    "code": "invalid_params",
    "message": "Node2D has no property healht.",
    "hint": "Did you mean health? Nothing was changed.",
    "data": {
      "property": "healht",
      "suggestions": [
        "health"
      ]
    }
  }
}
```

A scene cannot contain itself, directly or through the scenes it instances or inherits:

```json
{
  "error": {
    "code": "invalid_params",
    "message": "A scene cannot be instanced into itself (res://scene_fixture/level.tscn).",
    "hint": "Instance another scene, or create a new scene that instances this one."
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | The instance would contain the scene (`data.chain` shows how); an unknown property (with `data.suggestions`) or a value that does not parse; `name` is not a valid node name; `index` out of range; `parent` is absolute or inside a sub-scene without editable children; `instance` is not a scene, has missing dependencies or does not parse. |
| `not_found` | `parent` or `instance` does not exist. |
| `no_scene_open` | No `scene` given and none is open. |

## `delete_scene`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Deletes a scene file. By default the file goes to the system trash (macOS Trash, Windows Recycle Bin, the freedesktop trash on Linux), so it can be restored; `permanent: true` deletes it for good. If the trash is not available, the file is kept and the call fails with a hint to pass `permanent: true`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `path` | string, required | | The scene file; it must be a write target. |
| `force` | boolean | false | Delete even if it is the main scene, other files depend on it, or it is open with unsaved changes. |
| `permanent` | boolean | false | Delete without the trash. |

Before deleting, the tool looks for files that depend on the scene: scenes, resources and scripts that reference its path or UID, and `project.godot` when an autoload uses it. The main scene and a scene with dependents are refused unless `force` is true. An open scene is closed first (unsaved changes refuse the call unless `force` is true); the previously current scene stays current. The editor's file system and UID table are updated.

### Result

`{"path", "deleted": true, "trashed", "was_open", "dependents"}`. `trashed` is true when the file went to the trash; `dependents` lists the files that depended on it (non-empty only with `force`).

### Examples

`{"path": "res://scenes/arena.tscn", "permanent": true}`, with the scene open:

```json
{
  "path": "res://scenes/arena.tscn",
  "deleted": true,
  "trashed": false,
  "was_open": true,
  "dependents": []
}
```

A scene other scenes use (`{"path": "res://scene_fixture/enemy.tscn"}`):

```json
{
  "error": {
    "code": "invalid_params",
    "message": "res://scene_fixture/enemy.tscn was not deleted: 5 file(s) depend on it: res://scenes/elite_enemy.tscn, res://scenes/level_copy.tscn, res://scene_fixture/boss.tscn, res://scene_fixture/exports.tscn, res://scene_fixture/level.tscn.",
    "hint": "Pass force: true to delete it anyway; the dependents will then have a missing dependency.",
    "data": {
      "path": "res://scene_fixture/enemy.tscn",
      "main_scene": false,
      "dependents": [
        "res://scenes/elite_enemy.tscn",
        "res://scenes/level_copy.tscn",
        "res://scene_fixture/boss.tscn",
        "res://scene_fixture/exports.tscn",
        "res://scene_fixture/level.tscn"
      ]
    }
  }
}
```

The main scene (`{"path": "res://main.tscn"}`):

```json
{
  "error": {
    "code": "invalid_params",
    "message": "res://main.tscn was not deleted: it is the project's main scene.",
    "hint": "Pass force: true to delete it anyway; the dependents will then have a missing dependency.",
    "data": {
      "path": "res://main.tscn",
      "main_scene": true,
      "dependents": []
    }
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | The main scene, dependents or unsaved changes without `force`; not a scene file; not a write target. |
| `not_found` | The file does not exist. |
| `internal` | The trash is not available (`data.trash_available: false`) or the file could not be deleted. |

## `play_scene`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Runs the game from the editor, as the Run buttons do, and returns once the game has started and connected to the editor's debugger, after watching its first second. When the project has the game bridge autoload, it also waits (up to 5 s) for the bridge to greet the editor, so the runtime tools answer at once.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `mode` | `"main"`, `"current"`, `"custom"` | `"main"` | The project's main scene, the scene being edited, or `path`. |
| `path` | string | | The scene for mode `"custom"`; not allowed with the other modes. |
| `restart` | boolean | false | Stop a running game first instead of failing with `already_playing`. |
| `timeout_seconds` | integer, 1 to 120 | 30 | How long to wait for the game to connect. A game that does not connect in time is stopped. |

Unsaved scenes: when the editor setting `run/auto_save/save_before_running` is on (the default), open scenes with unsaved changes are saved first and listed in `saved_before_play`. When it is off they are not saved, the game runs the files on disk, and `not_saved` lists them. A scene that was never saved is not saved either way, and mode `"current"` refuses it (save it with `save_scene` and `save_as`): the editor would ask for a file name in a dialog.

The game is an ordinary Godot process started by the editor with the project's run arguments (`editor/run/main_run_args`). To run games without a window, for example on a server or in tests, set that project setting to `--headless`.

### Result

| Field | When | Meaning |
|---|---|---|
| `playing` | always | Whether the game is running now. |
| `mode`, `scene` | always | The mode and the `res://` path of the scene played. |
| `pid` | the game runs and its process was found | The game's process id. |
| `restarted` | always | True when a running game was stopped first. |
| `saved_before_play` | always | Scenes saved before the game started. |
| `not_saved` | scenes had unsaved changes that were not saved | Their paths. |
| `exited_early` | the game ended within the first second | `true`. |
| `stopped_at_error` | the game hit a script error | `true`: the game is paused in the debugger and still running. Stop it with `stop_scene`. |
| `errors` | the game reported errors or warnings | `{"kind", "message", "file"?, "line"?}`, from the debugger's Errors tab. An error sent in the last frames before the game quits can be missing. |

### Examples

`{}`:

```json
{
  "playing": true,
  "mode": "main",
  "scene": "res://main.tscn",
  "restarted": false,
  "saved_before_play": [],
  "pid": 30471
}
```

A scene whose script fails in `_ready` (`{"mode": "custom", "path": "res://scene_fixture/startup_error.tscn"}`):

```json
{
  "playing": true,
  "mode": "custom",
  "scene": "res://scene_fixture/startup_error.tscn",
  "restarted": false,
  "saved_before_play": [],
  "pid": 30486,
  "stopped_at_error": true,
  "errors": [
    {
      "kind": "error",
      "message": "_ready: Cannot call method 'call' on a null value.",
      "file": "res://scene_fixture/startup_error.gd",
      "line": 8
    }
  ]
}
```

A scene that reports an error and quits (`{"mode": "custom", "path": "res://scene_fixture/quits_early.tscn"}`):

```json
{
  "playing": false,
  "mode": "custom",
  "scene": "res://scene_fixture/quits_early.tscn",
  "restarted": false,
  "saved_before_play": [],
  "exited_early": true,
  "errors": [
    {
      "kind": "error",
      "message": "quits_early.gd:8 @ _ready(): fixture game quits early",
      "file": "res://scene_fixture/quits_early.gd",
      "line": 8
    }
  ]
}
```

A second call while the game runs:

```json
{
  "error": {
    "code": "already_playing",
    "message": "A game is already running (res://main.tscn).",
    "hint": "Stop it with stop_scene, or pass restart: true to stop it and start again.",
    "data": {
      "playing_scene": "res://main.tscn"
    }
  }
}
```

### Errors

| Code | When |
|---|---|
| `invalid_params` | Mode `"main"` and the project has no main scene; `path` missing with `"custom"` or given with another mode; mode `"current"` with a never-saved scene; the scene is not a scene file, has missing dependencies or does not parse. |
| `not_found` | The scene file does not exist. |
| `already_playing` | A game is running and `restart` is false; `data.playing_scene` names it. |
| `no_scene_open` | Mode `"current"` and no scene is open. |
| `timeout` | The game did not connect within `timeout_seconds`; it was stopped. |
| `unsupported_version` | Godot 4.5 on macOS, an editor executable inside a `.app` bundle and `--headless` in `editor/run/main_run_args` (`data`: `{"needed": "4.6", "executable"}`). Godot 4.5 starts a game from a bundled editor through Launch Services, and a headless game started that way never reports to the editor, so it would time out. Use Godot 4.6 or newer, a copy of the executable outside the bundle, or run arguments without `--headless`. |

## `stop_scene`

Toolset `scene`, status `stable`, needs Godot 4.5 or newer.

Stops the game started from the editor and returns once its process has ended and the editor's debugger has closed its session (so a `play_scene` right after it is not stopped by that). A game paused at a script error is stopped too. Calling it with no game running is not an error.

### Parameters

None.

### Result

`{"was_playing", "stopped": true}`:

```json
{
  "was_playing": true,
  "stopped": true
}
```

With no game running:

```json
{
  "was_playing": false,
  "stopped": true
}
```

### Errors

| Code | When |
|---|---|
| `timeout` | The game process did not end within 10 seconds. |
