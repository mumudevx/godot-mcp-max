@tool
extends RefCounted
## The shader template and VFX recipe library, read from the addon's data
## files: one .gdshader per template in vfx/shaders/ and one .json per recipe
## in vfx/recipes/. The MCP server reads the same files for its list tools,
## so there is one catalogue, kept as data; adding a template or a recipe is
## adding a file.
##
## A template file is a plain Godot shader that starts with a block comment
## holding its description as JSON:
##
##     /* @template
##     {"title": "Toon", "category": "stylized", "for": "3d", ...}
##     */
##     shader_type spatial;
##     /** Base colour. */
##     uniform vec4 tint : source_color = vec4(1.0);
##
## Its parameters are its uniforms: type, default and hint_range come from
## the declaration, the description from the /** */ comment above it. The
## block is replaced by a plain comment when the shader is written into a
## project (project_source()).

## Uniform hints whose value the engine provides.
const ENGINE_FED_HINTS: PackedStringArray = ["hint_screen_texture", "hint_depth_texture", "hint_normal_roughness_texture"]
const ShaderSource := preload("res://addons/godot_mcp_max/core/shader_source.gd")

const ROOT: String = "res://addons/godot_mcp_max/vfx"
const TEMPLATE_DIR: String = ROOT + "/shaders"
const RECIPE_DIR: String = ROOT + "/recipes"
const MARKER: String = "/* @template"
const CATEGORIES: PackedStringArray = ["surface", "stylized", "fx", "water", "canvas_2d", "post"]
const RECIPE_CATEGORIES: PackedStringArray = ["impact", "fire", "magic", "weather", "ambient", "2d"]
## Keys of a renderers entry, and the project setting value each stands for.
const RENDERER_KEYS: Dictionary[String, String] = {
	"forward_plus": "forward_plus",
	"mobile": "mobile",
	"gl_compatibility": "compatibility",
}


## Names of the template files, sorted.
static func template_names() -> PackedStringArray:
	return _names(TEMPLATE_DIR, "gdshader")


static func recipe_names() -> PackedStringArray:
	return _names(RECIPE_DIR, "json")


static func _names(dir_path: String, extension: String) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var dir: DirAccess = DirAccess.open(dir_path)
	if dir == null:
		return out
	for file: String in dir.get_files():
		if file.get_extension() == extension:
			out.append(file.get_basename())
	out.sort()
	return out


## A template: {"name", "path", "source" (the file text), "meta" (the JSON
## block), "params": [{"name", "type", "hint", "default", "range"?,
## "description", "texture"?}]}, or null when there is no such template or
## its file is broken.
static func template(name: String) -> Variant:
	var path: String = "%s/%s.gdshader" % [TEMPLATE_DIR, name]
	if not FileAccess.file_exists(path):
		return null
	var text: String = FileAccess.get_file_as_string(path)
	var meta: Variant = _meta(text)
	if not meta is Dictionary:
		return null
	var info: Dictionary = meta
	return {"name": name, "path": path, "source": text, "meta": info, "params": params_of(text, info)}


## The JSON block of a template's text, or null.
static func _meta(text: String) -> Variant:
	var start: int = text.find(MARKER)
	if start < 0:
		return null
	var end: int = text.find("*/", start)
	if end < 0:
		return null
	var body: String = text.substr(start + MARKER.length(), end - start - MARKER.length())
	return JSON.parse_string(body)


## The parameters of a template text (uniforms with their descriptions).
static func params_of(text: String, meta: Dictionary) -> Array:
	var lines: PackedStringArray = text.split("\n")
	var textures: Dictionary = meta.get("textures", {})
	var out: Array = []
	for uniform: Dictionary in ShaderSource.uniforms(text):
		if str(uniform["qualifier"]) != "":
			continue
		var name: String = uniform["name"]
		var hints: PackedStringArray = uniform["hints"]
		var uniform_line: int = uniform["line"]
		if _engine_fed(hints):
			continue
		var entry: Dictionary = {
			"name": name,
			"type": uniform["type"],
			"hint": ", ".join(hints),
			"default": encode(ShaderSource.default_value(uniform)),
			"description": _doc_comment(lines, uniform_line),
		}
		for hint: String in hints:
			if hint.begins_with("hint_range"):
				var inner: String = hint.substr(hint.find("(") + 1).trim_suffix(")")
				var parts: PackedStringArray = inner.split(",")
				if parts.size() >= 2:
					entry["range"] = [parts[0].strip_edges().to_float(), parts[1].strip_edges().to_float()]
		if textures.has(name):
			entry["texture"] = textures[name]
		out.append(entry)
	return out


