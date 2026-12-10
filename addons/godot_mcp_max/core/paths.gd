@tool
extends RefCounted
## Path rules shared by the project tools.
##
## - Only res:// paths are accepted; a path without a scheme is relative to
##   res://. user://, other schemes and absolute paths are rejected.
## - Paths are normalised with simplify_path(); anything that still contains
##   ".." afterwards would leave the project and is rejected.
## - Hidden entries are names starting with "." (this includes .godot).
## - A folder holding a .gdignore file is listed but never descended into.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")

const ROOT: String = "res://"
const GDIGNORE: String = ".gdignore"
const MAX_SUGGESTIONS: int = 5
## Hard recursion limit for walks, against symbolic link loops.
const MAX_WALK_DEPTH: int = 64

const _REGEX_SPECIAL: String = "\\.^$|()[]{}*+?-/#&~"


## Returns the normalised "res://..." form of input (no trailing slash except
## for the root), or an invalid_params error.
static func normalize(input: String) -> Variant:
	var text: String = input.strip_edges()
	var rest: String = ""
	if text.begins_with(ROOT):
		rest = text.substr(ROOT.length())
	elif text.contains("://"):
		return Errors.invalid_params(
			"Only res:// paths are accepted; got %s." % input,
			"Use a res:// path, or a path relative to the project folder such as scenes/main.tscn."
		)
	elif _is_absolute(text):
		return Errors.invalid_params(
			"Absolute paths are not accepted; got %s." % input,
			"Use a res:// path, or a path relative to the project folder such as scenes/main.tscn."
		)
	else:
		rest = text
	var simplified: String = (ROOT + rest).simplify_path()
	if not simplified.begins_with(ROOT):
		return Errors.invalid_params("The path %s is outside the project." % input, "Use a path inside res://.")
	var rel: String = simplified.substr(ROOT.length())
	for part: String in rel.split("/", false):
		if part == "..":
			return Errors.invalid_params(
				"The path %s leaves the project folder." % input,
				"Paths may not go above res://; remove the \"..\" parts."
			)
	if rel.ends_with("/"):
		rel = rel.substr(0, rel.length() - 1)
	return ROOT + rel


static func _is_absolute(text: String) -> bool:
	if text.begins_with("/") or text.begins_with("\\"):
		return true
	# Windows drive letters: C:\ or C:/
	return text.length() >= 2 and text[1] == ":" and (text.length() == 2 or text[2] == "/" or text[2] == "\\")


## "res://a/b.gd" -> "a/b.gd"; the root becomes "".
static func relative(res_path: String) -> String:
	return res_path.substr(ROOT.length())


## "res://a/b.gd" -> "b.gd"; the root keeps its own name "res://".
static func entry_name(res_path: String) -> String:
	if res_path == ROOT:
		return ROOT
	return res_path.get_file()


static func join(dir: String, name: String) -> String:
	if dir == ROOT:
		return ROOT + name
	return dir + "/" + name


static func is_hidden_name(name: String) -> bool:
	return name.begins_with(".")


## *.import and *.uid files that the editor keeps next to resources.
static func is_sidecar(name: String) -> bool:
	return name.ends_with(".import") or name.ends_with(".uid")


static func dir_exists(res_path: String) -> bool:
	return DirAccess.dir_exists_absolute(res_path)


static func file_exists(res_path: String) -> bool:
	return FileAccess.file_exists(res_path) and not DirAccess.dir_exists_absolute(res_path)


static func is_ignored_dir(res_path: String) -> bool:
	return FileAccess.file_exists(join(res_path, GDIGNORE))


## not_found for a path, with up to five existing paths that look like it,
## taken from its nearest existing parent folder.
static func not_found(res_path: String, what: String = "path") -> Errors.McpError:
	var suggestions: Array = suggest(res_path)
	var hint: String = "Check the path with get_filesystem_tree or search_files."
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.not_found("No %s at %s." % [what, res_path], hint, {"path": res_path, "suggestions": suggestions})


