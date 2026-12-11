@tool
extends RefCounted
## Read-only file tools: get_filesystem_tree, search_files, search_in_files.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const Fuzzy := preload("res://addons/godot_mcp_max/core/fuzzy.gd")

const TREE_MAX_DEPTH: int = 20
const TREE_DEFAULT_DEPTH: int = 3
const TREE_MAX_ENTRIES: int = 10000
const TREE_DEFAULT_ENTRIES: int = 2000
const MAX_PATTERNS: int = 100

const SEARCH_MAX_LIMIT: int = 1000
const SEARCH_DEFAULT_LIMIT: int = 100
const MATCH_MODES: PackedStringArray = ["substring", "glob", "fuzzy"]

const GREP_MAX_LIMIT: int = 2000
const GREP_DEFAULT_LIMIT: int = 200
const GREP_MAX_CONTEXT: int = 5
const GREP_MAX_FILE_BYTES: int = 2 * 1024 * 1024
const GREP_MAX_LINE_CHARS: int = 400
const GREP_DEFAULT_EXTENSIONS: PackedStringArray = [
	"gd", "cs", "tscn", "tres", "gdshader", "gdshaderinc", "cfg", "godot", "json", "md", "txt",
]
const UTF8_BOM: PackedByteArray = [0xef, 0xbb, 0xbf]


## Collects error messages the engine logs while it is registered, so the
## reason of a failed RegEx compile can be returned to the caller.
class ErrorCapture:
	extends Logger

	var _mutex: Mutex = Mutex.new()
	var _messages: PackedStringArray = PackedStringArray()

	func _log_error(
		_function: String,
		_file: String,
		_line: int,
		code: String,
		rationale: String,
		_editor_notify: bool,
		_error_type: int,
		_script_backtraces: Array[ScriptBacktrace]
	) -> void:
		_mutex.lock()
		_messages.append(rationale if not rationale.is_empty() else code)
		_mutex.unlock()

	func messages() -> PackedStringArray:
		_mutex.lock()
		var out: PackedStringArray = _messages.duplicate()
		_mutex.unlock()
		return out


func register(router: CommandRouter) -> void:
	router.register("get_filesystem_tree", get_filesystem_tree)
	router.register("search_files", search_files)
	router.register("search_in_files", search_in_files)


# --- get_filesystem_tree ---------------------------------------------------


## Returns {"root": <folder>, "total_entries", "returned_entries",
## "truncated"}. See docs/wiki/Project.md for the folder and file shapes.
func get_filesystem_tree(params: Dictionary) -> Variant:
	var path: Variant = _folder_param(params)
	if path is Errors.McpError:
		return path
	var max_depth: Variant = Params.optional_int(params, "max_depth", TREE_DEFAULT_DEPTH, 1, TREE_MAX_DEPTH)
	if max_depth is Errors.McpError:
		return max_depth
	var max_entries: Variant = Params.optional_int(params, "max_entries", TREE_DEFAULT_ENTRIES, 1, TREE_MAX_ENTRIES)
	if max_entries is Errors.McpError:
		return max_entries
	var include_hidden: Variant = Params.optional_bool(params, "include_hidden", false)
	if include_hidden is Errors.McpError:
		return include_hidden
	var include_import_files: Variant = Params.optional_bool(params, "include_import_files", false)
	if include_import_files is Errors.McpError:
		return include_import_files
	var include: Variant = _patterns(params, "include")
	if include is Errors.McpError:
		return include
	var exclude: Variant = _patterns(params, "exclude")
	if exclude is Errors.McpError:
		return exclude
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready

	var walk: TreeWalk = TreeWalk.new()
	walk.max_depth = max_depth
	walk.max_entries = max_entries
	walk.include_hidden = include_hidden
	walk.include_import_files = include_import_files
	walk.include = include
	walk.exclude = exclude
	var root_path: String = path
	var root: Dictionary = walk.run(root_path)
	return {
		"root": root,
		"total_entries": walk.total,
		"returned_entries": walk.emitted,
		"truncated": walk.total > walk.emitted,
	}


