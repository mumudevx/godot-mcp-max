@tool
extends RefCounted
## Static reading of GDScript source as text: what a script declares, which
## files it names, which signals it connects and emits and which nodes it
## reaches by path. Nothing is compiled or run.
##
## The reading is line based and deliberately simple. It sees literal forms
## only: preload("res://..."), load("res://..."), "res://..." and "uid://..."
## strings, $Path, $"Path", %Name, get_node("Path"), signal_name.connect(...),
## source.signal_name.connect(...), connect("signal_name", ...),
## signal_name.emit(...), emit_signal("signal_name", ...). A path, signal or
## method name built at run time (string formatting, variables, call(),
## Callable(obj, name) with a variable name) is not seen. Comments are
## skipped; text inside strings is only read for the forms above.
##
## scan() returns:
## {"class_name", "extends" (a class name, a "res://" path or ""), "tool",
##  "signals": [{"name", "line"}], "functions": [{"name", "line"}],
##  "inner_classes": n, "variables": n, "typed": n (typed variables plus
##  functions with a return type), "declarations": n (variables plus
##  functions),
##  "files": [{"path", "line", "kind": "preload" | "load" | "string", "text"}],
##  "connects": [{"source", "signal", "method", "line", "text"}],
##  "emits": [{"source", "signal", "line", "text"}],
##  "node_refs": [{"path", "line", "kind": "dollar" | "unique" | "get_node", "text"}],
##  "group_uses": [{"group", "line", "call", "text"}] (get_nodes_in_group("g"),
##  call_group("g", ...), is_in_group("g") and the like),
##  "lines", "code_lines", "comment_lines", "blank_lines",
##  "bare": PackedStringArray (each line without comments and with string
##  contents blanked, for word searches)}
## Line numbers are 1-based.

const MAX_TEXT_LENGTH: int = 200

static var _class_name_re: RegEx = _compile("^class_name\\s+([A-Za-z_]\\w*)(?:\\s+extends\\s+(\\S+))?")
static var _extends_re: RegEx = _compile("^extends\\s+(\"[^\"]*\"|'[^']*'|[A-Za-z_][\\w.]*)")
static var _signal_re: RegEx = _compile("^\\s*signal\\s+([A-Za-z_]\\w*)")
static var _func_re: RegEx = _compile("^\\s*(?:static\\s+)?func\\s+([A-Za-z_]\\w*)\\s*\\(")
static var _func_return_re: RegEx = _compile("\\)\\s*->\\s*[A-Za-z_]")
static var _inner_class_re: RegEx = _compile("^\\s*class\\s+[A-Za-z_]\\w*")
static var _var_re: RegEx = _compile("^\\s*(?:@[\\w]+(?:\\([^)]*\\))?\\s+)*(?:static\\s+)?var\\s+[A-Za-z_]\\w*\\s*(:\\s*=|:\\s*[A-Za-z_])?")
static var _file_call_re: RegEx = _compile("\\b(preload|load|ResourceLoader\\.load|load_threaded_request)\\(\\s*(\"[^\"]*\"|'[^']*')")
static var _file_string_re: RegEx = _compile("(\"|')((?:res|uid)://[^\"']*)\\1")
static var _connect_re: RegEx = _compile("((?:[A-Za-z_$%][\\w$%/\"]*\\.)*)([A-Za-z_]\\w*)\\.connect\\(\\s*(.*)$")
static var _connect_string_re: RegEx = _compile("((?:[A-Za-z_$%][\\w$%/\"]*\\.)*)connect\\(\\s*\"([A-Za-z_]\\w*)\"\\s*,\\s*(.*)$")
static var _emit_re: RegEx = _compile("((?:[A-Za-z_$%][\\w$%/\"]*\\.)*)([A-Za-z_]\\w*)\\.emit\\(")
static var _emit_signal_re: RegEx = _compile("((?:[A-Za-z_$%][\\w$%/\"]*\\.)*)emit_signal\\(\\s*\"([A-Za-z_]\\w*)\"")
static var _dollar_quoted_re: RegEx = _compile("\\$\"([^\"]+)\"")
static var _dollar_re: RegEx = _compile("\\$([A-Za-z_%][\\w/%]*)")
static var _unique_re: RegEx = _compile("(?<![\\w)\\]\"'])%([A-Za-z_]\\w*)")
static var _group_re: RegEx = _compile("\\b(get_nodes_in_group|get_first_node_in_group|call_group|call_group_flags|set_group|set_group_flags|notify_group|notify_group_flags|is_in_group|get_node_count_in_group|has_group)\\(\\s*(?:[^,\"()]*,\\s*)?(?:&)?\"([^\"]+)\"")
static var _get_node_re: RegEx = _compile("\\bget_node(?:_or_null)?\\(\\s*\"([^\"]+)\"")
static var _callable_re: RegEx = _compile("^Callable\\(\\s*([^,]+?)\\s*,\\s*\"([A-Za-z_]\\w*)\"")
static var _method_re: RegEx = _compile("^((?:[A-Za-z_$%][\\w$%/\"]*\\.)*)([A-Za-z_]\\w*)")


