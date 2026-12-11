# Navigation

Navigation regions (2D and 3D) with what they bake from, baking with a timeout, navigation agents, navigation layers, and a report of the setup in the editor or of maps, agents and paths in the running game. All are in the `navigation` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`setup_navigation_region`](#setup_navigation_region) | stable | A region with its source geometry and agent settings, baked if wanted. |
| [`bake_navigation_mesh`](#bake_navigation_mesh) | stable | Bakes one or every region, as one undo step. |
| [`setup_navigation_agent`](#setup_navigation_agent) | stable | An agent under the node that moves, and how to move it. |
| [`set_navigation_layers`](#set_navigation_layers) | stable | Navigation layers of regions, agents and links; layer names. |
| [`get_navigation_info`](#get_navigation_info) | stable | Regions, agents, links and problems, or maps, agents and paths in the game. |

Examples are real results from a headless Godot 4.7.2 editor: the navigation fixture (`test/fixtures/navigation/`, copied to `res://navigation/`: `nav3d.tscn` with a floor and a wall in group `navmesh` and an `Enemy`; `nav2d.tscn` with a wall in group `navigation_geometry`) and the level of the [worked example](#worked-example).

## Common rules

- **Scene, paths, undo.** As for the [physics tools](Physics.md#common-rules): `scene`, node paths relative to the root, one undo step per edit with `scene`, `unsaved` and `undo_action` in the result, and a failed call changes nothing.
- **2D or 3D.** From the parent (a `Node2D` or `Node3D`), or `dimension` when the parent is neither.
- **Layer lists** work as in the physics tools: numbers 1 to 32, names from `layer_names/2d_navigation` and `layer_names/3d_navigation`, or `{"add", "remove"}`. Naming is saved at once without undo.

## What a bake uses

- **3D.** The walkable area comes from source geometry. `source.mode` says where: `root_children` (default: the region's children), `group_with_children` (the nodes of `source.group` and their children) or `group_explicit` (only the group's nodes). `source.geometry` says what: `meshes` (visual meshes), `colliders` (static collision shapes) or `both` (default). The agent settings (`agent_radius`, `agent_height`, `agent_max_climb`, `agent_max_slope`) shrink the walkable area so an agent of that size fits; `cell_size` and `cell_height` set the detail.
- **2D.** The walkable area is the region's `outline`; parsed geometry (static colliders, meshes, `Polygon2D`s of the source group or the children) cuts holes in it, grown by `agent_radius`.
- **A bake that makes nothing** is not an error: the result has 0 polygons and a warning that names the likely cause (nothing under the region with `root_children`, an empty group, no outline in 2D, a walkable area smaller than the agent). A `cell_size` different from the map's (`navigation/3d/default_cell_size`, `navigation/2d/default_cell_size`) is warned about too: the map rasterizes at its own size.
- **Time.** A bake runs on a thread, as the editor's Bake button does, and the call waits up to `timeout_ms` (default 30000, at most 600000). A floor and a wall at `cell_size` 0.25 take about 15 ms. A bake that runs out of time is `timeout` and changes nothing: the old mesh is put back when the thread finishes. Progress is not reported while a bake runs; lower the detail or raise `timeout_ms` for a large level.
- **Mesh files.** A region whose navigation mesh is saved in its own `.tres` is baked into that file: the file is saved, the step is in the editor's global history (as [`edit_resource`](Resource.md#edit_resource) does), and the result names it in `resource`. `setup_navigation_region` does not change the settings of such a mesh (refused with a hint to use `edit_resource` on the file).

## setup_navigation_region

Adds a `NavigationRegion2D`/`3D` under `parent` (default the root), or configures the one at `path`, and bakes it (`bake`, default true). Inputs: `name`, `dimension`, `outline` (2D, at least 3 points), `source` (3D, see above), `agent_radius`, `agent_height`, `agent_max_climb`, `agent_max_slope`, `cell_size`, `cell_height`, `layers`, `enabled`, `bake`, `save_as` (a new `.tres` the mesh or polygon is saved to and the region then uses).

A new region with `root_children` has no children yet: add the level under it and bake with [`bake_navigation_mesh`](#bake_navigation_mesh), or use a group.

```json
{"source": {"mode": "group_with_children", "group": "navmesh"}, "bake": false}
```

```json
{"path": "NavigationRegion3D", "class": "NavigationRegion3D", "created": true, "changes": [], "source": {"mode": "group_with_children", "group": "navmesh", "geometry": "both"}, "warnings": [], "scene": "res://navigation/nav3d.tscn", "unsaved": true, "undo_action": "Add NavigationRegion3D"}
```

## bake_navigation_mesh

Bakes the region at `path`, or every region of the scene, and waits until the bakes are finished. Inputs: `path`, `timeout_ms`, `save` (also save the scene). Undo puts the previous meshes back, one step for all. With no `path`, regions whose mesh is in its own file are listed under `skipped` (bake each with its `path`).

```json
{}
```

```json
{"regions": [{"path": "Region", "polygons": 21, "vertices": 19, "bounds": "AABB(-9.5, 0.4, -9.5, 19, 0, 19)", "time_ms": 13, "changed": true}], "warnings": [], "scene": "res://m6b/level3d.tscn", "unsaved": true, "undo_action": "Bake Region"}
```

The mesh lies at the walkable height (here 0.4: the floor's top at 0.1 plus the bake's cell rounding), not at the floor's surface.

## setup_navigation_agent

Adds a `NavigationAgent2D`/`3D` under `parent` (the node that moves, usually a `CharacterBody2D`/`3D`), or configures the agent at `path`. Inputs: `name`, `radius`, `height` (3D), `max_speed`, `path_desired_distance`, `target_desired_distance`, `path_max_distance`, `avoidance` (`{enabled?, neighbor_distance?, max_neighbors?, time_horizon?, time_horizon_obstacles?, layers?, mask?, priority?}`), `layers`, `debug` (draw the path in the game), `properties`.

The tool writes no script. The agent only computes paths; `usage` in the result says what the parent's script must do each physics frame. Warnings name a parent that is not a body and an agent whose layers match no region of the scene.

Path points lie on the navigation mesh. In 3D the parent's origin is usually higher (the centre of a capsule): `path_desired_distance` must be larger than that height difference, or the agent never counts the first point as reached and keeps turning on the spot. In the worked example the body's origin is 0.6 above the mesh, so it uses `path_desired_distance: 1`.

```json
{"parent": "Enemy", "radius": 0.5, "max_speed": 4, "path_desired_distance": 1, "target_desired_distance": 1.5}
```

```json
{
  "path": "Enemy/NavigationAgent3D", "class": "NavigationAgent3D", "created": true,
  "changes": [
    {"property": "radius", "old_value": null, "value": 0.5},
    {"property": "max_speed", "old_value": null, "value": 4},
    {"property": "path_desired_distance", "old_value": null, "value": 1},
    {"property": "target_desired_distance", "old_value": null, "value": 1.5}
  ],
  "warnings": [],
  "usage": "The agent only computes paths; the parent's script moves the parent. Set agent.target_position when the target changes (not before the first physics frame: the navigation map syncs on it). Each _physics_process: if agent.is_navigation_finished(), stop; otherwise var next = agent.get_next_path_position() and velocity = global_position.direction_to(next) * speed. Then move: move_and_slide() on a CharacterBody3D, or global_position += velocity * delta. With avoidance enabled, pass velocity to agent.velocity and move in velocity_computed(safe_velocity) instead.",
  "scene": "res://m6b/level3d.tscn", "unsaved": true, "undo_action": "Add NavigationAgent3D"
}
```

## set_navigation_layers

Sets `navigation_layers` of regions, agents and links (`path` or `paths`), and/or names navigation layers (`names: {"2d_navigation": {...}, "3d_navigation": {...}}`, saved at once, no undo).

```json
{"path": "Enemy/NavigationAgent3D", "layers": [1, 2]}
```

```json
{"nodes": [{"path": "Enemy/NavigationAgent3D", "layers": [1, 2], "layer_names": ["", ""], "changed": true}], "scene": "res://navigation/nav3d.tscn", "unsaved": true, "undo_action": "Set navigation layers of NavigationAgent3D"}
```

## get_navigation_info

In the editor: `regions` (path, class, enabled, layers, polygons, vertices, bounds, baked, source, agent_radius, cell_size), `agents` with their settings, `links`, `obstacles`, and `problems`: a region with no mesh or not baked, an agent whose layers match no region, an agent radius larger than the region was baked for.

```json
{
  "scene": "res://m6b/level3d.tscn",
  "regions": [{"path": "Region", "class": "NavigationRegion3D", "enabled": true, "layers": [1], "layer_names": [""], "polygons": 21, "vertices": 19, "bounds": "AABB(-9.5, 0.4, -9.5, 19, 0, 19)", "baked": true, "source": {"mode": "root_children", "geometry": "both"}, "agent_radius": 0.5, "cell_size": 0.25}],
  "agents": [{"path": "Enemy/NavigationAgent3D", "class": "NavigationAgent3D", "radius": 0.5, "max_speed": 4, "path_desired_distance": 1, "target_desired_distance": 1.5, "path_max_distance": 5, "layers": [1], "layer_names": [""], "avoidance_enabled": false, "height": 1}],
  "links": [], "obstacles": [], "problems": []
}
```

With `game: true` it reads the running game: `maps` (dimension, active, counts of regions, agents, links and obstacles, cell size, `iteration_id`, which is 0 until the map has synced), `agents` (target, finished, reachable, target_reached, distance_to_target, next_position, path_points, parent_position), and with `from` and `to` the default map's path between two points: `points`, `length`, `reachable` and `end_gap` (how far the path's end is from `to`). A map synchronizes on the first physics frames; until then path queries log an engine error, so an agent reports only `target` and `map_synced: false`, and a path comes back empty with `reachable: false` and a `note` to ask again.

```json
{"game": true, "from": [-6, 0, 0], "to": [6, 0, 0]}
```

```json
{
  "maps": [{"dimension": "3d", "active": true, "regions": 1, "agents": 1, "links": 0, "obstacles": 0, "cell_size": 0.25, "cell_height": 0.25, "edge_connection_margin": 0.25, "iteration_id": 2}],
  "agents": [{"path": "Enemy/NavigationAgent3D", "class": "NavigationAgent3D", "target": "Vector3(6, 0, 0)", "finished": false, "reachable": true, "target_reached": false, "distance_to_target": 8.02, "next_position": "Vector3(0, 0.4, 4.75)", "path_points": 6, "parent_position": "Vector3(-0.61, 0.6, 4.51)"}],
  "path": {"points": ["Vector3(-6.0000005, 0.4, 4.7683716e-07)", "Vector3(-4.475467, 0.4, 1.3720798)", "Vector3(-1, 0.4, 4.5)", "Vector3(0, 0.4, 4.75)", "Vector3(1.25, 0.4, 4.25)", "Vector3(6.0000005, 0.4, 1.1920929e-07)"], "length": 15.48, "reachable": true, "end_gap": 0.4},
  "physics_frame": 113, "game": true
}
```

(The fixture's wall is 8 long on z, so the path goes around its end at `z = 4.75`; the `2d` map entry is left out here and some numbers are rounded.)

## Worked example

An enemy that walks around a wall to the player, with the tools only (the [M6b acceptance test](../../server/test/integration/m6b-acceptance.test.ts); the level is built in the [physics example](Physics.md#worked-example)):

1. `setup_navigation_region {"name": "Region", "agent_radius": 0.5, "bake": false}`, then the floor and walls are added under `Region` (meshes with static bodies).
2. `bake_navigation_mesh {}`: 21 polygons around the walls.
3. The enemy: `add_node` a `CharacterBody3D` called `Enemy` at `(-6, 1, 0)` with a script that sets `agent.target_position` to the player and moves along `get_next_path_position()`, `setup_collision` (a capsule) and `setup_navigation_agent {"parent": "Enemy", "radius": 0.5, "max_speed": 4, "path_desired_distance": 1, "target_desired_distance": 1.5}`.
4. `get_navigation_info {}` reports no problems.
5. Play the scene: the enemy reaches the player at `(6, 1, 0)` on the other side of the wall, having moved more than 4 units sideways to get around it.

In 2D the same test uses a region with an `outline` over the ground and a pillar (a `StaticBody2D` with a `20 x 150` rectangle) inside it: the bake cuts the pillar out and the enemy goes over it.

## Tests

`navigation` (navigation fixture, headless) runs every tool through the edit cycle: regions in both dimensions (3D from a group, 2D from an outline with a wall cutting it), reconfiguring and rebaking, `save_as` and a mesh file baked in the global history, a bake of all regions, an empty bake with its warning, a bake that times out leaving the scene as it was, agents with avoidance and layers, layer names checked in the file and both editors and restored, refusals, and the report's problems. In the game, a 3D and a 2D agent on regions baked by the tools reach their targets around a wall, and the map's path goes around it too. `m6b-acceptance` is the worked example in 3D and in 2D.
