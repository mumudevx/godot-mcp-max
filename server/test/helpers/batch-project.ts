import fs from "node:fs";
import path from "node:path";
import { solidPng } from "./asset-files.js";
import { sineWav } from "./systems-tools.js";

/**
 * A generated project for the batch and analysis tools, with known answers.
 * writeBatchProject() empties the copied fixture project (keeping the addon)
 * and writes:
 *
 * - main.tscn (the main scene): Main (Node2D, main.gd) with instances of
 *   levels/level_1.tscn, ui/hud.tscn and actors/player.tscn, a Camera2D, a
 *   RemoteTransform2D "Follow" pointing at the camera, and an empty "Coins"
 *   node. Player.died is connected to Main._on_player_died in the scene and
 *   again in main.gd (connected twice).
 * - autoloads Events (autoload/events.gd: signals game_over, score_changed,
 *   unused_signal) and Config (autoload/config.gd, naming level_1 and level_2
 *   in string literals).
 * - actors: actor.gd (class_name Actor, signal died, take_damage()),
 *   player.gd and enemy.gd extend Actor; player.tscn, enemy.tscn (group
 *   enemies, editable in level_2 with an override of HP's font size),
 *   boss.tscn (inherits enemy.tscn, adds a Label "Title"), bullet.tscn (an
 *   Area2D without a shape).
 * - items: coin.tscn (body_entered connected; coin.gd emits score_changed
 *   and uses MathUtil), key.tscn (connected to a method key.gd lacks),
 *   broken.tscn (two missing dependencies).
 * - levels: level_1.tscn (3 enemies, a boss, 2 coins, a key, props 0-7),
 *   level_2.tscn (an enemy with editable children, props 8-13; reached only
 *   by Config's string literal), level_base.tscn and level_3.tscn (inherits
 *   level_base; both unused).
 * - ui: hud.tscn (hud.gd, theme.tres, Score with a unique name), menu.tscn
 *   and menu.gd (unused).
 * - props/prop_0..19.tscn with prop_i.gd; 14-19 unused.
 * - scripts: helpers.gd (class_name MathUtil), util_a.gd and util_b.gd
 *   (preload each other; main.gd preloads util_a), orphan.gd (unused).
 * - cycle/a.tscn and cycle/b.tscn (instance each other).
 * - stress/heavy.tscn (unused): a deep chain, six shadowed lights, a large
 *   particle amount, three identical crates, a body without a shape and two
 *   identical built-in materials.
 * - art/player.png, enemy.png, coin.png (used), unused.png; sound/unused.wav.
 *
 * Labels with a font size override: see LABEL_FONT_SIZES.
 */
export const PROP_COUNT = 20;

/** Font size of every Label defined in the project, by "scene path::node path". */
export const LABEL_FONT_SIZES: Record<string, number> = (() => {
  const sizes: Record<string, number> = {
    "res://actors/player.tscn::Name": 10,
    "res://actors/enemy.tscn::HP": 12,
    "res://actors/boss.tscn::Title": 9,
    "res://levels/level_1.tscn::Title": 14,
    "res://levels/level_1.tscn::Hint": 8,
    "res://levels/level_2.tscn::Title": 11,
    "res://ui/hud.tscn::Panel/Score": 16,
    "res://ui/hud.tscn::Panel/Lives": 10,
    "res://ui/menu.tscn::Caption": 20,
  };
  for (let i = 0; i < PROP_COUNT; i++) sizes[`res://props/prop_${i}.tscn::Label`] = propFontSize(i);
  return sizes;
})();

export function propFontSize(i: number): number {
  return 8 + (i % 8);
}

/** The unused files of the project (addons left out), sorted. */
export const UNUSED_FILES: string[] = [
  "res://art/unused.png",
  "res://cycle/a.tscn",
  "res://cycle/b.tscn",
  "res://items/broken.tscn",
  "res://levels/level_3.tscn",
  "res://levels/level_base.tscn",
  ...Array.from({ length: 6 }, (_, k) => [`res://props/prop_${14 + k}.gd`, `res://props/prop_${14 + k}.tscn`]).flat(),
  "res://scripts/orphan.gd",
  "res://sound/unused.wav",
  "res://stress/heavy.tscn",
  "res://ui/menu.gd",
  "res://ui/menu.tscn",
].sort();

