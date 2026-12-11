@tool
extends RefCounted
## Reads Godot shader source text without compiling it: the shader type, the
## #include directives and the uniform declarations with their hints,
## default values, groups and qualifiers (instance, global).
##
## The engine lists a valid shader's uniforms (Shader.get_shader_uniform_list)
## with their property types, but not the hint names as written (a
## source_color sampler and a hint_normal sampler look the same), not
## instance or global uniforms, and their default values only with a real
## renderer (the headless dummy renderer returns null for every default,
## verified on Godot 4.7.2). This reader fills those gaps from the text, and
## works for shaders that do not compile.
##
## Used by the editor and by the game bridge, so it uses no editor classes.

const SHADER_TYPES: PackedStringArray = ["spatial", "canvas_item", "particles", "sky", "fog"]
const INCLUDE_EXTENSIONS: PackedStringArray = ["gdshaderinc"]
## Includes deeper than this are not followed (the engine refuses deep
## recursion too).
const MAX_INCLUDE_DEPTH: int = 8
const PRECISIONS: PackedStringArray = ["lowp", "mediump", "highp"]
const VECTOR_SIZES: Dictionary[String, int] = {
	"vec2": 2, "vec3": 3, "vec4": 4,
	"ivec2": 2, "ivec3": 3, "ivec4": 4,
	"uvec2": 2, "uvec3": 3, "uvec4": 4,
	"bvec2": 2, "bvec3": 3, "bvec4": 4,
}
const MATRIX_SIZES: Dictionary[String, int] = {"mat2": 2, "mat3": 3, "mat4": 4}


## Replaces comments with spaces, keeping every newline, so line numbers and
## columns stay the same.
static func strip_comments(text: String) -> String:
	var out: PackedStringArray = PackedStringArray()
	var i: int = 0
	var n: int = text.length()
	var start: int = 0
	while i < n:
		var c: String = text[i]
		if c == "\"":
			# Strings appear only in #include directives; skip them whole.
			var end: int = text.find("\"", i + 1)
			var newline: int = text.find("\n", i + 1)
			if end < 0 or (newline >= 0 and newline < end):
				i += 1
				continue
			i = end + 1
			continue
		if c == "/" and i + 1 < n and text[i + 1] == "/":
			out.append(text.substr(start, i - start))
			var line_end: int = text.find("\n", i)
			if line_end < 0:
				line_end = n
			out.append(" ".repeat(line_end - i))
			i = line_end
			start = i
			continue
		if c == "/" and i + 1 < n and text[i + 1] == "*":
			out.append(text.substr(start, i - start))
			var block_end: int = text.find("*/", i + 2)
			var stop: int = n if block_end < 0 else block_end + 2
			var block: String = text.substr(i, stop - i)
			var blank: PackedStringArray = PackedStringArray()
			for ch: String in block:
				blank.append("\n" if ch == "\n" else " ")
			out.append("".join(blank))
			i = stop
			start = i
			continue
		i += 1
	out.append(text.substr(start))
	return "".join(out)


## The shader_type declaration: {"type": the name or "", "line": 1-based line
## or 0 when there is none}. Only the first statement counts, as for the
## engine.
static func shader_type(text: String) -> Dictionary:
	var clean: String = strip_comments(text)
	var lines: PackedStringArray = clean.split("\n")
	var re: RegEx = RegEx.create_from_string("^\\s*shader_type\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*;")
	for i: int in lines.size():
		var line: String = lines[i]
		if line.strip_edges().is_empty() or line.strip_edges().begins_with("#"):
			continue
		var found: RegExMatch = re.search(line)
		if found != null:
			return {"type": found.get_string(1), "line": i + 1}
		return {"type": "", "line": 0}
	return {"type": "", "line": 0}


## The #include directives: [{"include": the path as written, "path": the
## res:// path it names (relative paths resolved against from_path), "line"}].
static func includes(text: String, from_path: String = "") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var re: RegEx = RegEx.create_from_string("^\\s*#\\s*include\\s+\"([^\"]*)\"")
	var lines: PackedStringArray = strip_comments(text).split("\n")
	for i: int in lines.size():
		var found: RegExMatch = re.search(lines[i])
		if found != null:
			var raw: String = found.get_string(1)
			out.append({"include": raw, "path": resolve_include(raw, from_path), "line": i + 1})
	return out