static func _compile(pattern: String) -> RegEx:
	var re: RegEx = RegEx.new()
	re.compile(pattern)
	return re


## Scans GDScript source text.
static func scan(text: String) -> Dictionary:
	var out: Dictionary = {
		"class_name": "", "extends": "", "tool": false, "signals": [], "functions": [], "inner_classes": 0,
		"variables": 0, "typed": 0, "declarations": 0, "files": [], "connects": [], "emits": [], "node_refs": [],
		"group_uses": [], "lines": 0, "code_lines": 0, "comment_lines": 0, "blank_lines": 0,
	}
	var lines: PackedStringArray = text.split("\n")
	if text.ends_with("\n"):
		lines.remove_at(lines.size() - 1)
	out["lines"] = lines.size()
	var bare_lines: PackedStringArray = PackedStringArray()
	var signals: Array = out["signals"]
	var functions: Array = out["functions"]
	var files: Array = out["files"]
	var connects: Array = out["connects"]
	var emits: Array = out["emits"]
	var node_refs: Array = out["node_refs"]
	var group_uses: Array = out["group_uses"]
	var in_multiline: String = ""
	var code_lines: int = 0
	var comment_lines: int = 0
	var blank_lines: int = 0
	var variables: int = 0
	var typed: int = 0
	var function_count: int = 0
	var inner_classes: int = 0
	for index: int in lines.size():
		var number: int = index + 1
		var raw: String = lines[index]
		var split: Array = _split_code(raw, in_multiline)
		var code: String = split[0]
		var bare: String = split[1]
		in_multiline = split[2]
		var had_comment: bool = split[3]
		bare_lines.append(bare)
		var stripped: String = code.strip_edges()
		if stripped.is_empty():
			if had_comment:
				comment_lines += 1
			elif raw.strip_edges().is_empty():
				blank_lines += 1
			else:
				code_lines += 1
			continue
		code_lines += 1
		if stripped == "@tool" or stripped.begins_with("@tool "):
			out["tool"] = true
		var m: RegExMatch = _class_name_re.search(stripped)
		if m != null:
			out["class_name"] = m.get_string(1)
			if not m.get_string(2).is_empty():
				out["extends"] = _unquote(m.get_string(2))
		m = _extends_re.search(stripped)
		if m != null and str(out["extends"]).is_empty():
			out["extends"] = _unquote(m.get_string(1))
		m = _signal_re.search(code)
		if m != null:
			signals.append({"name": m.get_string(1), "line": number})
		m = _func_re.search(code)
		if m != null:
			functions.append({"name": m.get_string(1), "line": number})
			function_count += 1
			if _func_return_re.search(code) != null:
				typed += 1
		if _inner_class_re.search(code) != null:
			inner_classes += 1
		m = _var_re.search(code)
		if m != null:
			variables += 1
			if not m.get_string(1).is_empty():
				typed += 1
		var clip: String = _clip(stripped)
		var file_spans: Array = []
		for file_match: RegExMatch in _file_call_re.search_all(code):
			var called: String = file_match.get_string(1)
			var kind: String = "preload" if called == "preload" else "load"
			files.append({"path": _unquote(file_match.get_string(2)), "line": number, "kind": kind, "text": clip})
			file_spans.append(file_match.get_start(2))
		for string_match: RegExMatch in _file_string_re.search_all(code):
			if file_spans.has(string_match.get_start(0)):
				continue
			files.append({"path": string_match.get_string(2), "line": number, "kind": "string", "text": clip})
		for connect_match: RegExMatch in _connect_re.search_all(code):
			var callable_text: String = connect_match.get_string(3)
			# x.connect("signal", ...) is the string form, read below.
			if callable_text.begins_with("\""):
				continue
			connects.append({
				"source": _source(connect_match.get_string(1)), "signal": connect_match.get_string(2),
				"method": _method_of(callable_text), "line": number, "text": clip,
			})
		for string_connect: RegExMatch in _connect_string_re.search_all(code):
			connects.append({
				"source": _source(string_connect.get_string(1)), "signal": string_connect.get_string(2),
				"method": _method_of(string_connect.get_string(3)), "line": number, "text": clip,
			})
		for emit_match: RegExMatch in _emit_re.search_all(code):
			emits.append({"source": _source(emit_match.get_string(1)), "signal": emit_match.get_string(2), "line": number, "text": clip})
		for emit_signal_match: RegExMatch in _emit_signal_re.search_all(code):
			emits.append({"source": _source(emit_signal_match.get_string(1)), "signal": emit_signal_match.get_string(2), "line": number, "text": clip})
		for quoted: RegExMatch in _dollar_quoted_re.search_all(code):
			node_refs.append({"path": quoted.get_string(1), "line": number, "kind": "dollar", "text": clip})
		for dollar: RegExMatch in _dollar_re.search_all(bare):
			var dollar_path: String = dollar.get_string(1)
			node_refs.append({"path": dollar_path, "line": number, "kind": "unique" if dollar_path.begins_with("%") and not dollar_path.contains("/") else "dollar", "text": clip})
		for unique: RegExMatch in _unique_re.search_all(bare):
			# $%Name is read above.
			if unique.get_start(0) > 0 and bare[unique.get_start(0) - 1] == "$":
				continue
			node_refs.append({"path": "%" + unique.get_string(1), "line": number, "kind": "unique", "text": clip})
		for group_match: RegExMatch in _group_re.search_all(code):
			group_uses.append({"group": group_match.get_string(2), "line": number, "call": group_match.get_string(1), "text": clip})
		for get_node: RegExMatch in _get_node_re.search_all(code):
			node_refs.append({"path": get_node.get_string(1), "line": number, "kind": "get_node", "text": clip})
	out["code_lines"] = code_lines
	out["comment_lines"] = comment_lines
	out["blank_lines"] = blank_lines
	out["variables"] = variables
	out["typed"] = typed
	out["declarations"] = variables + function_count
	out["inner_classes"] = inner_classes
	out["bare"] = bare_lines
	return out


