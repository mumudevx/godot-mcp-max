import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Physics tools: collision shapes fitted to visuals, collision layers and
 * their project names, rays and shape casts, body setup and conversion, and
 * a collision report for the editor or the running game. Every scene edit is
 * one undo step; layer names are project settings, saved at once without
 * undo (like set_project_setting).
 */

const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args);

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to work on (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const nodePath = (what: string): z.ZodString =>
  z.string().min(1).describe(`${what}, relative to the scene root ("." is the root).`);

const vector = (what: string): z.ZodOptional<z.ZodUnknown> =>
  z.unknown().optional().describe(`${what}: [x, y] in 2D, [x, y, z] in 3D (or "Vector2(...)" / "Vector3(...)").`);

const LAYER_LIST =
  'A layer list is an array of layer numbers (1-32) and layer names (as named in the project), or {"add": [...], ' +
  '"remove": [...]} to change the current bits. An unknown name is refused with the named layers.';

const layerList = (what: string): z.ZodOptional<z.ZodUnknown> => z.unknown().optional().describe(`${what}. ${LAYER_LIST}`);

const EDIT_RESULT =
  "Every call is one undo step and the result carries scene, unsaved and undo_action (null when nothing changed). " +
  "A call that fails changes nothing.";

const gameInstance = z.number().int().min(0).max(63).optional().describe("With game: which running game (0 = the first).");

export const setupCollision = defineTool({
  name: "setup_collision",
  toolset: "physics",
  status: "stable",
  title: "Set up a collision shape",
  description:
    "Adds a collision shape to a body or area (any CollisionObject2D/3D), sized to a visual: shape auto (default) " +
    "makes a rectangle (2D) or box (3D) from the bounds of fit_to, or of the first visual child, visual parent " +
    "or visual sibling (Sprite2D, AnimatedSprite2D, Polygon2D, MeshInstance2D, MeshInstance3D, CSG shapes, " +
    "Sprite3D, ...); the visual's scale goes into the shape's size and the shape node gets its offset and " +
    "rotation. Other shapes: rectangle/box, circle/sphere, capsule, cylinder (3D), polygon/convex (2D: a " +
    "CollisionPolygon2D with build_mode solids from the visual's outline; 3D: a convex hull of the mesh), " +
    "concave/trimesh (2D: CollisionPolygon2D segments; 3D: the mesh's faces, static bodies only), segment (2D), " +
    "world_boundary, separation_ray. Explicit size/radius/height/points win over measuring. Without anything to " +
    "measure it uses the engine's default size and says so in warnings (default_size: true). replace: change " +
    "the existing shape (the first one, or the child called name) instead of adding another. A node that " +
    "cannot hold shapes is refused with the classes that can. Result: {path, shape: {class, <sizes>}, " +
    "fitted_to?: {path, class, size}, created, replaced, body, default_size?, warnings}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("The body or area that gets the shape"),
    shape: z
      .enum([
        "auto", "rectangle", "box", "circle", "sphere", "capsule", "cylinder", "polygon", "convex", "concave",
        "trimesh", "segment", "world_boundary", "separation_ray",
      ])
      .optional()
      .describe("Shape. Default auto (a rectangle or box from the visual's bounds)."),
    size: vector("Size (rectangle, box; capsule and cylinder read radius from x and height from y)"),
    radius: z.number().positive().optional().describe("Radius (circle, sphere, capsule, cylinder)."),
    height: z.number().positive().optional().describe("Height (capsule: includes both caps; cylinder; separation_ray length)."),
    points: z
      .array(z.unknown())
      .optional()
      .describe("Points: 2D polygon outline [[x, y], ...]; segment [a, b]; 3D convex hull points or concave triangle corners."),
    fit_to: z.string().min(1).optional().describe("Node to take the size from. Default: the first visual child, visual parent or sibling."),
    name: z.string().min(1).optional().describe("Name of the shape node (with replace: the shape to change)."),
    position: vector("Position of the shape node relative to the body (default: the visual's centre)"),
    rotation: z.unknown().optional().describe("Rotation: degrees in 2D, [x, y, z] Euler degrees in 3D."),
    one_way: z.boolean().optional().describe("2D only: one-way collision."),
    disabled: z.boolean().optional().describe("Make the shape disabled. Default false."),
    replace: z.boolean().optional().describe("Change the existing shape instead of adding one. Default false."),
    margin: z.number().min(0).optional().describe("3D: the shape's margin. 2D (with one_way): the one-way margin."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_collision"),
});

export const setPhysicsLayers = defineTool({
  name: "set_physics_layers",
  toolset: "physics",
  status: "stable",
  title: "Set physics layers",
  description:
    "Sets collision_layer (what a node is) and collision_mask (what it detects) of bodies, areas, rays, shape " +
    "casts, GridMap and CSG shapes, and/or names physics layers in the project. Both in one call are allowed: " +
    "names are applied first, so the layer lists can use them. " +
    LAYER_LIST +
    " Names are saved to project.godot at once and have no undo (like set_project_setting); the node changes " +
    "are one undo step. Result: {nodes: [{path, layer, layer_names, mask, mask_names, changed}], names_changed?: " +
    "{2d_physics|3d_physics: [{layer, old_name, name}]}} plus the edit fields when nodes changed. TileMapLayer " +
    "keeps its layers in its TileSet's physics layers (refused here with that hint).",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional().describe("One node, relative to the scene root."),
    paths: z.array(z.string().min(1)).max(200).optional().describe("Several nodes."),
    layer: layerList("Layers the node is on (collision_layer)"),
    mask: layerList("Layers the node detects (collision_mask)"),
    names: z
      .record(z.string(), z.record(z.string(), z.string().nullable()))
      .optional()
      .describe('Layer names: {"2d_physics": {"1": "player", "2": "enemies"}, "3d_physics": {...}}. "" or null clears a name.'),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_physics_layers"),
});

export const getPhysicsLayers = defineTool({
  name: "get_physics_layers",
  toolset: "physics",
  status: "stable",
  title: "Get physics layers",
  description:
    "Lists the named and used physics layers. With include_usage (default true) and a scene open: which nodes " +
    "are on each layer and which scan it, and problems (a layer something scans but nothing in the scene is on, " +
    "and the other way round). include_navigation adds the 2D/3D navigation and avoidance layers. Result: {2d?: " +
    "[{layer, name, on?, scanned_by?}], 3d?: [...], 2d_navigation?, 3d_navigation?, avoidance?, problems, scene, " +
    "note?}. TileMapLayers count through their TileSet's physics layers. With game: true it lists the running " +
    "game's nodes on and scanning each physics layer instead (TileMapLayers included; no navigation layers): " +
    "{2d?, 3d?, problems, game: true}.",
  input: z.object({
    scene: sceneTarget,
    dimension: z.enum(["2d", "3d", "both"]).optional().describe("Which layers. Default both."),
    include_usage: z.boolean().optional().describe("List the nodes on and scanning each layer. Default true."),
    include_navigation: z.boolean().optional().describe("Also the navigation and avoidance layers. Default false."),
    game: z.boolean().optional().describe("Read the running game. Default false."),
    instance: gameInstance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_physics_layers"),
});

export const addRaycast = defineTool({
  name: "add_raycast",
  toolset: "physics",
  status: "stable",
  title: "Add a raycast",
  description:
    "Adds a RayCast2D/3D (or a ShapeCast2D/3D with kind shape_cast) under a node; 2D or 3D from the parent. " +
    'target is a vector relative to the ray, or {"node": path} to point at a node\'s current position. ' +
    "Result: {path, class, target_position, mask, mask_names, shape?, created}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    parent: nodePath("The node the ray goes under"),
    name: z.string().min(1).optional().describe("Name. Default the class name, made unique."),
    target: z.unknown().describe('Where the ray points: [x, y] / [x, y, z] relative to the ray, or {"node": path}.'),
    kind: z.enum(["ray", "shape_cast"]).optional().describe("Default ray."),
    shape: z
      .unknown()
      .optional()
      .describe('shape_cast only: a shape name (circle, rectangle, capsule; sphere, box, capsule, cylinder) or {type, size?, radius?, height?}. Default a small circle or sphere.'),
    mask: layerList("Layers it hits (collision_mask; default layer 1)"),
    collide_with_areas: z.boolean().optional().describe("Default false."),
    collide_with_bodies: z.boolean().optional().describe("Default true."),
    hit_from_inside: z.boolean().optional().describe("RayCast only. Default false."),
    exclude_parent: z.boolean().optional().describe("Default true."),
    enabled: z.boolean().optional().describe("Default true."),
    position: vector("Position relative to the parent"),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_raycast"),
});

export const setupPhysicsBody = defineTool({
  name: "setup_physics_body",
  toolset: "physics",
  status: "stable",
  title: "Set up a physics body",
  description:
    "Configures a body or area with plain settings, or converts a node to another body type with type (static, " +
    "rigid, character, animatable, area; 2D or 3D from the node). Converting keeps the node's name, children, " +
    "groups, metadata, the stored properties both classes have, its script when the script fits the new class, " +
    "and signal connections both ways; NodePaths and animation tracks keep working because the path does not " +
    "change. It is one undo step; kept and not_kept say what carried over. A scene root and instanced scenes " +
    "are not converted (the error says how). A visual node (MeshInstance3D, CSG, Sprite3D, MultiMeshInstance3D " +
    "and other GeometryInstance3D; Sprite2D, AnimatedSprite2D, Polygon2D, MeshInstance2D, MultiMeshInstance2D) " +
    "is not replaced but wrapped: a new body takes its name, place, position and rotation (never its scale), " +
    "groups and unique name, and the visual moves under it (named after its class) keeping its scale, script, " +
    "metadata, children and signal connections; collision (default auto) adds a shape fitted to it as " +
    "setup_collision would (none: no shape; or a shape name). NodePaths and animation tracks that addressed the " +
    "node now reach the body, except tracks of properties the body lacks (or scale) and method tracks, which " +
    "follow the visual. Result for a wrap: {path, class, converted_from, wrapped: {visual, class, kept}, body: " +
    "{transform, groups, unique_name}, collision, changes, updated_references, stale_references, warnings}. Settings: mass, gravity_scale, friction, bounce (a PhysicsMaterial " +
    "is made or updated), linear_damp, angular_damp, freeze, freeze_mode, continuous_cd, lock_rotation, " +
    "axis_lock_linear_x/y/z and axis_lock_angular_x/y/z (3D), contact_monitor, max_contacts, can_sleep, " +
    "motion_mode, floor_max_angle_degrees, floor_snap_length, up_direction, platform {on_leave?, floor_layers?, " +
    "wall_layers?}, sync_to_physics, monitoring, monitorable, priority, gravity, gravity_space_override, " +
    "gravity_direction, gravity_point, gravity_point_center, gravity_point_unit_distance, " +
    "linear_damp_space_override, angular_damp_space_override; properties for anything else. A setting the class " +
    "does not have is refused naming the classes that do. Result: {path, class, converted_from?, changes: " +
    "[{property, old_value, value}], kept?, not_kept?, warnings}. " +
    EDIT_RESULT,
  input: z
    .object({
      scene: sceneTarget,
      path: nodePath("The body to configure, or the node to convert"),
      type: z.enum(["static", "rigid", "character", "animatable", "area"]).optional().describe("Convert to this body type."),
      properties: z.record(z.string(), z.unknown()).optional().describe("Other properties of the body."),
      collision: z
        .enum([
          "auto", "none", "rectangle", "box", "circle", "sphere", "capsule", "cylinder", "polygon", "convex", "concave",
          "trimesh", "segment", "world_boundary", "separation_ray",
        ])
        .optional()
        .describe("When a visual is wrapped: the shape to fit to it. Default auto (a rectangle or box); none for no shape."),
      mass: z.number().positive().optional().describe("Rigid: mass in kg."),
      gravity_scale: z.number().optional().describe("Rigid."),
      friction: z.number().min(0).max(1).optional().describe("Static, animatable, rigid: PhysicsMaterial friction."),
      bounce: z.number().min(0).max(1).optional().describe("Static, animatable, rigid: PhysicsMaterial bounce."),
      linear_damp: z.number().optional().describe("Rigid, area."),
      angular_damp: z.number().optional().describe("Rigid, area."),
      freeze: z.boolean().optional().describe("Rigid."),
      freeze_mode: z.unknown().optional().describe("Rigid: static or kinematic (or 0, 1)."),
      continuous_cd: z.unknown().optional().describe("Rigid: 2D disabled | cast_ray | cast_shape (or true/false); 3D true/false."),
      lock_rotation: z.boolean().optional().describe("Rigid."),
      contact_monitor: z.boolean().optional().describe("Rigid: report contacts (needed for body_entered)."),
      max_contacts: z.number().int().min(0).optional().describe("Rigid: max_contacts_reported."),
      can_sleep: z.boolean().optional().describe("Rigid."),
      motion_mode: z.unknown().optional().describe("Character: grounded or floating."),
      floor_max_angle_degrees: z.number().min(0).max(180).optional().describe("Character."),
      floor_snap_length: z.number().min(0).optional().describe("Character."),
      up_direction: vector("Character: up direction"),
      platform: z
        .record(z.string(), z.unknown())
        .optional()
        .describe("Character: {on_leave?: add_velocity | add_upward_velocity | do_nothing, floor_layers?, wall_layers?}."),
      sync_to_physics: z.boolean().optional().describe("Animatable."),
      monitoring: z.boolean().optional().describe("Area."),
      monitorable: z.boolean().optional().describe("Area."),
      priority: z.number().int().optional().describe("Area."),
      gravity: z.number().optional().describe("Area."),
      gravity_space_override: z.unknown().optional().describe("Area: disabled, combine, combine_replace, replace, replace_combine."),
      gravity_direction: vector("Area: gravity direction"),
      gravity_point: z.boolean().optional().describe("Area."),
      gravity_point_center: vector("Area: point gravity centre"),
      gravity_point_unit_distance: z.number().min(0).optional().describe("Area."),
      linear_damp_space_override: z.unknown().optional().describe("Area."),
      angular_damp_space_override: z.unknown().optional().describe("Area."),
      axis_lock_linear_x: z.boolean().optional().describe("3D bodies."),
      axis_lock_linear_y: z.boolean().optional().describe("3D bodies."),
      axis_lock_linear_z: z.boolean().optional().describe("3D bodies."),
      axis_lock_angular_x: z.boolean().optional().describe("3D bodies."),
      axis_lock_angular_y: z.boolean().optional().describe("3D bodies."),
      axis_lock_angular_z: z.boolean().optional().describe("3D bodies."),
    })
    .passthrough(),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_physics_body"),
});

export const getCollisionInfo = defineTool({
  name: "get_collision_info",
  toolset: "physics",
  status: "stable",
  title: "Get collision info",
  description:
    "Reports the collision setup of a scene (or the nodes under path): per body, area, ray and shape cast its " +
    "layers and mask with names, its shapes with sizes and the engine's configuration warnings; pairs: which " +
    "listed bodies and areas can detect which from their layers and masks ({a, b, a_detects_b, b_detects_a}); " +
    "problems: bodies without (enabled) shapes, shapes outside a body, empty layers and masks, non-uniform " +
    "scale, concave shapes on moving bodies. " +
    "Result: {scene, nodes: [{path, class, layer, layer_names, mask, mask_names, shapes, warnings}], pairs?, " +
    "problems}. With game: true it reads the running game instead: per node its position and, as the class " +
    "offers, overlapping_bodies and overlapping_areas (areas), linear_velocity, sleeping, contacts (rigid bodies " +
    "with contact_monitor), velocity, on_floor, on_wall, on_ceiling and slide contacts (character bodies), " +
    "is_colliding, collider, point, normal (rays, updated for the call), collisions (shape casts); and tile_layers: " +
    "per TileMapLayer its collision_enabled, tile_set, layer, mask, physics_layers [{index, layer, mask, " +
    "cells_with_collision}], cells_with_collision and used_cells. contacts is " +
    "null without contact_monitor and overlaps are empty while monitoring is off (asking would log engine errors).",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional().describe("A node; default the whole scene. With game: a game node path."),
    game: z.boolean().optional().describe("Read the running game. Default false."),
    instance: gameInstance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_collision_info"),
});

export const PHYSICS_TOOLS = [
  setupCollision,
  setPhysicsLayers,
  getPhysicsLayers,
  addRaycast,
  setupPhysicsBody,
  getCollisionInfo,
];
