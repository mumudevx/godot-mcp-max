import fs from "node:fs";
import path from "node:path";

/**
 * A generated project of many scenes and scripts for the timing tests of the
 * project-wide batch and analysis tools: res://perf/ with `count` scripts
 * and `count` scenes. Scene i has eleven nodes (a script on the root, a
 * Sprite2D, a Label with a font size override, an Area2D with a shape, a
 * Timer connected to the root, a Marker2D tree three deep) and instances
 * scenes 2i+1 and 2i+2 (a binary tree of instancing, eight levels for 300).
 * Every third script has a class_name; every script declares, connects and
 * emits a signal. The last scene also holds a @tool script whose static
 * initialiser and _ready print a marker, so a test can tell whether a tool
 * loaded scripts or ran tool code.
 */
export const TOOL_MARKER_STATIC = "MCP_MAX_TOOL_STATIC_INIT_RAN";
export const TOOL_MARKER_READY = "MCP_MAX_TOOL_READY_RAN";

export function writeTimingProject(dir: string, count = 300): void {
  const root = path.join(dir, "perf");
  fs.mkdirSync(path.join(root, "scripts"), { recursive: true });
  fs.mkdirSync(path.join(root, "scenes"), { recursive: true });
  fs.writeFileSync(
    path.join(root, "tool_marker.gd"),
    `@tool
extends Node

static var marker: int = _mark()


static func _mark() -> int:
	print("${TOOL_MARKER_STATIC}")
	return 1


func _ready() -> void:
	print("${TOOL_MARKER_READY}")
`,
  );
  for (let i = 0; i < count; i++) {
    const lines = ["extends Node2D"];
    if (i % 3 === 0) lines.push(`class_name PerfThing${i}`);
    lines.push("", `signal hit_${i}(amount: int)`, "");
    if (i % 5 === 0 && i + 1 < count) lines.push(`const NEXT := preload("res://perf/scripts/s${i + 1}.gd")`, "");
    lines.push(`@export var speed: float = ${i}.0`, "var hits: int = 0", "");
    lines.push("", "func _ready() -> void:", `\thit_${i}.connect(_on_hit)`, "\tif speed < 0.0:", `\t\thit_${i}.emit(1)`, "");
    lines.push("", "func _on_hit(amount: int) -> void:", "\thits += amount", "");
    for (let f = 0; f < 8; f++) {
      lines.push("", `# Helper ${f}.`, `func helper_${f}(value: float) -> float:`, `\tvar result: float = value * ${f + 1}.0`, "\tresult += speed", "\treturn result", "");
    }
    fs.writeFileSync(path.join(root, "scripts", `s${i}.gd`), `${lines.join("\n")}\n`);
  }
  for (let i = 0; i < count; i++) {
    const children = [2 * i + 1, 2 * i + 2].filter((c) => c < count);
    const ext: string[] = [`[ext_resource type="Script" path="res://perf/scripts/s${i}.gd" id="1_s"]`];
    children.forEach((c, k) => ext.push(`[ext_resource type="PackedScene" path="res://perf/scenes/sc${c}.tscn" id="${k + 2}_c"]`));
    if (i === count - 1) ext.push(`[ext_resource type="Script" path="res://perf/tool_marker.gd" id="9_t"]`);
    const body: string[] = [
      `[gd_scene load_steps=${ext.length + 2} format=3]`,
      "",
      ...ext,
      "",
      `[sub_resource type="RectangleShape2D" id="RectangleShape2D_${i}"]`,
      `size = Vector2(${10 + (i % 7)}, 12)`,
      "",
      `[node name="Scene${i}" type="Node2D"]`,
      'script = ExtResource("1_s")',
      `speed = ${i % 11}.0`,
      "",
      '[node name="Sprite" type="Sprite2D" parent="."]',
      `position = Vector2(${i}, ${i * 2})`,
      "",
      '[node name="Label" type="Label" parent="."]',
      "offset_right = 40.0",
      "offset_bottom = 23.0",
      `theme_override_font_sizes/font_size = ${8 + (i % 16)}`,
      `text = "Label ${i}"`,
      "",
      '[node name="Area" type="Area2D" parent="."]',
      "",
      '[node name="Shape" type="CollisionShape2D" parent="Area"]',
      `shape = SubResource("RectangleShape2D_${i}")`,
      "",
      '[node name="Timer" type="Timer" parent="."]',
      "",
      '[node name="A" type="Marker2D" parent="."]',
      "",
      '[node name="B" type="Marker2D" parent="A"]',
      "",
      '[node name="C" type="Marker2D" parent="A/B"]',
      "",
    ];
    children.forEach((c, k) => body.push(`[node name="Child${c}" parent="." instance=ExtResource("${k + 2}_c")]`, ""));
    if (i === count - 1) body.push('[node name="Tool" type="Node" parent="."]', 'script = ExtResource("9_t")', "");
    body.push('[connection signal="timeout" from="Timer" to="." method="_on_hit"]', "");
    fs.writeFileSync(path.join(root, "scenes", `sc${i}.tscn`), body.join("\n"));
  }
}