## Splits a line into [code without the comment, code with string contents
## blanked, the multi-line string still open after the line ("" when none),
## whether the line had a comment]. in_multiline is the delimiter of a
## triple-quoted string open from earlier lines.
static func _split_code(line: String, in_multiline: String) -> Array:
	var code: String = ""
	var bare: String = ""
	var open: String = in_multiline
	var had_comment: bool = false
	var i: int = 0
	var n: int = line.length()
	while i < n:
		var c: String = line[i]
		if not open.is_empty():
			if line.substr(i, open.length()) == open and (open.length() == 3 or i == 0 or line[i - 1] != "\\"):
				code += open
				bare += open
				i += open.length()
				open = ""
				continue
			if c == "\\" and i + 1 < n:
				code += line.substr(i, 2)
				i += 2
				continue
			code += c
			i += 1
			continue
		if c == "#":
			had_comment = true
			break
		if c == "\"" or c == "'":
			var triple: String = c + c + c
			if line.substr(i, 3) == triple:
				open = triple
				code += triple
				bare += triple
				i += 3
				continue
			open = c
			code += c
			bare += c
			i += 1
			continue
		code += c
		bare += c
		i += 1
	# A single-quoted string does not continue on the next line.
	if open.length() == 1:
		open = ""
	return [code, bare, open, had_comment]


static func _unquote(text: String) -> String:
	if text.length() >= 2 and (text.begins_with("\"") and text.ends_with("\"") or text.begins_with("'") and text.ends_with("'")):
		return text.substr(1, text.length() - 2)
	return text


static func _clip(text: String) -> String:
	return text if text.length() <= MAX_TEXT_LENGTH else text.substr(0, MAX_TEXT_LENGTH) + "..."


## The object an expression prefix such as "$Button." or "player.hud."
## names, without the trailing dot ("" for the script itself).
static func _source(prefix: String) -> String:
	var source: String = prefix.trim_suffix(".")
	if source == "self":
		return ""
	return source


## The method a callable expression names: "_on_hit" for _on_hit,
## self._on_hit, Callable(self, "_on_hit") or _on_hit.bind(1); "<lambda>"
## for func(...); "" when it cannot be read.
static func _method_of(callable_text: String) -> String:
	var text: String = callable_text.strip_edges()
	if text.begins_with("func"):
		return "<lambda>"
	var m: RegExMatch = _callable_re.search(text)
	if m != null:
		return m.get_string(2)
	m = _method_re.search(text)
	if m == null:
		return ""
	var name: String = m.get_string(2)
	if name in ["bind", "unbind", "bindv"]:
		# _on_hit.bind(1): the method is the last part before .bind.
		var parts: PackedStringArray = m.get_string(1).trim_suffix(".").split(".")
		return parts[parts.size() - 1] if not parts.is_empty() and not parts[parts.size() - 1].is_empty() else ""
	return name


## The target object of a callable expression ("" for the script itself).
static func target_of(callable_text: String) -> String:
	var text: String = callable_text.strip_edges()
	var m: RegExMatch = _callable_re.search(text)
	if m != null:
		var object: String = m.get_string(1)
		return "" if object == "self" else object
	m = _method_re.search(text)
	if m == null:
		return ""
	return _source(m.get_string(1))
