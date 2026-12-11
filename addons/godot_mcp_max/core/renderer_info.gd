@tool
extends RefCounted
## The project's rendering method and the environment features it ignores.
##
## The method a game uses is the project setting
## rendering/renderer/rendering_method ("forward_plus", "mobile" or
## "gl_compatibility"), with the .mobile override on mobile platforms; the
## editor reports what it runs itself with
## RenderingServer.get_current_rendering_method(), which a headless editor
## also reports (it does not draw). The tools report the project setting,
## because that is what the scene will look like in the game.
##
## Feature support follows the rendering method comparison of the Godot 4.7
## documentation: Mobile and Compatibility draw no SDFGI, SSR, SSAO, SSIL or
## volumetric fog; Compatibility also ignores the light size (soft shadows of
## omni and spot lights) and draws at most 8 omni and spot lights per mesh by
## default.

const SETTING: String = "rendering/renderer/rendering_method"
const NAMES: Dictionary[String, String] = {
	"forward_plus": "Forward+",
	"mobile": "Mobile",
	"gl_compatibility": "Compatibility",
}
## Environment groups each rendering method does not draw.
const IGNORED_GROUPS: Dictionary[String, Array] = {
	"forward_plus": [],
	"mobile": ["sdfgi", "ssr", "ssao", "ssil", "volumetric_fog"],
	"gl_compatibility": ["sdfgi", "ssr", "ssao", "ssil", "volumetric_fog"],
}
const COMPATIBILITY_LIGHTS_PER_MESH: int = 8


## The project's rendering method: "forward_plus", "mobile" or
## "gl_compatibility".
static func method() -> String:
	var value: String = str(ProjectSettings.get_setting(SETTING, "forward_plus"))
	return value if NAMES.has(value) else "forward_plus"


## {"method", "name"} for results.
static func describe() -> Dictionary:
	var current: String = method()
	return {"method": current, "name": NAMES.get(current, current)}


## Warnings for environment groups (sdfgi, ssao, ...) that are enabled but
## not drawn by the project's rendering method.
static func ignored_groups(groups: Array) -> Array:
	var current: String = method()
	var ignored: Array = IGNORED_GROUPS.get(current, [])
	var out: Array = []
	for group: Variant in groups:
		var name: String = str(group)
		if ignored.has(name):
			out.append("%s is enabled but the %s renderer does not draw it; it shows only with Forward+." % [name, NAMES.get(current, current)])
	return out
