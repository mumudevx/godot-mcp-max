@tool
extends RefCounted
## Reads Godot's text scene and resource formats (.tscn, .escn, .tres) as
## text, without loading them, and edits property lines of a scene's nodes.
##
## Loading a scene with ResourceLoader compiles every script it uses, keeps
## them in the resource cache and runs the static initialisers of @tool
## scripts (measured on Godot 4.7.2: 300 scenes took 894 ms cold and printed
## a @tool script's static initialiser; reading the same files as text took
## 11 ms). The batch and analysis tools that look across a project therefore
## read files with this parser: nothing is loaded, compiled, cached or run.
##
## parse() returns:
## {"kind": "scene" | "resource" | "", "uid", "type" (a resource's class),
##  "ext": {id: {"path", "uid", "type", "line"}},
##  "subs": {id: {"type", "line", "lines", "bytes", "props": {name: raw}}},
##  "nodes": [{"name", "path", "parent" (null for the root), "type",
##   "instance" (ext id or ""), "instance_placeholder", "groups", "index",
##   "props": {name: raw text}, "prop_lines": {name: [first, last]},
##   "line", "end"}],
##  "connections": [{"signal", "from", "to", "method", "flags", "binds"
##   (raw), "unbinds", "line"}],
##  "editable": [paths], "resource": {name: raw} ([resource] section),
##  "lines": line count, "errors": [text]}
## Line numbers are 0-based indexes into text.split("\n"); "end" is the
## index after a node's last property line.
##
## read_value() turns a stored value into a Variant without str_to_var():
## numbers, booleans, null, strings, StringName (&"..."), NodePath (^"..."),
## the math constructors ValueParser accepts, arrays and dictionaries of
## those, and ExtResource / SubResource references (returned as
## {"$ext": id} / {"$sub": id}). Anything else is not read (ok false).

const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")

const SCENE_EXTENSIONS: PackedStringArray = ["tscn", "escn"]
const RESOURCE_EXTENSIONS: PackedStringArray = ["tres"]
const SECTION_TAGS: PackedStringArray = ["gd_scene", "gd_resource", "ext_resource", "sub_resource", "node", "connection", "editable", "resource"]
const MAX_VALUE_DEPTH: int = 16


static func is_text_scene(path: String) -> bool:
	return SCENE_EXTENSIONS.has(path.get_extension().to_lower())


static func is_text_resource(path: String) -> bool:
	return RESOURCE_EXTENSIONS.has(path.get_extension().to_lower())