## The res:// path an #include names: res:// and uid:// paths as they are
## (uid:// resolved when known), others relative to the folder of from_path.
static func resolve_include(raw: String, from_path: String) -> String:
	if raw.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(raw)
		if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
		return raw
	if raw.begins_with("res://"):
		return raw.simplify_path()
	var base: String = from_path.get_base_dir() if not from_path.is_empty() else "res://"
	return base.path_join(raw).simplify_path()


## The text with relative #include paths made absolute, every line kept in
## place. A Shader compiled from text has no path of its own, so relative
## includes would not resolve.
static func absolute_includes(text: String, from_path: String) -> String:
	if from_path.is_empty():
		return text
	var re: RegEx = RegEx.create_from_string("^(\\s*#\\s*include\\s+\")([^\"]*)(\".*)$")
	var lines: PackedStringArray = text.split("\n")
	var changed: bool = false
	for i: int in lines.size():
		var found: RegExMatch = re.search(lines[i])
		if found == null:
			continue
		var raw: String = found.get_string(2)
		if raw.begins_with("res://") or raw.begins_with("uid://"):
			continue
		lines[i] = found.get_string(1) + resolve_include(raw, from_path) + found.get_string(3)
		changed = true
	return "\n".join(lines) if changed else text


## Problems the preprocessor would hit, which the engine does not report in
## words (it compiles the unprocessed text and fails on the first "#"):
## missing include files and unbalanced #if / #endif. Returns [{"line",
## "message", "file"?}].
static func preprocessor_problems(text: String, from_path: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for entry: Dictionary in includes(text, from_path):
		var path: String = entry["path"]
		if not path.begins_with("res://") or not FileAccess.file_exists(path):
			out.append({"line": entry["line"], "message": "Shader include file does not exist: %s." % entry["include"]})
		elif not INCLUDE_EXTENSIONS.has(path.get_extension().to_lower()):
			out.append({"line": entry["line"], "message": "Shader include must be a .gdshaderinc file: %s." % entry["include"]})
	var open: Array[int] = []
	var directive: RegEx = RegEx.create_from_string("^\\s*#\\s*([a-z]+)")
	var lines: PackedStringArray = strip_comments(text).split("\n")
	for i: int in lines.size():
		var found: RegExMatch = directive.search(lines[i])
		if found == null:
			continue
		match found.get_string(1):
			"if", "ifdef", "ifndef":
				open.append(i + 1)
			"elif", "else":
				if open.is_empty():
					out.append({"line": i + 1, "message": "#%s without #if." % found.get_string(1)})
			"endif":
				if open.is_empty():
					out.append({"line": i + 1, "message": "#endif without #if."})
				else:
					open.pop_back()
	for line: int in open:
		out.append({"line": line, "message": "Unterminated conditional directive: #if without #endif."})
	return out


## The uniforms declared in text and in the files it includes, in order:
## [{"name", "type" (the shader type, for example "vec4"), "qualifier" (""
## | "instance" | "global"), "array_size" (-1 when not an array, 0 for
## unsized), "hints" (PackedStringArray as written), "default_text" ("" when
## none), "group" ("" when none), "line", "file" ("" for the shader itself)}].
static func uniforms(text: String, from_path: String = "") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	_collect_uniforms(text, from_path, "", out, 0, {"group": ""})
	return out


static func _collect_uniforms(text: String, from_path: String, file: String, out: Array[Dictionary], depth: int, state: Dictionary) -> void:
	if depth > MAX_INCLUDE_DEPTH:
		return
	var clean: String = strip_comments(text)
	var include_lines: Dictionary[int, String] = {}
	for entry: Dictionary in includes(text, from_path):
		var include_line: int = entry["line"]
		include_lines[include_line] = str(entry["path"])
	# Preprocessor lines end no statement; blank them out, keeping includes'
	# positions to splice their uniforms in at the right place.
	var lines: PackedStringArray = clean.split("\n")
	for i: int in lines.size():
		if lines[i].strip_edges().begins_with("#"):
			lines[i] = " ".repeat(lines[i].length())
	var statements: Array[Dictionary] = _top_level_statements("\n".join(lines))
	var pending_includes: Array[int] = []
	pending_includes.assign(include_lines.keys())
	pending_includes.sort()
	var uniform_re: RegEx = RegEx.create_from_string(
		"^(?:(global|instance)\\s+)?uniform\\s+(?:(lowp|mediump|highp)\\s+)?([A-Za-z_][A-Za-z0-9_]*)\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*(?:\\[\\s*([0-9]*)\\s*\\])?\\s*(.*)$"
	)
	var group_re: RegEx = RegEx.create_from_string("^group_uniforms(?:\\s+([A-Za-z_][A-Za-z0-9_.]*))?$")
	for statement: Dictionary in statements:
		var line: int = statement["line"]
		while not pending_includes.is_empty() and pending_includes[0] < line:
			var next_line: int = pending_includes.pop_front()
			var include_path: String = include_lines[next_line]
			if FileAccess.file_exists(include_path):
				_collect_uniforms(FileAccess.get_file_as_string(include_path), include_path, include_path, out, depth + 1, state)
		var body: String = str(statement["text"]).strip_edges()
		var group_match: RegExMatch = group_re.search(body)
		if group_match != null:
			state["group"] = group_match.get_string(1).replace(".", "/")
			continue
		var found: RegExMatch = uniform_re.search(body)
		if found == null:
			continue
		var rest: String = found.get_string(6).strip_edges()
		var hints_text: String = ""
		var default_text: String = ""
		var eq: int = _top_level_find(rest, "=")
		if eq >= 0:
			default_text = rest.substr(eq + 1).strip_edges()
			rest = rest.substr(0, eq).strip_edges()
		if rest.begins_with(":"):
			hints_text = rest.substr(1).strip_edges()
		var array_size: int = -1
		if body.contains("["):
			array_size = int(found.get_string(5)) if not found.get_string(5).is_empty() else 0
		out.append({
			"name": found.get_string(4),
			"type": found.get_string(3),
			"qualifier": found.get_string(1),
			"array_size": array_size,
			"hints": _split_top_level(hints_text),
			"default_text": default_text,
			"group": state["group"],
			"line": line,
			"file": file,
		})
	for rest_line: int in pending_includes:
		var rest_path: String = include_lines[rest_line]
		if FileAccess.file_exists(rest_path):
			_collect_uniforms(FileAccess.get_file_as_string(rest_path), rest_path, rest_path, out, depth + 1, state)


## Top-level statements of comment-free text: [{"text", "line"}]. A
## statement ends at ";" outside braces and parentheses, or at the "}" that
## closes a top-level block (a function body).
static func _top_level_statements(text: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var depth: int = 0
	var parens: int = 0
	var start: int = 0
	var line: int = 1
	var start_line: int = -1
	for i: int in text.length():
		var c: String = text[i]
		if start_line < 0 and not c.strip_edges().is_empty():
			start_line = line
		match c:
			"\n":
				line += 1
			"(":
				parens += 1
			")":
				parens = maxi(0, parens - 1)
			"{":
				depth += 1
			"}":
				depth = maxi(0, depth - 1)
				if depth == 0:
					start = i + 1
					start_line = -1
			";":
				if depth == 0 and parens == 0:
					out.append({"text": text.substr(start, i - start), "line": maxi(start_line, 1)})
					start = i + 1
					start_line = -1
	return out


## Index of the first char outside parentheses and braces, or -1.
static func _top_level_find(text: String, char_text: String) -> int:
	var depth: int = 0
	for i: int in text.length():
		var c: String = text[i]
		if c == "(" or c == "{" or c == "[":
			depth += 1
		elif c == ")" or c == "}" or c == "]":
			depth -= 1
		elif c == char_text and depth == 0:
			return i
	return -1


## Splits at commas outside parentheses; parts are trimmed, empty ones dropped.
static func _split_top_level(text: String) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var depth: int = 0
	var start: int = 0
	for i: int in text.length():
		var c: String = text[i]
		if c == "(":
			depth += 1
		elif c == ")":
			depth -= 1
		elif c == "," and depth == 0:
			var part: String = text.substr(start, i - start).strip_edges()
			if not part.is_empty():
				out.append(part)
			start = i + 1
	var last: String = text.substr(start).strip_edges()
	if not last.is_empty():
		out.append(last)
	return out


## True when the hints include source_color (the uniform is a Color).
static func has_color_hint(hints: PackedStringArray) -> bool:
	for hint: String in hints:
		if hint == "source_color" or hint.begins_with("source_color"):
			return true
	return false


## The value of a uniform's default as the material reports it (float, int,
## bool, Vector2/3/4, Color for source_color vectors, Vector2i/3i/4i,
## Transform2D, Basis, Projection), or null when there is no default or it
## is not a plain literal.
static func default_value(uniform: Dictionary) -> Variant:
	var text: String = str(uniform.get("default_text", "")).strip_edges()
	var array_size: int = uniform.get("array_size", -1)
	if text.is_empty() or array_size >= 0:
		return null
	var type: String = uniform["type"]
	var hints: PackedStringArray = uniform.get("hints", PackedStringArray())
	var color: bool = has_color_hint(hints)
	match type:
		"float":
			return _number(text)
		"int", "uint":
			var value: Variant = _number(text)
			if value == null:
				return null
			var whole: float = value
			return int(whole)
		"bool":
			if text == "true":
				return true
			if text == "false":
				return false
			return null
	var args: Variant = _constructor_args(text, type)
	if args == null:
		return null
	var values: PackedFloat64Array = args
	if VECTOR_SIZES.has(type):
		var size: int = VECTOR_SIZES[type]
		if values.size() == 1:
			var single: float = values[0]
			values = PackedFloat64Array()
			for i: int in size:
				values.append(single)
		if values.size() != size:
			return null
		var prefix: String = type.substr(0, 1)
		if prefix == "b":
			var bits: int = 0
			for i: int in size:
				if values[i] != 0.0:
					bits |= 1 << i
			return bits
		if prefix == "i" or prefix == "u":
			match size:
				2:
					return Vector2i(int(values[0]), int(values[1]))
				3:
					return Vector3i(int(values[0]), int(values[1]), int(values[2]))
				_:
					return Vector4i(int(values[0]), int(values[1]), int(values[2]), int(values[3]))
		match size:
			2:
				return Vector2(values[0], values[1])
			3:
				if color:
					return Color(values[0], values[1], values[2], 1.0)
				return Vector3(values[0], values[1], values[2])
			_:
				if color:
					return Color(values[0], values[1], values[2], values[3])
				return Vector4(values[0], values[1], values[2], values[3])
	if MATRIX_SIZES.has(type):
		var n: int = MATRIX_SIZES[type]
		var m: PackedFloat64Array = PackedFloat64Array()
		if values.size() == 1:
			for column: int in n:
				for row: int in n:
					m.append(values[0] if column == row else 0.0)
		elif values.size() == n * n:
			m = values
		else:
			return null
		match n:
			2:
				return Transform2D(Vector2(m[0], m[1]), Vector2(m[2], m[3]), Vector2.ZERO)
			3:
				return Basis(Vector3(m[0], m[1], m[2]), Vector3(m[3], m[4], m[5]), Vector3(m[6], m[7], m[8]))
			_:
				return Projection(Vector4(m[0], m[1], m[2], m[3]), Vector4(m[4], m[5], m[6], m[7]), Vector4(m[8], m[9], m[10], m[11]), Vector4(m[12], m[13], m[14], m[15]))
	return null


## A float from a shader number literal ("1.0", "2", "3u", "1e-3", "-0.5",
## "0.5f"), or null.
static func _number(text: String) -> Variant:
	var t: String = text.strip_edges()
	if t.ends_with("u") or t.ends_with("f"):
		t = t.substr(0, t.length() - 1)
	if t.is_valid_float() or t.is_valid_int():
		return t.to_float()
	if t.begins_with("0x") and t.substr(2).is_valid_hex_number():
		return float(t.substr(2).hex_to_int())
	return null


## The numbers of "type(a, b, ...)" (type must match), or null. Booleans
## count as 0 and 1; vector arguments ("mat2(vec2(1.0, 0.0), ...)") add
## their components.
static func _constructor_args(text: String, type: String) -> Variant:
	var re: RegEx = RegEx.create_from_string("^%s\\s*\\((.*)\\)$" % type)
	var found: RegExMatch = re.search(text.strip_edges())
	if found == null:
		return null
	var vector: RegEx = RegEx.create_from_string("^([biu]?vec[234])\\s*\\(")
	var out: PackedFloat64Array = PackedFloat64Array()
	for part: String in _split_top_level(found.get_string(1)):
		var inner: RegExMatch = vector.search(part)
		if part == "true":
			out.append(1.0)
		elif part == "false":
			out.append(0.0)
		elif inner != null:
			var components: Variant = _constructor_args(part, inner.get_string(1))
			if components == null:
				return null
			var list: PackedFloat64Array = components
			out.append_array(list)
		else:
			var value: Variant = _number(part)
			if value == null:
				return null
			var number: float = value
			out.append(number)
	return out