## Breadth-first walk, so a small max_entries keeps the shallow entries.
## Folders that do not fit are still walked to count total entries.
class TreeWalk:
	extends RefCounted

	var max_depth: int = 3
	var max_entries: int = 2000
	var include_hidden: bool = false
	var include_import_files: bool = false
	var include: Array[RegEx] = []
	var exclude: Array[RegEx] = []
	var total: int = 0
	var emitted: int = 0

	func run(path: String) -> Dictionary:
		var root: Dictionary = {"name": Paths.entry_name(path), "path": path}
		# Each item: [folder Dictionary or null when not emitted, path, depth].
		var queue: Array = [[root, path, 1]]
		var head: int = 0
		while head < queue.size():
			var item: Array = queue[head]
			head += 1
			var folder: Variant = item[0]
			var folder_path: String = item[1]
			var depth: int = item[2]
			_visit(folder, folder_path, depth, queue)
		return root

	func _visit(folder: Variant, path: String, depth: int, queue: Array) -> void:
		var emit: bool = folder is Dictionary
		var out: Dictionary = {}
		if emit:
			out = folder
		if Paths.is_ignored_dir(path):
			if emit:
				out["dirs"] = []
				out["files"] = []
				out["file_count"] = 0
				out["ignored"] = true
			return
		var listing: Dictionary = Paths.list_dir(path, include_hidden)
		var dir_names: PackedStringArray = listing["dirs"]
		var file_names: PackedStringArray = listing["files"]
		var files: Array = []
		var dirs: Array = []
		if emit:
			out["dirs"] = dirs
			out["files"] = files
		if depth >= max_depth:
			if emit and not dir_names.is_empty():
				out.erase("dirs")
				out["dirs_omitted"] = dir_names.size()
		else:
			for name: String in dir_names:
				var sub: String = Paths.join(path, name)
				total += 1
				var child: Variant = null
				if emit and emitted < max_entries:
					emitted += 1
					var child_dict: Dictionary = {"name": name, "path": sub}
					dirs.append(child_dict)
					child = child_dict
				queue.append([child, sub, depth + 1])
		var count: int = 0
		for name: String in file_names:
			if not _file_wanted(name):
				continue
			count += 1
			total += 1
			if emit and emitted < max_entries:
				emitted += 1
				var file_path: String = Paths.join(path, name)
				files.append({"name": name, "type": EditorFiles.file_type(file_path)})
		if emit:
			out["file_count"] = count

	func _file_wanted(name: String) -> bool:
		if not include_import_files and Paths.is_sidecar(name):
			return false
		if not include.is_empty():
			var hit: bool = false
			for re: RegEx in include:
				if re.search(name) != null:
					hit = true
					break
			if not hit:
				return false
		for re: RegEx in exclude:
			if re.search(name) != null:
				return false
		return true


# --- search_files ----------------------------------------------------------