## Parses the text of a scene or resource file.
static func parse(text: String) -> Dictionary:
	var out: Dictionary = {
		"kind": "", "uid": "", "type": "", "ext": {}, "subs": {}, "nodes": [], "connections": [], "editable": [],
		"resource": {}, "errors": [],
	}
	var lines: PackedStringArray = text.split("\n")
	out["lines"] = lines.size()
	var ext: Dictionary = out["ext"]
	var subs: Dictionary = out["subs"]
	var nodes: Array = out["nodes"]
	var connections: Array = out["connections"]
	var editable: Array = out["editable"]
	var errors: Array = out["errors"]
	var section: Dictionary = {}
	var section_props: Dictionary = {}
	var section_lines: Dictionary = {}
	var node_paths: Dictionary = {}
	var i: int = 0
	var count: int = lines.size()
	while i < count:
		var line: String = lines[i]
		if line.begins_with("["):
			var header_text: String = line
			var header_start: int = i
			while not header_text.strip_edges().ends_with("]") and i + 1 < count and _depth(header_text) > 0:
				i += 1
				header_text += "\n" + lines[i]
			var header: Dictionary = parse_header(header_text)
			var tag: String = header["tag"]
			if not SECTION_TAGS.has(tag):
				errors.append("line %d: unknown section [%s" % [header_start + 1, tag])
				i += 1
				continue
			if not section.is_empty():
				section["end"] = _last_content_line(lines, header_start) + 1
			var attrs: Dictionary = header["attrs"]
			section = {}
			section_props = {}
			section_lines = {}
			match tag:
				"gd_scene":
					out["kind"] = "scene"
					out["uid"] = _string_attr(attrs, "uid")
				"gd_resource":
					out["kind"] = "resource"
					out["uid"] = _string_attr(attrs, "uid")
					out["type"] = _string_attr(attrs, "type")
				"ext_resource":
					var id: String = _string_attr(attrs, "id")
					ext[id] = {"path": _string_attr(attrs, "path"), "uid": _string_attr(attrs, "uid"), "type": _string_attr(attrs, "type"), "line": header_start}
				"sub_resource":
					var sub_key: String = _string_attr(attrs, "id")
					section = {"type": _string_attr(attrs, "type"), "line": header_start, "props": section_props, "prop_lines": section_lines}
					subs[sub_key] = section
				"node":
					var name: String = _string_attr(attrs, "name")
					var parent: Variant = null
					var node_path: String = "."
					if attrs.has("parent"):
						parent = _string_attr(attrs, "parent")
						node_path = name if str(parent) == "." else "%s/%s" % [str(parent), name]
					var instance: String = ""
					if attrs.has("instance"):
						instance = ext_id(str(attrs["instance"]))
					var groups: Array = []
					if attrs.has("groups"):
						var read: Dictionary = read_value(str(attrs["groups"]))
						if read["ok"] and read["value"] is Array:
							for group: Variant in read["value"]:
								groups.append(str(group))
					section = {
						"name": name, "path": node_path, "parent": parent, "type": _string_attr(attrs, "type"),
						"instance": instance, "instance_placeholder": _string_attr(attrs, "instance_placeholder"),
						"groups": groups, "index": _string_attr(attrs, "index").to_int() if attrs.has("index") else -1,
						"props": section_props, "prop_lines": section_lines, "line": header_start, "end": i + 1,
					}
					if node_paths.has(node_path):
						errors.append("line %d: a second node at %s" % [header_start + 1, node_path])
					node_paths[node_path] = true
					nodes.append(section)
				"connection":
					connections.append({
						"signal": _string_attr(attrs, "signal"), "from": _string_attr(attrs, "from"), "to": _string_attr(attrs, "to"),
						"method": _string_attr(attrs, "method"), "flags": str(attrs.get("flags", str(CONNECT_PERSIST))).to_int(),
						"binds": str(attrs.get("binds", "")), "unbinds": str(attrs.get("unbinds", "0")).to_int(), "line": header_start,
					})
				"editable":
					editable.append(_string_attr(attrs, "path"))
				"resource":
					section = {"line": header_start, "props": out["resource"], "prop_lines": section_lines}
					section_props = out["resource"]
			i += 1
			continue
		var stripped: String = line.strip_edges()
		if stripped.is_empty() or stripped.begins_with(";"):
			i += 1
			continue
		var eq: int = line.find(" = ")
		if eq <= 0:
			errors.append("line %d: not a property line" % [i + 1])
			i += 1
			continue
		var key: String = line.substr(0, eq)
		var value: String = line.substr(eq + 3)
		var first: int = i
		while _depth(value) > 0 and i + 1 < count:
			i += 1
			value += "\n" + lines[i]
		if not section.is_empty():
			section_props[key] = value
			section_lines[key] = [first, i]
			section["end"] = i + 1
		i += 1
	for sub_key: Variant in subs:
		var sub: Dictionary = subs[sub_key]
		var start: int = sub["line"]
		var stop: int = sub.get("end", start + 1)
		var bytes: int = 0
		for l: int in range(start, mini(stop, count)):
			bytes += lines[l].length() + 1
		sub["lines"] = stop - start
		sub["bytes"] = bytes
	return out


## The last line before index that is not blank (the end of the section
## before a header), or index - 1.
static func _last_content_line(lines: PackedStringArray, index: int) -> int:
	var j: int = index - 1
	while j > 0 and lines[j].strip_edges().is_empty():
		j -= 1
	return j


## Nesting depth left open at the end of text: brackets, braces and
## parentheses outside strings, plus one while a string is open.
static func _depth(text: String) -> int:
	var depth: int = 0
	var in_string: bool = false
	var escaped: bool = false
	for c: String in text:
		if in_string:
			if escaped:
				escaped = false
			elif c == "\\":
				escaped = true
			elif c == "\"":
				in_string = false
			continue
		match c:
			"\"":
				in_string = true
			"[", "(", "{":
				depth += 1
			"]", ")", "}":
				depth -= 1
	if in_string:
		return maxi(depth, 0) + 1
	return depth