## Whether the engine fills the uniform (the screen, depth or normal
## buffer): it is not a parameter.
static func _engine_fed(hints: PackedStringArray) -> bool:
	for hint: String in hints:
		if ENGINE_FED_HINTS.has(hint.strip_edges()):
			return true
	return false


## The text of a /** */ comment that ends on the line before line (1-based),
## as one line, or "".
static func _doc_comment(lines: PackedStringArray, line: int) -> String:
	var index: int = line - 2
	if index < 0 or not lines[index].strip_edges().ends_with("*/"):
		return ""
	var parts: PackedStringArray = PackedStringArray()
	while index >= 0:
		var text: String = lines[index].strip_edges()
		var done: bool = text.begins_with("/**")
		text = text.trim_prefix("/**").trim_suffix("*/").trim_prefix("*").strip_edges()
		if not text.is_empty():
			parts.insert(0, text)
		if done:
			break
		index -= 1
	return " ".join(parts)


## The source written into a project: the JSON block replaced by a plain
## comment naming the template.
static func project_source(entry: Dictionary) -> String:
	var text: String = entry["source"]
	var meta: Dictionary = entry["meta"]
	var start: int = text.find(MARKER)
	var end: int = text.find("*/", start) + 2
	while end < text.length() and text[end] == "\n":
		end += 1
	var header: PackedStringArray = PackedStringArray()
	for line: String in _wrap("%s: %s" % [meta.get("title", entry["name"]), meta.get("description", "")], 96):
		header.append("// " + line)
	header.append("//")
	header.append("// Made from the \"%s\" template of the godot-mcp-max shader library. It is" % entry["name"])
	header.append("// plain Godot shader code that needs no add-on at run time; change it freely.")
	return text.substr(0, start) + "\n".join(header) + "\n\n" + text.substr(end)


static func _wrap(text: String, width: int) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var line: String = ""
	for word: String in text.split(" ", false):
		if not line.is_empty() and line.length() + 1 + word.length() > width:
			out.append(line)
			line = word
		else:
			line = word if line.is_empty() else line + " " + word
	if not line.is_empty():
		out.append(line)
	return out


## A recipe's JSON with "name" added, or null.
static func recipe(name: String) -> Variant:
	var path: String = "%s/%s.json" % [RECIPE_DIR, name]
	if not FileAccess.file_exists(path):
		return null
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary:
		return null
	var out: Dictionary = parsed
	out["name"] = name
	return out


## The project's rendering method as a renderers key ("forward_plus",
## "mobile" or "compatibility").
static func renderer_key(method: String) -> String:
	return RENDERER_KEYS.get(method, "forward_plus")


## A value for results: colours as "#rrggbbaa" (or [r, g, b, a] outside 0..1),
## vectors as arrays, numbers and booleans as they are.
static func encode(value: Variant) -> Variant:
	match typeof(value):
		TYPE_COLOR:
			var c: Color = value
			if c.r < 0.0 or c.g < 0.0 or c.b < 0.0 or c.r > 1.0 or c.g > 1.0 or c.b > 1.0:
				return [c.r, c.g, c.b, c.a]
			return "#" + c.to_html(true)
		TYPE_VECTOR2:
			var v2: Vector2 = value
			return [v2.x, v2.y]
		TYPE_VECTOR3:
			var v3: Vector3 = value
			return [v3.x, v3.y, v3.z]
		TYPE_VECTOR4:
			var v4: Vector4 = value
			return [v4.x, v4.y, v4.z, v4.w]
		TYPE_VECTOR2I:
			var i2: Vector2i = value
			return [i2.x, i2.y]
		TYPE_OBJECT:
			if value is Resource:
				var resource: Resource = value
				if not resource.resource_path.is_empty() and not resource.resource_path.contains("::"):
					return resource.resource_path
				return {"$resource": null, "class": resource.get_class()}
			return null
	return value
