# Physics

Collision shapes fitted to what a body shows, collision layers and their names, ray and shape casts, body types and their settings, and a collision report for the editor or the running game. All are in the `physics` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`setup_collision`](#setup_collision) | stable | A collision shape sized to a visual, with its scale and offset. |
| [`set_physics_layers`](#set_physics_layers) | stable | Layer and mask of nodes by number or name; layer names in the project. |
| [`get_physics_layers`](#get_physics_layers) | stable | Named layers, the nodes on and scanning each, and unused layers. |
| [`add_raycast`](#add_raycast) | stable | A RayCast or ShapeCast, 2D or 3D. |
| [`setup_physics_body`](#setup_physics_body) | stable | Body settings, or a conversion to another body type keeping what fits. |
| [`get_collision_info`](#get_collision_info) | stable | Layers, shapes, pairs and problems, or the running game's contacts and hits. |

Examples are real results from a headless Godot 4.7.2 editor: the physics fixture (`test/fixtures/physics/`, copied to `res://physics/`) and the level of the [worked example](#worked-example).

## Common rules

- **Scene and paths.** Every tool takes `scene` (a `res://` path; default the scene being edited) and node paths relative to the scene root, as the [node tools](Node.md) do.
- **2D or 3D.** The dimension comes from the node (a `CollisionObject2D` or `3D`, the parent of a new ray). Vectors are `[x, y]` in 2D and `[x, y, z]` in 3D.
- **One undo step.** Every scene edit is one step and marks the scene unsaved; the result carries `scene`, `unsaved` and `undo_action` (null when nothing changed). A call that fails changes nothing.
- **Layer lists.** Where a tool takes layers, give an array of layer numbers (1 to 32) and names (as named in the project), for example `["world", 3]`, or `{"add": [...], "remove": [...]}` to change the current bits. An unknown name is refused with `invalid_params` and the named layers. Results give `layer` and `mask` as number lists with `layer_names` and `mask_names` next to them (`""` for an unnamed layer).
- **Layer names are project settings.** They live in `layer_names/2d_physics/layer_N` and `layer_names/3d_physics/layer_N`. Naming is saved to `project.godot` at once and has no undo, as [`set_project_setting`](Project.md#set_project_setting) does; the editor's own Project Settings dialog behaves the same. Godot rewrites the whole `project.godot` when it saves, so lines that only held default values may disappear from the file.

## setup_collision

Adds a collision shape to a body or area (any `CollisionObject2D` or `CollisionObject3D`), sized to a visual.

| Input | Meaning |
|---|---|
| `path` | The body or area that gets the shape. |
| `shape` | `auto` (default), `rectangle`/`box`, `circle`/`sphere`, `capsule`, `cylinder` (3D), `polygon`/`convex`, `concave`/`trimesh`, `segment` (2D), `world_boundary`, `separation_ray`. |
| `fit_to` | The node to measure. Default: the first visual child, else a visual parent, else a visual sibling. |
| `size`, `radius`, `height`, `points` | Explicit sizes; they win over measuring. |
| `name`, `position`, `rotation` | The shape node. `position` defaults to the visual's centre. |
| `replace` | Change the existing shape (the first, or the one called `name`) instead of adding another. |
| `one_way`, `margin`, `disabled` | 2D one-way collision and its margin; the 3D shape margin; a disabled shape. |

Measured visuals: `Sprite2D`, `AnimatedSprite2D` (the current frame), `Polygon2D`, `MeshInstance2D`, `ColorRect`, `TextureRect`, `Panel`, `MeshInstance3D`, `MultiMeshInstance3D` (all instances), CSG shapes (the outermost of a CSG tree), `Sprite3D` and `AnimatedSprite3D`. The visual's scale goes into the shape's size and its offset and rotation into the shape node, so a mesh scaled `(2, 1, 0.5)` gets a box of the scaled size, and a centred sprite gets a centred rectangle. A flat visual (a `Sprite3D`, a quad) gets a box 0.02 deep. `auto` makes a rectangle or box from the bounds; `capsule`, `sphere` and `cylinder` take their radius and height from the bounds too; `convex` and `concave` in 3D use the mesh itself (a convex hull, or its faces: a `ConcavePolygonShape3D` is for static bodies only and `get_collision_info` reports it on a moving body); `polygon` in 2D makes a `CollisionPolygon2D` (build mode solids; `concave` makes it with segments) from `points`, a `Polygon2D`'s outline, or the rectangle of the measured bounds.

Without anything to measure the engine's default size is used, and the result says so with `default_size: true` and a warning. A node that cannot hold shapes is refused with the classes that can.

```json
{"path": "Region/Floor/Body"}
```

```json
{
  "path": "Region/Floor/Body/CollisionShape3D",
  "shape": {"class": "BoxShape3D", "size": "Vector3(20, 0.2, 20)", "margin": 0.03999999910593033},
  "created": true, "replaced": false, "body": "Region/Floor/Body", "warnings": [],
  "fitted_to": {"path": "Region/Floor", "class": "MeshInstance3D", "size": "Vector3(20, 0.2, 20)"},
  "scene": "res://m6b/level3d.tscn", "unsaved": true, "undo_action": "Add collision shape to Body"
}
```

A capsule fitted to a capsule mesh: `{"path": "Player", "shape": "capsule"}` gives `{"class": "CapsuleShape3D", "radius": 0.4, "height": 1.8}` with `fitted_to` `Player/Mesh`.

## set_physics_layers

Sets `collision_layer` (what a node is) and `collision_mask` (what it detects) of bodies, areas, rays, shape casts, `GridMap` and CSG shapes, and names layers. Inputs: `path` or `paths` (up to 200), `layer`, `mask`, and `names`: `{"2d_physics": {"1": "player"}, "3d_physics": {...}}` (`""` or null clears a name). Names are applied first, so the lists in the same call can use them. A `TileMapLayer` keeps its layers in its TileSet's physics layers; it is refused with that hint.

```json
{"path": "Player", "layer": ["player"], "mask": ["world", "pickups", "enemies"]}
```

```json
{
  "nodes": [{"path": "Player", "layer": [2], "layer_names": ["player"], "mask": [1, 3, 4], "mask_names": ["world", "pickups", "enemies"], "changed": true}],
  "scene": "res://m6b/level3d.tscn", "unsaved": true, "undo_action": "Set physics layers of Player"
}
```

Naming only: `{"names": {"3d_physics": {"2": "player"}}}` gives `{"nodes": [], "names_changed": {"3d_physics": [{"layer": 2, "old_name": "", "name": "player"}]}}`.

## get_physics_layers

Lists named and used layers. Inputs: `dimension` (`2d`, `3d`, `both`; default both), `include_usage` (default true: with a scene open, the nodes on and scanning each layer), `include_navigation` (also the 2D and 3D navigation and avoidance layer names).

`problems` names a layer that something scans but nothing in the scene is on, and a layer something is on but nothing in the scene scans. They are hints, not errors: the other side may be in another scene.

```json
{
  "scene": "res://m6b/level3d.tscn",
  "3d": [
    {"layer": 1, "name": "world", "on": ["Region/Floor/Body", "Region/WallA/Body", "Region/WallB/Body"], "scanned_by": ["Region/Floor/Body", "Region/WallA/Body", "Region/WallB/Body", "Player", "Enemy"]},
    {"layer": 2, "name": "player", "on": ["Player"], "scanned_by": ["Pickup"]},
    {"layer": 3, "name": "pickups", "on": ["Pickup"], "scanned_by": ["Player"]},
    {"layer": 4, "name": "enemies", "on": ["Enemy"], "scanned_by": ["Player"]}
  ],
  "problems": []
}
```

## add_raycast

Adds a `RayCast2D`/`3D`, or a `ShapeCast2D`/`3D` with `kind: "shape_cast"`, under `parent`. `target` is a vector relative to the ray, or `{"node": path}` for a node's current position. Other inputs: `name`, `shape` (shape casts: a name or `{type, size?, radius?, height?}`; default a small circle or sphere), `mask` (default layer 1), `collide_with_areas` (false), `collide_with_bodies` (true), `hit_from_inside` (rays, false), `exclude_parent` (true), `enabled` (true), `position`.

```json
{"parent": "Box", "target": [0, -2, 0]}
```

```json
{"path": "Box/RayCast3D", "class": "RayCast3D", "target_position": "Vector3(0, -2, 0)", "mask": [1], "mask_names": [""], "created": true, "scene": "res://physics/world3d.tscn", "unsaved": true, "undo_action": "Add RayCast3D"}
```

## setup_physics_body

Configures a body or area, or converts a node to another body type with `type`: `static`, `rigid`, `character`, `animatable` or `area` (2D or 3D from the node; a plain `Node2D`/`Node3D` can be converted too, and a visual node is [wrapped](#wrapping-a-visual) in a new body).

Converting a body, an area or a plain `Node2D`/`Node3D` replaces the node in one undo step and keeps:

- its name, so NodePaths, `%Unique` names and animation tracks keep working;
- its children, groups and metadata;
- every stored property both classes have (transform, layers, damping, ...);
- its script, when the script's base class fits the new class (otherwise the script is listed in `not_kept`);
- signal connections from and to it.

`kept` lists what carried over and `not_kept` what did not (for example `physics_material_override` going to an area). A scene root and nodes of instanced scenes are not converted; the error says to change the root in its own scene or to make the instance local.

### Wrapping a visual

A visual node is not replaced but wrapped, so it stays visible: `MeshInstance3D`, CSG shapes (the outermost of a CSG tree; a part inside one is refused), `Sprite3D`, `AnimatedSprite3D`, `MultiMeshInstance3D`, `Label3D` and other `GeometryInstance3D`; `Sprite2D`, `AnimatedSprite2D`, `Polygon2D`, `MeshInstance2D`, `MultiMeshInstance2D`. In one undo step:

- A new body of the asked type takes the node's place: its name, its index under the parent, its position and rotation. Never its scale: a scaled body does not collide correctly.
- The visual moves under the body as its first child, renamed after its class (`Crate/MeshInstance3D`), with what is left of its transform: the scale (and any skew), no offset and no rotation.
- `collision` (default `auto`) adds a shape fitted to the visual, as [`setup_collision`](#setup_collision) would, with the scale in the shape's size; a shape name (`sphere`, `capsule`, `convex`, ...) picks the shape, `none` adds none.

What goes where:

| Stays on the visual | Moves to the body |
|---|---|
| script and exported values, metadata | name and place in the tree |
| children (they keep their paths relative to the visual) | position and rotation |
| signal connections, both ways (they belong to the object, whose path changes) | groups (persistent ones) |
| scale | `unique_name_in_owner` (`%Crate` now finds the body) |

References are fixed in the same step:

- A NodePath elsewhere in the scene that pointed at the node (a `RemoteTransform3D`, an exported path) keeps its text and so now reaches the body, which is what moves.
- A NodePath to one of the visual's children follows the child (`../Crate/Tip` becomes `../Crate/MeshInstance3D/Tip`); NodePaths held by the visual and its children are rewritten for their new place.
- Animation tracks of the node stay on the body when the body has the property and it is not `scale` (`Crate:position`, `Crate:visible`); tracks of properties only the visual has (`Crate:cast_shadow`, `Crate:mesh`), of `scale`, method tracks and blend shape tracks follow the visual (`Crate/MeshInstance3D:scale`). Tracks of the visual's children follow them.
- `updated_references` lists what was rewritten; `stale_references` what could not be (tracks in imported or other scenes' animations).

The result has `wrapped: {visual, class, kept: {script, metadata, children, connections, transform}}`, `body: {transform, groups, unique_name}` and `collision` (`{path, shape, fitted_to?, default_size?}` or null) instead of `kept` and `not_kept`. `collision` is refused when nothing is wrapped (use `setup_collision`).

```json
{"path": "Crate", "type": "rigid", "mass": 3}
```

```json
{
  "path": "Crate", "class": "RigidBody3D", "converted_from": "MeshInstance3D",
  "wrapped": {"visual": "Crate/MeshInstance3D", "class": "MeshInstance3D", "kept": {"script": "res://physics/spin.gd", "metadata": 1, "children": 1, "connections": 1, "transform": "Transform3D(2, 0, 0, 0, 1, 0, 0, 0, 0.5, 0, 0, 0)"}},
  "body": {"transform": "Transform3D(0.8660254, 0, -0.5, 0, 1, 0, 0.5, 0, 0.8660254, 0, 3, 0)", "groups": ["props"], "unique_name": true},
  "collision": {"path": "Crate/CollisionShape3D", "shape": {"class": "BoxShape3D", "size": "Vector3(2, 1, 0.5)", "margin": 0.04}, "fitted_to": {"path": "Crate/MeshInstance3D", "class": "MeshInstance3D", "size": "Vector3(2, 1, 0.5)"}},
  "changes": [{"property": "mass", "old_value": null, "value": 3}],
  "updated_references": [{"node": "AnimationPlayer", "property": "animation wobble, track 1"}, "..."],
  "stale_references": [], "warnings": [],
  "scene": "res://physics/wrap.tscn", "unsaved": true, "undo_action": "Wrap Crate in RigidBody3D"
}
```

A plain `Node2D` or `Node3D` (no visual of its own) is converted by replacement as above, keeping its children.

Settings, each refused on a class that does not have it (the error names the classes that do): `mass`, `gravity_scale`, `friction` and `bounce` (a `PhysicsMaterial` is made, or the existing one updated), `linear_damp`, `angular_damp`, `freeze`, `freeze_mode`, `continuous_cd`, `lock_rotation`, `contact_monitor`, `max_contacts`, `can_sleep`, the 3D axis locks, `motion_mode`, `floor_max_angle_degrees`, `floor_snap_length`, `up_direction`, `platform` (`on_leave`, `floor_layers`, `wall_layers`), `sync_to_physics`, the area settings (`monitoring`, `monitorable`, `priority`, `gravity`, `gravity_space_override`, `gravity_direction`, `gravity_point`, `gravity_point_center`, `gravity_point_unit_distance`, the damp overrides), and `properties` for anything else.

```json
{"path": "Orb", "type": "rigid", "mass": 2}
```

```json
{
  "path": "Orb", "class": "RigidBody3D", "converted_from": "Area3D",
  "changes": [{"property": "mass", "old_value": null, "value": 2}],
  "kept": {"name": "Orb", "children": 1, "groups": [], "script": null, "properties": ["transform", "linear_damp", "angular_damp"], "connections_from": 0, "connections_to": 0},
  "not_kept": [],
  "warnings": ["it has no collision shape child, so it collides with nothing"],
  "scene": "res://physics/world3d.tscn", "unsaved": true, "undo_action": "Convert Orb to RigidBody3D"
}
```

## get_collision_info

In the editor: per body, area, ray and shape cast under `path` (default the whole scene), its layers and mask with names, its shapes with sizes, and the engine's configuration warnings as the Scene dock shows them; `pairs`, which listed bodies and areas of the same dimension can detect which (`{a, b, a_detects_b, b_detects_a}`, at most 200); and `problems`: a body without shapes or with every shape disabled, an empty layer and mask, an empty mask, a shape that is not a direct child of a body, a non-uniform scale on a shape node or a `RigidBody3D`, a concave shape on a moving body, a one-way shape under an `Area2D`, a polygon shape in a `CollisionShape2D`.

With `game: true` it reads the running game (needs the [game bridge](Runtime.md)); `path` is then a game node path. Per node, as the class offers: `position`, `layer`, `mask`; areas `overlapping_bodies` and `overlapping_areas`; rigid bodies `linear_velocity`, `sleeping`, `freeze`, `contact_monitor` and `contacts`; character bodies `velocity`, `on_floor`, `on_wall`, `on_ceiling` and the slide collisions; rays `is_colliding`, `collider`, `point` and `normal`, updated for the call; shape casts their collisions. Values the engine only has when a feature is on are not asked for (asking logs an engine error): `contacts` is null without `contact_monitor`, the overlap lists are empty while `monitoring` is off, and a shape cast without a shape is not updated.

```json
{"game": true, "path": "Probe"}
```

```json
{"nodes": [{"path": "Probe", "class": "RayCast3D", "position": "Vector3(3, 2, 0)", "mask": [1], "enabled": true, "is_colliding": true, "collider": "Floor", "point": "Vector3(3, 0.100000024, 0)", "normal": "Vector3(0, 1, 0)"}], "physics_frame": 57, "game": true}
```

An area with a body inside: `{"path": "Sensor", "class": "Area3D", "monitoring": true, "overlapping_bodies": ["Crate"], "overlapping_areas": []}`.

## Worked example

A small 3D level, built with the tools only (the [M6b acceptance test](../../server/test/integration/m6b-acceptance.test.ts); it also has the [navigation](Navigation.md#worked-example) and [audio](Audio.md#worked-example) parts):

1. Name the layers: `set_physics_layers {"names": {"3d_physics": {"1": "world", "2": "player", "3": "pickups", "4": "enemies"}}}`.
2. Floor and walls: `add_mesh_instance` boxes (`20 x 0.2 x 20`, `1 x 2 x 8`, `8 x 2 x 1`), a `StaticBody3D` under each, and `setup_collision {"path": "Region/Floor/Body"}`: each gets a box of the mesh's size.
3. The character: `add_node` a `Node3D` called `Player`, `setup_physics_body {"path": "Player", "type": "character"}`, `attach_script` (gravity and `move_and_slide()`), a capsule mesh, `setup_collision {"path": "Player", "shape": "capsule"}` and `set_physics_layers {"path": "Player", "layer": ["player"], "mask": ["world", "pickups", "enemies"]}`.
4. The pickup: an `Area3D` with a script that sets `picked` on `body_entered`, `setup_collision {"path": "Pickup", "shape": "sphere", "radius": 0.75}` and layer `pickups`, mask `player`.
5. Check: `get_physics_layers` and `get_collision_info` report no problems.
6. Play the scene: `get_collision_info {"game": true, "path": "Player"}` soon reports `on_floor: true` with the character at `y = 1`; after `set_game_node_property {"path": "Player", "property": "global_position", "value": [6, 1, 6]}` the pickup's `picked` turns true and its `overlapping_bodies` is `["Player"]`.

## Tests

`physics` (physics fixture, headless) runs every tool through the edit cycle (one undo step, redo, save and reload, a failed call changing nothing): shapes fitted to a scaled and offset mesh, a CSG wall, a `Sprite3D`, a `MultiMeshInstance3D`, a rotated mesh, 2D sprites, an `AnimatedSprite2D`, a `Polygon2D`, a `MeshInstance2D` and a `ColorRect`, the default size without a visual, every shape type and every refusal; layer names checked in `project.godot`, the open editor and a fresh editor, and restored; conversions in both dimensions keeping children, script, groups, metadata, connections and animation tracks; wraps of a scaled, rotated 3D mesh (with its script, child, groups, unique name, a connection, NodePaths and five kinds of animation track) and of a 2D sprite, with refusals; and the collision report with the Scene dock's warnings. `physics-runtime` builds a level with the tools and runs it headless through physics ticks: a crate falls and rests on the floor, an area sees it and a ray hits the floor; with mismatched layers the crate falls through; a static body converted to rigid falls and its connections still fire; a mesh wrapped in a rigid body falls and rests on the floor and is still drawn by its mesh, its script's connection firing; and reading bodies, areas, rays, shape casts, agents and players whose features are off (no contact monitoring, monitoring off, disabled, no shape, no stream) logs no engine error. `m6b-acceptance` is the worked example in 3D and in 2D.