## Parses a section header: {"tag", "attrs": {name: raw value text}}.
static func parse_header(text: String) -> Dictionary:
	var body: String = text.strip_edges()
	body = body.substr(1, body.length() - 2) if body.ends_with("]") else body.substr(1)
	var space: int = body.find(" ")
	var tag: String = body if space < 0 else body.substr(0, space)
	var attrs: Dictionary = {}
	if space < 0:
		return {"tag": tag, "attrs": attrs}
	var rest: String = body.substr(space + 1)
	var i: int = 0
	var n: int = rest.length()
	while i < n:
		while i < n and (rest[i] == " " or rest[i] == "\n"):
			i += 1
		var key_start: int = i
		while i < n and rest[i] != "=":
			i += 1
		if i >= n:
			break
		var key: String = rest.substr(key_start, i - key_start).strip_edges()
		i += 1
		var value_start: int = i
		var depth: int = 0
		var in_string: bool = false
		var escaped: bool = false
		while i < n:
			var c: String = rest[i]
			if in_string:
				if escaped:
					escaped = false
				elif c == "\\":
					escaped = true
				elif c == "\"":
					in_string = false
			elif c == "\"":
				in_string = true
			elif c == "[" or c == "(" or c == "{":
				depth += 1
			elif c == "]" or c == ")" or c == "}":
				depth -= 1
			elif c == " " and depth == 0:
				break
			i += 1
		attrs[key] = rest.substr(value_start, i - value_start)
	return {"tag": tag, "attrs": attrs}


static func _later_first(a: Array, b: Array) -> bool:
	var a_line: int = a[0]
	var b_line: int = b[0]
	return a_line > b_line


## The ext_resource id of an ExtResource("id") value, or "".
static func ext_id(raw: String) -> String:
	var read: Dictionary = read_value(raw)
	if read["ok"] and read["value"] is Dictionary:
		var ref: Dictionary = read["value"]
		return str(ref.get("$ext", ""))
	return ""


## The sub_resource id of a SubResource("id") value, or "".
static func sub_id(raw: String) -> String:
	var read: Dictionary = read_value(raw)
	if read["ok"] and read["value"] is Dictionary:
		var ref: Dictionary = read["value"]
		return str(ref.get("$sub", ""))
	return ""


static func _string_attr(attrs: Dictionary, key: String) -> String:
	if not attrs.has(key):
		return ""
	var read: Dictionary = read_value(str(attrs[key]))
	if read["ok"] and (read["value"] is String or read["value"] is StringName):
		return str(read["value"])
	return str(attrs[key])


# --- values -----------------------------------------------------------------------


## Reads a stored value. Returns {"ok": true, "value"} or {"ok": false}.
static func read_value(raw: String) -> Dictionary:
	return _read(raw.strip_edges(), 0)


static func _read(text: String, depth: int) -> Dictionary:
	if depth > MAX_VALUE_DEPTH or text.is_empty():
		return {"ok": false}
	match text:
		"null":
			return {"ok": true, "value": null}
		"true":
			return {"ok": true, "value": true}
		"false":
			return {"ok": true, "value": false}
		"inf":
			return {"ok": true, "value": INF}
		"-inf", "inf_neg":
			return {"ok": true, "value": -INF}
		"nan":
			return {"ok": true, "value": NAN}
	var first: String = text[0]
	if first == "\"" and text.ends_with("\"") and text.length() >= 2:
		return {"ok": true, "value": text.substr(1, text.length() - 2).c_unescape()}
	if text.begins_with("&\"") and text.ends_with("\""):
		return {"ok": true, "value": StringName(text.substr(2, text.length() - 3).c_unescape())}
	if text.begins_with("^\"") and text.ends_with("\""):
		return {"ok": true, "value": NodePath(text.substr(2, text.length() - 3).c_unescape())}
	if text.is_valid_int():
		return {"ok": true, "value": text.to_int()}
	if text.is_valid_float():
		return {"ok": true, "value": text.to_float()}
	if text.begins_with("ExtResource(") and text.ends_with(")"):
		var inner: Dictionary = _read(text.substr(12, text.length() - 13), depth + 1)
		if inner["ok"]:
			return {"ok": true, "value": {"$ext": str(inner["value"])}}
		return {"ok": false}
	if text.begins_with("SubResource(") and text.ends_with(")"):
		var sub_inner: Dictionary = _read(text.substr(12, text.length() - 13), depth + 1)
		if sub_inner["ok"]:
			return {"ok": true, "value": {"$sub": str(sub_inner["value"])}}
		return {"ok": false}
	if text.begins_with("NodePath(") and text.ends_with(")"):
		var path_inner: Dictionary = _read(text.substr(9, text.length() - 10), depth + 1)
		if path_inner["ok"]:
			return {"ok": true, "value": NodePath(str(path_inner["value"]))}
		return {"ok": false}
	if first == "[" and text.ends_with("]"):
		return _read_array(text.substr(1, text.length() - 2), depth)
	if text.begins_with("Array[") and text.ends_with("])"):
		var open: int = text.find("([")
		if open > 0:
			return _read_array(text.substr(open + 2, text.length() - open - 4), depth)
		return {"ok": false}
	if first == "{" and text.ends_with("}"):
		return _read_dictionary(text.substr(1, text.length() - 2), depth)
	if text.begins_with("Packed") and text.ends_with(")"):
		var paren: int = text.find("(")
		var kind: String = text.substr(0, paren)
		var items: Dictionary = _read_array(text.substr(paren + 1, text.length() - paren - 2), depth)
		if not items["ok"]:
			return items
		var list: Array = items["value"]
		match kind:
			"PackedStringArray":
				return {"ok": true, "value": PackedStringArray(list)}
			"PackedInt32Array":
				return {"ok": true, "value": PackedInt32Array(list)}
			"PackedInt64Array":
				return {"ok": true, "value": PackedInt64Array(list)}
			"PackedFloat32Array":
				return {"ok": true, "value": PackedFloat32Array(list)}
			"PackedFloat64Array":
				return {"ok": true, "value": PackedFloat64Array(list)}
		return {"ok": false}
	var constructor: Dictionary = ValueParser._read_constructor(text)
	if constructor["ok"]:
		var name: String = constructor["name"]
		var args: PackedFloat64Array = constructor["args"]
		var type: int = ValueParser.CONSTRUCTOR_TYPES[name]
		var built: Dictionary = ValueParser._from_components(args, type, "value", text, name)
		if built["ok"]:
			return {"ok": true, "value": built["value"]}
	return {"ok": false}