## Returns {"matches": [{"path", "type", "score"?}], "total", "truncated"}.
func search_files(params: Dictionary) -> Variant:
	var query: Variant = Params.required_string(params, "query")
	if query is Errors.McpError:
		return query
	var mode: Variant = Params.optional_enum(params, "match", "substring", MATCH_MODES)
	if mode is Errors.McpError:
		return mode
	var path: Variant = _folder_param(params)
	if path is Errors.McpError:
		return path
	var types: Variant = Params.optional_string_array(params, "types", PackedStringArray(), MAX_PATTERNS)
	if types is Errors.McpError:
		return types
	var extensions: Variant = _extensions(params, PackedStringArray())
	if extensions is Errors.McpError:
		return extensions
	var limit: Variant = Params.optional_int(params, "limit", SEARCH_DEFAULT_LIMIT, 1, SEARCH_MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var include_hidden: Variant = Params.optional_bool(params, "include_hidden", false)
	if include_hidden is Errors.McpError:
		return include_hidden
	var text: String = query
	var root_path: String = path
	var hidden: bool = include_hidden
	var glob: RegEx = null
	if mode == "glob":
		glob = Paths.glob_to_regex(text)
		if glob == null:
			return Errors.invalid_params("The glob pattern %s is not valid." % text)
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready

	var ext_list: PackedStringArray = extensions
	var type_list: PackedStringArray = types
	var include_sidecars: bool = ext_list.has("import") or ext_list.has("uid")
	# A pattern without "/" is matched against the file name at any depth.
	var glob_on_name: bool = not text.contains("/")
	var matches: Array = []
	for file: String in Paths.collect_files(root_path, hidden, include_sidecars, _skip_dirs(root_path)):
		if not ext_list.is_empty() and not ext_list.has(file.get_extension().to_lower()):
			continue
		var type: String = EditorFiles.file_type(file)
		if not type_list.is_empty() and not _type_wanted(type, type_list):
			continue
		var rel: String = Paths.relative(file)
		match mode:
			"substring":
				if rel.findn(text) != -1:
					matches.append({"path": file, "type": type})
			"glob":
				if glob.search(rel.get_file() if glob_on_name else rel) != null:
					matches.append({"path": file, "type": type})
			"fuzzy":
				var score: int = Fuzzy.score(text, rel)
				if score > 0:
					matches.append({"path": file, "type": type, "score": score})
	if mode == "fuzzy":
		matches.sort_custom(_by_score_then_path)
	var max_results: int = limit
	var total: int = matches.size()
	return {
		"matches": matches.slice(0, max_results),
		"total": total,
		"truncated": total > max_results,
	}


static func _by_score_then_path(a: Dictionary, b: Dictionary) -> bool:
	var sa: int = a["score"]
	var sb: int = b["score"]
	if sa != sb:
		return sa > sb
	var pa: String = a["path"]
	var pb: String = b["path"]
	return Paths.compare_text(pa, pb)


static func _type_wanted(type: String, wanted: PackedStringArray) -> bool:
	for w: String in wanted:
		if EditorFiles.type_matches(type, w):
			return true
	return false


# --- search_in_files -------------------------------------------------------


## Returns {"matches": [{"path", "line", "column", "text", "before"?,
## "after"?, "text_truncated"?}], "files_searched", "files_matched",
## "skipped", "truncated"}.
func search_in_files(params: Dictionary) -> Variant:
	var query: Variant = Params.required_string(params, "query")
	if query is Errors.McpError:
		return query
	var is_regex: Variant = Params.optional_bool(params, "regex", false)
	if is_regex is Errors.McpError:
		return is_regex
	var case_sensitive: Variant = Params.optional_bool(params, "case_sensitive", false)
	if case_sensitive is Errors.McpError:
		return case_sensitive
	var whole_word: Variant = Params.optional_bool(params, "whole_word", false)
	if whole_word is Errors.McpError:
		return whole_word
	var path: Variant = _folder_param(params)
	if path is Errors.McpError:
		return path
	var extensions: Variant = _extensions(params, GREP_DEFAULT_EXTENSIONS)
	if extensions is Errors.McpError:
		return extensions
	var context_lines: Variant = Params.optional_int(params, "context_lines", 0, 0, GREP_MAX_CONTEXT)
	if context_lines is Errors.McpError:
		return context_lines
	var limit: Variant = Params.optional_int(params, "limit", GREP_DEFAULT_LIMIT, 1, GREP_MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var include_hidden: Variant = Params.optional_bool(params, "include_hidden", false)
	if include_hidden is Errors.McpError:
		return include_hidden

	var text: String = query
	var regex: RegEx = null
	if is_regex or whole_word:
		var pattern: String = text if is_regex else Paths.escape_regex(text)
		var prefix: String = ""
		var suffix: String = ""
		if whole_word:
			prefix = "(?<!\\w)(?:"
			suffix = ")(?!\\w)"
		if not case_sensitive:
			prefix = "(?i)" + prefix
		if is_regex:
			# Check the caller's pattern alone, so the reason and offset refer
			# to it and the wrapper cannot hide unbalanced parentheses.
			var own: Variant = _compile_regex(pattern)
			if own is Errors.McpError:
				return own
		var compiled: Variant = _compile_regex(prefix + pattern + suffix)
		if compiled is Errors.McpError:
			return compiled
		regex = compiled

	var ext_list: PackedStringArray = extensions
	var include_sidecars: bool = ext_list.has("import") or ext_list.has("uid")
	var context: int = context_lines
	var max_matches: int = limit
	var matches: Array = []
	var files_searched: int = 0
	var files_matched: int = 0
	var skipped: int = 0
	var truncated: bool = false
	var root_path: String = path
	var hidden: bool = include_hidden
	for file: String in Paths.collect_files(root_path, hidden, include_sidecars, _skip_dirs(root_path)):
		if not ext_list.is_empty() and not ext_list.has(file.get_extension().to_lower()):
			continue
		var content: Variant = _read_text(file)
		if content == null:
			skipped += 1
			continue
		files_searched += 1
		var content_text: String = content
		var lines: PackedStringArray = _split_lines(content_text)
		var matched_here: bool = false
		for i: int in lines.size():
			var line: String = lines[i]
			var column: int = -1
			if regex != null:
				var found: RegExMatch = regex.search(line)
				if found != null:
					column = found.get_start()
			elif case_sensitive:
				column = line.find(text)
			else:
				column = line.findn(text)
			if column < 0:
				continue
			if matches.size() >= max_matches:
				truncated = true
				break
			matched_here = true
			var entry: Dictionary = {"path": file, "line": i + 1, "column": column + 1}
			if line.length() > GREP_MAX_LINE_CHARS:
				entry["text"] = line.substr(0, GREP_MAX_LINE_CHARS)
				entry["text_truncated"] = true
			else:
				entry["text"] = line
			if context > 0:
				entry["before"] = _context(lines, i - context, i)
				entry["after"] = _context(lines, i + 1, i + 1 + context)
			matches.append(entry)
		if matched_here:
			files_matched += 1
		if truncated:
			break
	return {
		"matches": matches,
		"files_searched": files_searched,
		"files_matched": files_matched,
		"skipped": skipped,
		"truncated": truncated,
	}


## Compiles pattern, or returns invalid_params with the engine's reason.
static func _compile_regex(pattern: String) -> Variant:
	var re: RegEx = RegEx.new()
	if re.compile(pattern, false) == OK:
		return re
	# The engine reports the reason only by logging it; compile once more
	# with a logger attached to capture it.
	var capture: ErrorCapture = ErrorCapture.new()
	OS.add_logger(capture)
	re.compile(pattern, true)
	OS.remove_logger(capture)
	var reasons: PackedStringArray = capture.messages()
	var reason: String = reasons[reasons.size() - 1] if not reasons.is_empty() else ""
	# The engine writes "<offset>: <message>".
	var colon: int = reason.find(": ")
	if colon > 0 and reason.substr(0, colon).is_valid_int():
		reason = "%s at offset %s" % [reason.substr(colon + 2), reason.substr(0, colon)]
	var message: String = "The regular expression is not valid"
	if not reason.is_empty():
		message += ": " + reason
	return Errors.invalid_params(
		message + ".",
		"Patterns use PCRE2 syntax. Set regex to false to search for the text literally.",
		{"reason": reason}
	)


## The file as text, or null when it is larger than GREP_MAX_FILE_BYTES,
## unreadable, or not valid UTF-8 (NUL bytes count as invalid).
static func _read_text(path: String) -> Variant:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var size: int = file.get_length()
	if size > GREP_MAX_FILE_BYTES:
		return null
	var bytes: PackedByteArray = file.get_buffer(size)
	file.close()
	if bytes.size() >= 3 and bytes.slice(0, 3) == UTF8_BOM:
		bytes = bytes.slice(3)
	if bytes.has(0):
		return null
	var text: String = bytes.get_string_from_utf8()
	# Invalid sequences decode to U+FFFD, so the round trip differs.
	if text.to_utf8_buffer() != bytes:
		return null
	return text


static func _split_lines(text: String) -> PackedStringArray:
	var lines: PackedStringArray = text.split("\n")
	if text.ends_with("\n"):
		lines.resize(lines.size() - 1)
	for i: int in lines.size():
		if lines[i].ends_with("\r"):
			lines[i] = lines[i].substr(0, lines[i].length() - 1)
	return lines


static func _context(lines: PackedStringArray, from: int, to: int) -> Array:
	var out: Array = []
	for i: int in range(maxi(from, 0), mini(to, lines.size())):
		out.append(lines[i].substr(0, GREP_MAX_LINE_CHARS))
	return out


# --- shared parameter readers ----------------------------------------------


## Folders the search tools leave out: this plugin's own folder, unless the
## search starts inside it.
static func _skip_dirs(root_path: String) -> PackedStringArray:
	if Paths.is_inside(root_path, Paths.PLUGIN_DIR):
		return PackedStringArray()
	return PackedStringArray([Paths.PLUGIN_DIR])


## The "path" parameter as an existing res:// folder.
static func _folder_param(params: Dictionary) -> Variant:
	var raw: Variant = Params.optional_string(params, "path", Paths.ROOT)
	if raw is Errors.McpError:
		return raw
	var raw_path: String = raw
	var normalized: Variant = Paths.normalize(raw_path)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if Paths.dir_exists(path):
		return path
	if Paths.file_exists(path):
		return Errors.invalid_params("%s is a file; path must be a folder." % path, "Pass the folder that contains it.")
	return Paths.not_found(path, "folder")


## Glob patterns compiled to RegEx.
static func _patterns(params: Dictionary, key: String) -> Variant:
	var raw: Variant = Params.optional_string_array(params, key, PackedStringArray(), MAX_PATTERNS)
	if raw is Errors.McpError:
		return raw
	var out: Array[RegEx] = []
	var patterns: PackedStringArray = raw
	for pattern: String in patterns:
		var re: RegEx = Paths.glob_to_regex(pattern)
		if re == null:
			return Errors.invalid_params("The %s pattern %s is not a valid glob." % [key, pattern])
		out.append(re)
	return out


## Extensions in lower case without a leading dot.
static func _extensions(params: Dictionary, default: PackedStringArray) -> Variant:
	var raw: Variant = Params.optional_string_array(params, "extensions", default, MAX_PATTERNS)
	if raw is Errors.McpError:
		return raw
	var out: PackedStringArray = PackedStringArray()
	var given: PackedStringArray = raw
	for ext: String in given:
		var clean: String = ext.strip_edges().trim_prefix(".").to_lower()
		if clean.is_empty() or clean.contains("/"):
			return Errors.invalid_params("extensions must be file extensions such as \"gd\"; got \"%s\"." % ext)
		out.append(clean)
	return out