static func suggest(res_path: String) -> Array:
	var missing: String = entry_name(res_path)
	var parent: String = res_path.get_base_dir()
	while parent != ROOT and parent.length() > ROOT.length() and not dir_exists(parent):
		missing = entry_name(parent)
		parent = parent.get_base_dir()
	if parent.length() < ROOT.length():
		parent = ROOT
	var listing: Dictionary = list_dir(parent, false)
	var scored: Array = []
	var lowered: String = missing.to_lower()
	for kind: String in ["dirs", "files"]:
		var names: PackedStringArray = listing[kind]
		for name: String in names:
			if is_sidecar(name):
				continue
			var score: float = lowered.similarity(name.to_lower())
			if score > 0.0:
				scored.append([score, join(parent, name)])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		if sa != sb:
			return sa > sb
		var pa: String = a[1]
		var pb: String = b[1]
		return pa < pb)
	var out: Array = []
	for item: Array in scored.slice(0, MAX_SUGGESTIONS):
		out.append(item[1])
	return out


## Lists one folder: {"dirs": PackedStringArray, "files": PackedStringArray},
## each sorted by name, case-insensitive. Hidden names are left out unless
## include_hidden is true.
static func list_dir(res_path: String, include_hidden: bool) -> Dictionary:
	var dirs: PackedStringArray = PackedStringArray()
	var files: PackedStringArray = PackedStringArray()
	var dir: DirAccess = DirAccess.open(res_path)
	if dir != null:
		dir.include_hidden = true
		dir.include_navigational = false
		for name: String in dir.get_directories():
			if include_hidden or not is_hidden_name(name):
				dirs.append(name)
		for name: String in dir.get_files():
			if include_hidden or not is_hidden_name(name):
				files.append(name)
	return {"dirs": sort_names(dirs), "files": sort_names(files)}


## Sorts case-insensitively; names equal apart from case are ordered by code
## point so the order is always the same.
static func sort_names(names: PackedStringArray) -> PackedStringArray:
	var arr: Array = Array(names)
	arr.sort_custom(compare_text)
	return PackedStringArray(arr)


static func compare_text(a: String, b: String) -> bool:
	var c: int = a.nocasecmp_to(b)
	if c != 0:
		return c < 0
	return a < b


## Every file below res_path (recursively), as res:// paths sorted
## case-insensitively. Folders with .gdignore are not entered; hidden entries
## are skipped unless include_hidden is true. *.import and *.uid files are
## skipped unless include_sidecars is true.
static func collect_files(res_path: String, include_hidden: bool, include_sidecars: bool) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	if is_ignored_dir(res_path):
		return out
	_collect(res_path, include_hidden, include_sidecars, out, 0)
	return sort_names(out)


static func _collect(dir: String, include_hidden: bool, include_sidecars: bool, out: PackedStringArray, depth: int) -> void:
	var listing: Dictionary = list_dir(dir, include_hidden)
	var files: PackedStringArray = listing["files"]
	for name: String in files:
		if include_sidecars or not is_sidecar(name):
			out.append(join(dir, name))
	if depth >= MAX_WALK_DEPTH:
		return
	var dirs: PackedStringArray = listing["dirs"]
	for name: String in dirs:
		var sub: String = join(dir, name)
		if not is_ignored_dir(sub):
			_collect(sub, include_hidden, include_sidecars, out, depth + 1)


## Compiles a glob into an anchored, case-insensitive RegEx. "*" matches
## within one path segment, "**" across segments ("**/" also matches no
## folder at all), "?" one character other than "/", and [abc] / [!abc] a
## character class. Returns null when the pattern cannot be compiled.
static func glob_to_regex(glob: String) -> RegEx:
	var out: String = "(?i)^"
	var i: int = 0
	var n: int = glob.length()
	while i < n:
		var c: String = glob[i]
		if c == "*":
			if i + 1 < n and glob[i + 1] == "*":
				if i + 2 < n and glob[i + 2] == "/":
					out += "(?:.*/)?"
					i += 3
				else:
					out += ".*"
					i += 2
				continue
			out += "[^/]*"
		elif c == "?":
			out += "[^/]"
		elif c == "[":
			var close: int = glob.find("]", i + 2)
			if close == -1:
				out += "\\["
			else:
				var body: String = glob.substr(i + 1, close - i - 1)
				var negate: bool = body.begins_with("!") or body.begins_with("^")
				if negate:
					body = body.substr(1)
				out += "[" + ("^" if negate else "") + body.replace("\\", "\\\\").replace("[", "\\[") + "]"
				i = close
		else:
			out += escape_regex(c)
		i += 1
	out += "$"
	var re: RegEx = RegEx.new()
	if re.compile(out, false) != OK:
		return null
	return re


## Escapes text so a RegEx matches it literally.
static func escape_regex(text: String) -> String:
	var out: String = ""
	for c: String in text:
		if _REGEX_SPECIAL.contains(c):
			out += "\\" + c
		else:
			out += c
	return out