## Splits text at commas that are not nested or inside strings.
static func split_top(text: String, separator: String = ",") -> PackedStringArray:
	var parts: PackedStringArray = PackedStringArray()
	var depth: int = 0
	var in_string: bool = false
	var escaped: bool = false
	var start: int = 0
	for i: int in text.length():
		var c: String = text[i]
		if in_string:
			if escaped:
				escaped = false
			elif c == "\\":
				escaped = true
			elif c == "\"":
				in_string = false
			continue
		if c == "\"":
			in_string = true
		elif c == "[" or c == "(" or c == "{":
			depth += 1
		elif c == "]" or c == ")" or c == "}":
			depth -= 1
		elif c == separator and depth == 0:
			parts.append(text.substr(start, i - start))
			start = i + 1
	var last: String = text.substr(start)
	if not last.strip_edges().is_empty() or not parts.is_empty():
		parts.append(last)
	return parts


static func _read_array(body: String, depth: int) -> Dictionary:
	var out: Array = []
	if body.strip_edges().is_empty():
		return {"ok": true, "value": out}
	for part: String in split_top(body):
		var item: Dictionary = _read(part.strip_edges(), depth + 1)
		if not item["ok"]:
			return {"ok": false}
		out.append(item["value"])
	return {"ok": true, "value": out}


static func _read_dictionary(body: String, depth: int) -> Dictionary:
	var out: Dictionary = {}
	if body.strip_edges().is_empty():
		return {"ok": true, "value": out}
	for part: String in split_top(body):
		var pair: PackedStringArray = split_top(part, ":")
		if pair.size() != 2:
			return {"ok": false}
		var key: Dictionary = _read(pair[0].strip_edges(), depth + 1)
		var value: Dictionary = _read(pair[1].strip_edges(), depth + 1)
		if not key["ok"] or not value["ok"]:
			return {"ok": false}
		out[key["value"]] = value["value"]
	return {"ok": true, "value": out}


## The text a value is stored as: var_to_str() for the plain types it
## writes in the same form as the scene saver. Objects are not written.
static func write_value(value: Variant) -> String:
	return var_to_str(value)


# --- editing ---------------------------------------------------------------------


## Sets (or adds) the property lines of one node in the text of a scene.
## node is the parsed node entry of that text; values maps property names
## to stored value text. Returns the new text.
static func set_node_properties(text: String, node: Dictionary, values: Dictionary) -> String:
	var lines: PackedStringArray = text.split("\n")
	var prop_lines: Dictionary = node["prop_lines"]
	# Replace existing lines from the bottom up so indexes stay valid; add
	# new properties after the node's last line.
	var replacements: Array = []
	var additions: PackedStringArray = PackedStringArray()
	for key: Variant in values:
		var line_text: String = "%s = %s" % [str(key), str(values[key])]
		if prop_lines.has(key):
			var span: Array = prop_lines[key]
			var span_first: int = span[0]
			var span_last: int = span[1]
			replacements.append([span_first, span_last, line_text])
		else:
			additions.append(line_text)
	replacements.sort_custom(_later_first)
	var insert_at: int = node["end"]
	for replacement: Array in replacements:
		var first: int = replacement[0]
		var last: int = replacement[1]
		for k: int in range(last, first, -1):
			lines.remove_at(k)
		lines[first] = str(replacement[2])
		if first < insert_at:
			insert_at -= last - first
	for k: int in additions.size():
		lines.insert(insert_at + k, additions[k])
	return "\n".join(lines)