const PROJECT_GODOT = `; Engine configuration file.
; Generated project for the batch and analysis tests.

config_version=5

[application]

config/name="MCP Max Batch Fixture"
run/main_scene="res://main.tscn"
config/features=PackedStringArray("4.7", "Forward Plus")
config/icon="res://icon.svg"

[autoload]

Events="*res://autoload/events.gd"
Config="*res://autoload/config.gd"

[display]

window/size/viewport_width=640
window/size/viewport_height=360

[editor_plugins]

enabled=PackedStringArray("res://addons/godot_mcp_max/plugin.cfg")

[input]

jump={
"deadzone": 0.2,
"events": []
}
shoot={
"deadzone": 0.2,
"events": []
}

[rendering]

renderer/rendering_method="forward_plus"
`;

const ICON_SVG = `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="#478cbf"/></svg>
`;

function write(dir: string, res: string, content: string | Buffer): void {
  const file = path.join(dir, res);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, content);
}

function label(name: string, parent: string, size: number, extra = ""): string {
  return `[node name="${name}" type="Label" parent="${parent}"]
offset_right = 40.0
offset_bottom = 23.0
theme_override_font_sizes/font_size = ${size}
text = "${name}"
${extra}`;
}

function scene(ext: string[], subs: string[], body: string[]): string {
  return [`[gd_scene format=3]`, "", ...ext, ...(ext.length > 0 ? [""] : []), ...subs.flatMap((s) => [s, ""]), body.join("\n\n"), ""].join("\n");
}

const extScene = (id: string, res: string): string => `[ext_resource type="PackedScene" path="${res}" id="${id}"]`;
const extScript = (id: string, res: string): string => `[ext_resource type="Script" path="${res}" id="${id}"]`;
const extTexture = (id: string, res: string): string => `[ext_resource type="Texture2D" path="${res}" id="${id}"]`;

/** Empties the copied fixture project (the addon stays) and writes the batch project. */
export function writeBatchProject(dir: string): void {
  for (const entry of fs.readdirSync(dir)) {
    if (entry === "addons") continue;
    fs.rmSync(path.join(dir, entry), { recursive: true, force: true });
  }
  write(dir, "project.godot", PROJECT_GODOT);
  write(dir, "icon.svg", ICON_SVG);
  write(dir, "art/player.png", solidPng(8, 8, [0, 128, 255]));
  write(dir, "art/enemy.png", solidPng(8, 8, [255, 64, 0]));
  write(dir, "art/coin.png", solidPng(8, 8, [255, 220, 0]));
  write(dir, "art/unused.png", solidPng(4, 4, [10, 10, 10]));
  write(dir, "sound/unused.wav", sineWav(440, 0.05));

  // --- autoloads -------------------------------------------------------------
  write(
    dir,
    "autoload/events.gd",
    `extends Node
## The game's signal bus.

signal game_over
signal score_changed(value: int)
signal unused_signal
`,
  );
  write(
    dir,
    "autoload/config.gd",
    `extends Node

const LEVELS: Array[String] = ["res://levels/level_1.tscn", "res://levels/level_2.tscn"]


func level_count() -> int:
	return LEVELS.size()
`,
  );

  // --- scripts ---------------------------------------------------------------
  write(
    dir,
    "main.gd",
    `extends Node2D

const UTIL := preload("res://scripts/util_a.gd")

@onready var camera: Camera2D = $Camera2D


func _ready() -> void:
	$Player.died.connect(_on_player_died)
	get_tree().call_group("enemies", "freeze")


func _on_player_died() -> void:
	camera.enabled = false
	Events.game_over.emit()
`,
  );
  write(
    dir,
    "actors/actor.gd",
    `class_name Actor
extends CharacterBody2D

signal died

@export var speed: float = 100.0
@export var health: int = 3


func take_damage(amount: int) -> void:
	health -= amount
	if health <= 0:
		died.emit()
`,
  );
  write(
    dir,
    "actors/player.gd",
    `extends Actor

const BULLET := preload("res://actors/bullet.tscn")


func shoot() -> void:
	var bullet: Node = BULLET.instantiate()
	add_child(bullet)
`,
  );
  write(
    dir,
    "actors/enemy.gd",
    `extends Actor


func _ready() -> void:
	died.connect(_on_died)


func freeze() -> void:
	set_physics_process(false)


func _on_died() -> void:
	queue_free()
`,
  );
  write(
    dir,
    "actors/bullet.gd",
    `extends Area2D


func hit(body: Node2D) -> void:
	if body is Actor:
		var actor: Actor = body
		actor.take_damage(1)
`,
  );
  write(
    dir,
    "items/coin.gd",
    `extends Area2D


func _on_body_entered(_body: Node2D) -> void:
	Events.score_changed.emit(MathUtil.double(1))
	queue_free()
`,
  );
  write(
    dir,
    "items/key.gd",
    `extends Area2D

var taken: bool = false
`,
  );
  write(
    dir,
    "ui/hud.gd",
    `extends CanvasLayer


func _ready() -> void:
	Events.score_changed.connect(_on_score_changed)


func _on_score_changed(value: int) -> void:
	%Score.text = str(value)


func _on_pause_pressed() -> void:
	get_tree().paused = true
`,
  );
  write(dir, "ui/menu.gd", `extends Control\n\n\nfunc _ready() -> void:\n\tpass\n`);
  write(
    dir,
    "scripts/helpers.gd",
    `class_name MathUtil
extends RefCounted


static func double(value: int) -> int:
	return value * 2
`,
  );
  write(dir, "scripts/util_a.gd", `extends RefCounted\n\nconst OTHER := preload("res://scripts/util_b.gd")\n\n\nstatic func name_a() -> String:\n\treturn "a"\n`);
  write(dir, "scripts/util_b.gd", `extends RefCounted\n\nconst OTHER := preload("res://scripts/util_a.gd")\n\n\nstatic func name_b() -> String:\n\treturn "b"\n`);
  write(dir, "scripts/orphan.gd", `extends Node\n\n\nfunc lonely() -> int:\n\treturn 1\n`);

  // --- actors ----------------------------------------------------------------
  write(
    dir,
    "actors/player.tscn",
    scene(
      [extScript("1_p", "res://actors/player.gd"), extTexture("2_t", "res://art/player.png")],
      ['[sub_resource type="RectangleShape2D" id="RectangleShape2D_p"]\nsize = Vector2(8, 8)'],
      [
        '[node name="Player" type="CharacterBody2D"]\nscript = ExtResource("1_p")',
        '[node name="Sprite2D" type="Sprite2D" parent="."]\ntexture = ExtResource("2_t")',
        '[node name="CollisionShape2D" type="CollisionShape2D" parent="."]\nshape = SubResource("RectangleShape2D_p")',
        label("Name", ".", 10).trimEnd(),
      ],
    ),
  );
  write(
    dir,
    "actors/enemy.tscn",
    scene(
      [extScript("1_e", "res://actors/enemy.gd"), extTexture("2_t", "res://art/enemy.png")],
      ['[sub_resource type="CircleShape2D" id="CircleShape2D_e"]\nradius = 4.0'],
      [
        '[node name="Enemy" type="CharacterBody2D" groups=["enemies"]]\nscript = ExtResource("1_e")',
        '[node name="Sprite2D" type="Sprite2D" parent="."]\ntexture = ExtResource("2_t")',
        '[node name="CollisionShape2D" type="CollisionShape2D" parent="."]\nshape = SubResource("CircleShape2D_e")',
        label("HP", ".", 12).trimEnd(),
      ],
    ),
  );
  write(
    dir,
    "actors/boss.tscn",
    scene(
      [extScene("1_b", "res://actors/enemy.tscn")],
      [],
      ['[node name="Boss" instance=ExtResource("1_b")]\nspeed = 50.0\nhealth = 10', label("Title", ".", 9).trimEnd()],
    ),
  );
  write(
    dir,
    "actors/bullet.tscn",
    scene([extScript("1_b", "res://actors/bullet.gd")], [], ['[node name="Bullet" type="Area2D"]\nscript = ExtResource("1_b")']),
  );

  // --- items -----------------------------------------------------------------
  write(
    dir,
    "items/coin.tscn",
    scene(
      [extScript("1_c", "res://items/coin.gd"), extTexture("2_t", "res://art/coin.png")],
      ['[sub_resource type="CircleShape2D" id="CircleShape2D_c"]\nradius = 3.0'],
      [
        '[node name="Coin" type="Area2D"]\nscript = ExtResource("1_c")',
        '[node name="CollisionShape2D" type="CollisionShape2D" parent="."]\nshape = SubResource("CircleShape2D_c")',
        '[node name="Sprite2D" type="Sprite2D" parent="."]\ntexture = ExtResource("2_t")',
        '[connection signal="body_entered" from="." to="." method="_on_body_entered"]',
      ],
    ),
  );
  write(
    dir,
    "items/key.tscn",
    scene(
      [extScript("1_k", "res://items/key.gd")],
      ['[sub_resource type="CircleShape2D" id="CircleShape2D_k"]\nradius = 3.0'],
      [
        '[node name="Key" type="Area2D"]\nscript = ExtResource("1_k")',
        '[node name="CollisionShape2D" type="CollisionShape2D" parent="."]\nshape = SubResource("CircleShape2D_k")',
        '[connection signal="body_entered" from="." to="." method="_on_picked"]',
      ],
    ),
  );
  write(
    dir,
    "items/broken.tscn",
    scene(
      [extTexture("1_m", "res://art/missing.png"), extScript("2_g", "res://scripts/gone.gd")],
      [],
      ['[node name="Broken" type="Sprite2D"]\ntexture = ExtResource("1_m")\nscript = ExtResource("2_g")'],
    ),
  );

  // --- props -----------------------------------------------------------------
  for (let i = 0; i < PROP_COUNT; i++) {
    write(dir, `props/prop_${i}.gd`, `extends Node2D\n\n@export var value: int = ${i}\n`);
    write(
      dir,
      `props/prop_${i}.tscn`,
      scene(
        [extScript("1_s", `res://props/prop_${i}.gd`), extTexture("2_t", "res://art/coin.png")],
        [],
        [
          `[node name="Prop${i}" type="Node2D"]\nscript = ExtResource("1_s")`,
          '[node name="Sprite2D" type="Sprite2D" parent="."]\ntexture = ExtResource("2_t")',
          label("Label", ".", propFontSize(i)).trimEnd(),
        ],
      ),
    );
  }

  // --- levels ----------------------------------------------------------------
  {
    const ext = [
      extScene("1_e", "res://actors/enemy.tscn"),
      extScene("2_b", "res://actors/boss.tscn"),
      extScene("3_c", "res://items/coin.tscn"),
      extScene("4_k", "res://items/key.tscn"),
      ...Array.from({ length: 8 }, (_, i) => extScene(`p${i}`, `res://props/prop_${i}.tscn`)),
    ];
    const body = [
      '[node name="Level1" type="Node2D"]',
      '[node name="Enemies" type="Node2D" parent="."]',
      '[node name="Enemy" parent="Enemies" instance=ExtResource("1_e")]\nposition = Vector2(100, 0)',
      '[node name="Enemy2" parent="Enemies" instance=ExtResource("1_e")]\nposition = Vector2(200, 0)',
      '[node name="Enemy3" parent="Enemies" instance=ExtResource("1_e")]\nposition = Vector2(300, 0)\nspeed = 150.0',
      '[node name="Boss" parent="Enemies" instance=ExtResource("2_b")]\nposition = Vector2(400, 0)',
      '[node name="Coins" type="Node2D" parent="."]',
      '[node name="Coin" parent="Coins" instance=ExtResource("3_c")]',
      '[node name="Coin2" parent="Coins" instance=ExtResource("3_c")]\nposition = Vector2(16, 0)',
      '[node name="Key" parent="." instance=ExtResource("4_k")]',
      '[node name="Props" type="Node2D" parent="."]',
      ...Array.from({ length: 8 }, (_, i) => `[node name="Prop${i}" parent="Props" instance=ExtResource("p${i}")]`),
      label("Title", ".", 14).trimEnd(),
      label("Hint", ".", 8).trimEnd(),
    ];
    write(dir, "levels/level_1.tscn", scene(ext, [], body));
  }
  {
    const ext = [extScene("1_e", "res://actors/enemy.tscn"), ...Array.from({ length: 6 }, (_, k) => extScene(`p${8 + k}`, `res://props/prop_${8 + k}.tscn`))];
    const body = [
      '[node name="Level2" type="Node2D"]',
      '[node name="Enemy" parent="." instance=ExtResource("1_e")]',
      '[node name="HP" parent="Enemy"]\ntheme_override_font_sizes/font_size = 7',
      '[node name="Props" type="Node2D" parent="."]',
      ...Array.from({ length: 6 }, (_, k) => `[node name="Prop${8 + k}" parent="Props" instance=ExtResource("p${8 + k}")]`),
      label("Title", ".", 11).trimEnd(),
      '[editable path="Enemy"]',
    ];
    write(dir, "levels/level_2.tscn", scene(ext, [], body));
  }
  write(dir, "levels/level_base.tscn", scene([], [], ['[node name="LevelBase" type="Node2D"]', '[node name="Ground" type="Node2D" parent="."]']));
  write(
    dir,
    "levels/level_3.tscn",
    scene([extScene("1_b", "res://levels/level_base.tscn")], [], ['[node name="Level3" instance=ExtResource("1_b")]', '[node name="Extra" type="Node2D" parent="Ground"]']),
  );

  // --- ui --------------------------------------------------------------------
  write(dir, "ui/theme.tres", `[gd_resource type="Theme" format=3]\n\n[resource]\ndefault_font_size = 18\n`);
  write(
    dir,
    "ui/hud.tscn",
    scene(
      [extScript("1_h", "res://ui/hud.gd"), `[ext_resource type="Theme" path="res://ui/theme.tres" id="2_t"]`],
      [],
      [
        '[node name="HUD" type="CanvasLayer"]\nscript = ExtResource("1_h")',
        '[node name="Panel" type="Control" parent="."]\nlayout_mode = 3\ntheme = ExtResource("2_t")',
        label("Score", "Panel", 16, "unique_name_in_owner = true\n").trimEnd(),
        label("Lives", "Panel", 10).trimEnd(),
        '[node name="Pause" type="Button" parent="Panel"]\nlayout_mode = 0\noffset_right = 8.0\noffset_bottom = 8.0',
        '[connection signal="pressed" from="Panel/Pause" to="." method="_on_pause_pressed"]',
      ],
    ),
  );
  write(
    dir,
    "ui/menu.tscn",
    scene([extScript("1_m", "res://ui/menu.gd")], [], ['[node name="Menu" type="Control"]\nscript = ExtResource("1_m")', label("Caption", ".", 20).trimEnd()]),
  );

  // --- main ------------------------------------------------------------------
  write(
    dir,
    "main.tscn",
    scene(
      [
        extScript("1_m", "res://main.gd"),
        extScene("2_l", "res://levels/level_1.tscn"),
        extScene("3_h", "res://ui/hud.tscn"),
        extScene("4_p", "res://actors/player.tscn"),
      ],
      [],
      [
        '[node name="Main" type="Node2D"]\nscript = ExtResource("1_m")',
        '[node name="Level" parent="." instance=ExtResource("2_l")]',
        '[node name="HUD" parent="." instance=ExtResource("3_h")]',
        '[node name="Player" parent="." instance=ExtResource("4_p")]\nposition = Vector2(50, 50)',
        '[node name="Camera2D" type="Camera2D" parent="."]',
        '[node name="Follow" type="RemoteTransform2D" parent="Player"]\nremote_path = NodePath("../../Camera2D")',
        '[node name="Coins" type="Node2D" parent="."]',
        '[connection signal="died" from="Player" to="." method="_on_player_died"]',
      ],
    ),
  );

  // --- cycles ----------------------------------------------------------------
  write(dir, "cycle/a.tscn", scene([extScene("1_b", "res://cycle/b.tscn")], [], ['[node name="A" type="Node2D"]', '[node name="B" parent="." instance=ExtResource("1_b")]']));
  write(dir, "cycle/b.tscn", scene([extScene("1_a", "res://cycle/a.tscn")], [], ['[node name="B" type="Node2D"]', '[node name="A" parent="." instance=ExtResource("1_a")]']));

  // --- stress ----------------------------------------------------------------
  {
    const subs = [
      '[sub_resource type="StandardMaterial3D" id="Mat_a"]\nalbedo_color = Color(1, 0, 0, 1)',
      '[sub_resource type="StandardMaterial3D" id="Mat_b"]\nalbedo_color = Color(1, 0, 0, 1)',
      '[sub_resource type="BoxMesh" id="BoxMesh_c"]',
      '[sub_resource type="BoxShape3D" id="BoxShape3D_c"]',
    ];
    const body = ['[node name="Heavy" type="Node3D"]'];
    let parent = ".";
    for (let d = 1; d <= 13; d++) {
      body.push(`[node name="Deep${d}" type="Node3D" parent="${parent}"]`);
      parent = parent === "." ? `Deep${d}` : `${parent}/Deep${d}`;
    }
    for (let l = 1; l <= 6; l++) body.push(`[node name="Light${l}" type="OmniLight3D" parent="."]\nshadow_enabled = true`);
    body.push('[node name="Sparks" type="GPUParticles3D" parent="."]\namount = 6000');
    for (let c = 1; c <= 3; c++) {
      body.push(`[node name="Crate${c}" type="Node3D" parent="."]`);
      body.push(`[node name="Mesh" type="MeshInstance3D" parent="Crate${c}"]\nmesh = SubResource("BoxMesh_c")\nsurface_material_override/0 = SubResource("Mat_${c === 1 ? "a" : "b"}")`);
      body.push(`[node name="Body" type="StaticBody3D" parent="Crate${c}"]`);
      body.push(`[node name="Shape" type="CollisionShape3D" parent="Crate${c}/Body"]\nshape = SubResource("BoxShape3D_c")`);
    }
    body.push('[node name="Floor" type="StaticBody3D" parent="."]');
    write(dir, "stress/heavy.tscn", scene([], subs, body));
  }
}

export interface FileSnapshot {
  [relative: string]: { mtimeMs: number; text: string };
}

/** Content and modification time of every project file outside .godot. */
export function snapshotFiles(dir: string): FileSnapshot {
  const out: FileSnapshot = {};
  const walk = (folder: string): void => {
    for (const entry of fs.readdirSync(folder, { withFileTypes: true })) {
      const full = path.join(folder, entry.name);
      const relative = path.relative(dir, full).split(path.sep).join("/");
      if (relative === ".godot") continue;
      if (entry.isDirectory()) walk(full);
      else out[relative] = { mtimeMs: fs.statSync(full).mtimeMs, text: fs.readFileSync(full, "latin1") };
    }
  };
  walk(dir);
  return out;
}

/** The files whose content or modification time differ between two snapshots (added and removed too). */
export function changedFiles(before: FileSnapshot, after: FileSnapshot): string[] {
  const names = new Set([...Object.keys(before), ...Object.keys(after)]);
  return [...names].filter((n) => before[n]?.text !== after[n]?.text || before[n]?.mtimeMs !== after[n]?.mtimeMs).sort();
}
