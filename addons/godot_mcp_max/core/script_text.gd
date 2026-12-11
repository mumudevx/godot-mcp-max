@tool
extends RefCounted
## Text operations of the script tools that must not change anything they
## were not asked to change.
##
## A script is handled as the exact text of its file: line endings (LF, CRLF
## or a mix), the presence of a final newline, tabs, spaces and a UTF-8 byte
## order mark all survive an edit untouched outside the replaced text. Lines
## are counted the way an editor shows them: "a\nb" and "a\nb\n" both have
## two lines, and an empty file has none.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const BOM: PackedByteArray = [0xEF, 0xBB, 0xBF]
const EOL_LF: String = "\n"
const EOL_CRLF: String = "\r\n"
## How many offending lines lint reports.
const MAX_INDENT_LINES: int = 10
## Characters of the matched line quoted in a "closest line" hint.
const MAX_QUOTE: int = 120
## Most entries of replacements or line_edits in one edit.
const MAX_EDITS: int = 500
const MAX_LINE_NUMBER: int = 1 << 30


## The decoded file: {"text", "bom": bool} or an invalid_params error when the
## bytes are not UTF-8 text.
static func decode(bytes: PackedByteArray, path: String) -> Variant:
	var bom: bool = bytes.size() >= 3 and bytes[0] == BOM[0] and bytes[1] == BOM[1] and bytes[2] == BOM[2]
	var body: PackedByteArray = bytes.slice(3) if bom else bytes
	var text: String = body.get_string_from_utf8()
	# get_string_from_utf8() replaces invalid sequences and stops at a NUL, so
	# a lossless decode re-encodes to the same bytes.
	if text.to_utf8_buffer() != body:
		return Errors.invalid_params(
			"%s is not UTF-8 text." % path,
			"GDScript files are UTF-8; convert the file or edit it outside the editor tools."
		)
	return {"text": text, "bom": bom}


static func encode(text: String, bom: bool) -> PackedByteArray:
	var bytes: PackedByteArray = text.to_utf8_buffer()
	if bom:
		var out: PackedByteArray = BOM.duplicate()
		out.append_array(bytes)
		return out
	return bytes


## A short hash of the file's bytes, used to detect changes between calls.
static func revision(bytes: PackedByteArray) -> String:
	var ctx: HashingContext = HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	# HashingContext refuses an empty chunk; the hash of nothing needs none.
	if not bytes.is_empty():
		ctx.update(bytes)
	return ctx.finish().hex_encode().substr(0, 16)


## The lines of text, each as [content, line_ending]; the last line's ending
## is "" when the text has no final newline.
static func split_lines(text: String) -> Array[PackedStringArray]:
	var out: Array[PackedStringArray] = []
	var start: int = 0
	var length: int = text.length()
	while start < length:
		var nl: int = text.find("\n", start)
		if nl == -1:
			out.append(PackedStringArray([text.substr(start), ""]))
			break
		var content_end: int = nl
		var eol: String = EOL_LF
		if nl > start and text.unicode_at(nl - 1) == 13:
			content_end = nl - 1
			eol = EOL_CRLF
		out.append(PackedStringArray([text.substr(start, content_end - start), eol]))
		start = nl + 1
	return out


static func join_lines(lines: Array[PackedStringArray]) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for line: PackedStringArray in lines:
		parts.append(line[0])
		parts.append(line[1])
	return "".join(parts)


static func count_lines(text: String) -> int:
	if text.is_empty():
		return 0
	var count: int = text.count("\n")
	if not text.ends_with("\n"):
		count += 1
	return count


## "lf", "crlf", "mixed" or "none" (no line break at all).
static func eol_style(text: String) -> String:
	var crlf: int = text.count("\r\n")
	var lf: int = text.count("\n") - crlf
	if crlf == 0 and lf == 0:
		return "none"
	if crlf == 0:
		return "lf"
	if lf == 0:
		return "crlf"
	return "mixed"


## The line ending new lines get: the one most lines of text use (LF when tied
## or when the text has no line break).
static func dominant_eol(text: String) -> String:
	var crlf: int = text.count("\r\n")
	var lf: int = text.count("\n") - crlf
	return EOL_CRLF if crlf > lf else EOL_LF


static func has_final_newline(text: String) -> bool:
	return text.is_empty() or text.ends_with("\n")


## Line number (1-based) of a character position.
static func line_of(text: String, position: int) -> int:
	return text.substr(0, position).count("\n") + 1


## Lines start_line..start_line+max_lines-1 of text (1-based), with their
## original line endings. Returns {"content", "start_line", "end_line",
## "total_lines", "truncated"}.
static func slice_lines(text: String, start_line: int, max_lines: int) -> Dictionary:
	var lines: Array[PackedStringArray] = split_lines(text)
	var total: int = lines.size()
	var first: int = mini(start_line, total + 1)
	var last: int = mini(total, first + max_lines - 1)
	var part: Array[PackedStringArray] = lines.slice(first - 1, last)
	return {
		"content": join_lines(part),
		"start_line": first,
		"end_line": last,
		"total_lines": total,
		"truncated": last < total,
	}


# --- edits -------------------------------------------------------------------


## Converts the line breaks of a caller's text to the file's style when the
## file uses one style throughout (CRLF files get CRLF, LF files get LF).
## Mixed files are matched exactly as given.
static func adapt_eol(fragment: String, style: String) -> String:
	if style == "crlf" and fragment.contains("\n"):
		return fragment.replace("\r\n", "\n").replace("\n", "\r\n")
	if style == "lf" and fragment.contains("\r\n"):
		return fragment.replace("\r\n", "\n")
	return fragment


## Applies replacements in order. Returns {"text", "changes"} or an
## invalid_params error naming the entry.
static func apply_replacements(text: String, replacements: Array) -> Variant:
	var style: String = eol_style(text)
	var current: String = text
	var changes: int = 0
	for i: int in replacements.size():
		var entry: Dictionary = replacements[i]
		var old_text: String = adapt_eol(str(entry["old_text"]), style)
		var new_text: String = adapt_eol(str(entry["new_text"]), style)
		var replace_all: bool = entry.get("replace_all", false) == true
		var positions: PackedInt32Array = _find_all(current, old_text)
		if positions.is_empty():
			var closest: Dictionary = closest_line(current, old_text)
			var data: Dictionary = {"entry": i, "matches": 0}
			var hint: String = "Read the script again (read_script) and copy old_text exactly, including indentation."
			if not closest.is_empty():
				data["closest_line"] = closest["line"]
				data["closest_text"] = closest["text"]
				hint = "The closest line is %d: %s. Copy old_text exactly from read_script, including indentation and whitespace." % [closest["line"], closest["text"]]
			return Errors.invalid_params("replacements[%d]: old_text was not found in the script." % i, hint, data)
		if positions.size() > 1 and not replace_all:
			var lines: Array = []
			for pos: int in positions:
				lines.append(line_of(current, pos))
			return Errors.invalid_params(
				"replacements[%d]: old_text matches %d times (lines %s)." % [i, positions.size(), ", ".join(lines.map(func(n: int) -> String: return str(n)))],
				"Add surrounding lines to old_text so it matches once, or set replace_all to replace every match.",
				{"entry": i, "matches": positions.size(), "lines": lines}
			)
		var parts: PackedStringArray = PackedStringArray()
		var cursor: int = 0
		for pos: int in positions:
			parts.append(current.substr(cursor, pos - cursor))
			parts.append(new_text)
			cursor = pos + old_text.length()
		parts.append(current.substr(cursor))
		current = "".join(parts)
		changes += positions.size()
	return {"text": current, "changes": changes}


## Non-overlapping start positions of needle in haystack.
static func _find_all(haystack: String, needle: String) -> PackedInt32Array:
	var out: PackedInt32Array = PackedInt32Array()
	if needle.is_empty():
		return out
	var from: int = 0
	while true:
		var pos: int = haystack.find(needle, from)
		if pos == -1:
			break
		out.append(pos)
		from = pos + needle.length()
	return out


## The line of text most similar to the first non-blank line of fragment:
## {"line", "text"}, or {} when text is empty.
static func closest_line(text: String, fragment: String) -> Dictionary:
	var probe: String = ""
	for line: String in fragment.split("\n"):
		if not line.strip_edges().is_empty():
			probe = line.strip_edges()
			break
	if probe.is_empty():
		return {}
	var best_line: int = 0
	var best_score: float = -1.0
	var best_text: String = ""
	var number: int = 0
	for line: PackedStringArray in split_lines(text):
		number += 1
		var candidate: String = line[0].strip_edges()
		if candidate.is_empty():
			continue
		var score: float = probe.similarity(candidate)
		if score > best_score:
			best_score = score
			best_line = number
			best_text = line[0]
	if best_line == 0:
		return {}
	if best_text.length() > MAX_QUOTE:
		best_text = best_text.substr(0, MAX_QUOTE) + "..."
	return {"line": best_line, "text": best_text}


## Validates line edits against a file of total lines. Returns null or an
## invalid_params error.
static func check_line_edits(edits: Array, total: int) -> Errors.McpError:
	var ranges: Array[Vector2i] = []
	for i: int in edits.size():
		var edit: Dictionary = edits[i]
		var start_line: int = edit["start_line"]
		var end_line: int = edit["end_line"]
		if start_line < 1 or start_line > total + 1:
			return Errors.invalid_params(
				"line_edits[%d]: start_line %d is outside the script (1 to %d)." % [i, start_line, total + 1],
				"The script has %d lines; start_line %d appends at the end." % [total, total + 1],
				{"entry": i, "total_lines": total}
			)
		if end_line < start_line - 1 or end_line > total:
			return Errors.invalid_params(
				"line_edits[%d]: end_line %d must be between %d (insert before start_line) and %d." % [i, end_line, start_line - 1, total],
				"end_line is inclusive; use end_line = start_line - 1 to insert without replacing.",
				{"entry": i, "total_lines": total}
			)
		ranges.append(Vector2i(start_line, end_line))
	for a: int in ranges.size():
		for b: int in range(a + 1, ranges.size()):
			if _overlaps(ranges[a], ranges[b]):
				return Errors.invalid_params(
					"line_edits[%d] and line_edits[%d] overlap." % [a, b],
					"Ranges refer to the file before the call and must not share lines or insert at the same place; merge them into one edit.",
					{"entries": [a, b]}
				)
	return null


static func _overlaps(a: Vector2i, b: Vector2i) -> bool:
	var a_insert: bool = a.y < a.x
	var b_insert: bool = b.y < b.x
	if a_insert and b_insert:
		return a.x == b.x
	if a_insert:
		return a.x > b.x and a.x <= b.y
	if b_insert:
		return b.x > a.x and b.x <= a.y
	return a.x <= b.y and b.x <= a.y


## The lines of a replacement text: "foo\nbar" and "foo\nbar\n" are two lines,
## "\n" is one empty line, "" is none.
static func text_lines(fragment: String) -> PackedStringArray:
	if fragment.is_empty():
		return PackedStringArray()
	var normalized: String = fragment.replace("\r\n", "\n")
	if normalized.ends_with("\n"):
		normalized = normalized.substr(0, normalized.length() - 1)
	return normalized.split("\n")


## Applies validated line edits (line numbers of the original text). New lines
## get the file's dominant line ending; the final-newline state of the file
## is kept. Returns {"text", "changes"}.
static func apply_line_edits(text: String, edits: Array) -> Dictionary:
	var lines: Array[PackedStringArray] = split_lines(text)
	var eol: String = dominant_eol(text)
	var final_newline: bool = has_final_newline(text)
	var sorted: Array = edits.duplicate()
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var sa: int = a["start_line"]
		var sb: int = b["start_line"]
		if sa != sb:
			return sa < sb
		var ea: int = a["end_line"]
		var eb: int = b["end_line"]
		return ea < eb
	)
	var out: Array[PackedStringArray] = []
	var cursor: int = 1
	for edit: Dictionary in sorted:
		var start_line: int = edit["start_line"]
		var end_line: int = edit["end_line"]
		while cursor < start_line:
			out.append(lines[cursor - 1])
			cursor += 1
		for line: String in text_lines(str(edit["text"])):
			out.append(PackedStringArray([line, eol]))
		cursor = maxi(cursor, end_line + 1)
	while cursor <= lines.size():
		out.append(lines[cursor - 1])
		cursor += 1
	# Every line but the last needs a line ending; the last keeps the file's
	# final-newline state.
	for i: int in out.size():
		var line: PackedStringArray = out[i]
		if i < out.size() - 1:
			if line[1].is_empty():
				out[i] = PackedStringArray([line[0], eol])
		elif final_newline:
			if line[1].is_empty():
				out[i] = PackedStringArray([line[0], eol])
		else:
			out[i] = PackedStringArray([line[0], ""])
	return {"text": join_lines(out), "changes": edits.size()}


## Replaces the whole text, keeping the file's line ending style (when it has
## one style throughout) and its final-newline state.
static func apply_content(text: String, content: String) -> String:
	var style: String = eol_style(text)
	var out: String = content
	if style == "crlf" or style == "lf":
		out = adapt_eol(out, style)
	if out.is_empty() or text.is_empty():
		return out
	var eol: String = EOL_CRLF if out.ends_with("\r\n") else EOL_LF
	if has_final_newline(text) and not out.ends_with("\n"):
		out += dominant_eol(text)
	elif not has_final_newline(text) and out.ends_with("\n"):
		out = out.substr(0, out.length() - eol.length())
	return out


# --- indentation -------------------------------------------------------------


## The indentation of text: {"style": "tabs" | "spaces" | "mixed" | "none",
## "size"?, "matches_project", "expected", "lines"}. expected is the editor's
## indentation setting, which the script editor uses for new code; lines
## lists the first lines whose indentation does not follow it (or mixes tabs
## and spaces).
static func indentation(text: String, use_spaces: bool, indent_size: int) -> Dictionary:
	var tab_lines: int = 0
	var space_lines: int = 0
	var widths: Array[int] = []
	var offending: Array = []
	var number: int = 0
	var in_string: bool = false
	for line: PackedStringArray in split_lines(text):
		number += 1
		var content: String = line[0]
		var starts_in_string: bool = in_string
		if content.count("\"\"\"") % 2 == 1:
			in_string = not in_string
		if starts_in_string or content.strip_edges().is_empty():
			continue
		var lead: String = content.substr(0, content.length() - content.lstrip(" \t").length())
		if lead.is_empty():
			continue
		var has_tab: bool = lead.contains("\t")
		var has_space: bool = lead.contains(" ")
		if has_tab:
			tab_lines += 1
		if has_space and not has_tab:
			space_lines += 1
			widths.append(lead.length())
		var bad: bool = (has_tab and has_space) or (use_spaces and has_tab) or (not use_spaces and has_space)
		if bad and offending.size() < MAX_INDENT_LINES:
			offending.append(number)
	var style: String = "none"
	if tab_lines > 0 and space_lines > 0:
		style = "mixed"
	elif tab_lines > 0:
		style = "tabs"
	elif space_lines > 0:
		style = "spaces"
	var mixed_inside: bool = false
	for line: PackedStringArray in split_lines(text):
		var lead_text: String = line[0].substr(0, line[0].length() - line[0].lstrip(" \t").length())
		if lead_text.contains("\t") and lead_text.contains(" "):
			mixed_inside = true
			break
	if mixed_inside and style != "none":
		style = "mixed"
	var out: Dictionary = {
		"style": style,
		"expected": {"style": "spaces" if use_spaces else "tabs", "size": indent_size} if use_spaces else {"style": "tabs"},
		"lines": offending,
	}
	if style == "spaces" and not widths.is_empty():
		var size: int = widths[0]
		for w: int in widths:
			size = _gcd(size, w)
		out["size"] = size
	out["matches_project"] = offending.is_empty() and (style == "none" or style == ("spaces" if use_spaces else "tabs")) and (not use_spaces or style != "spaces" or _size_of(out, indent_size) % indent_size == 0)
	return out


static func _size_of(info: Dictionary, fallback: int) -> int:
	var size: int = info.get("size", fallback)
	return size


static func _gcd(a: int, b: int) -> int:
	while b != 0:
		var t: int = b
		b = a % b
		a = t
	return a


## Validates the shape of an edit parameter of edit_script and edit_shader
## (mode "replacements", "line_edits" or "content"). Returns null or an
## error; line numbers given as floats are made ints in place.
static func check_edit_shape(mode: String, value: Variant) -> Variant:
	match mode:
		"content":
			if not value is String:
				return Errors.invalid_params("content must be a string.")
		"replacements":
			if not value is Array:
				return Errors.invalid_params("replacements must be a non-empty array of {old_text, new_text, replace_all?}.")
			var entries: Array = value
			if entries.is_empty():
				return Errors.invalid_params("replacements must be a non-empty array of {old_text, new_text, replace_all?}.")
			if entries.size() > MAX_EDITS:
				return Errors.invalid_params("replacements may hold at most %d entries." % MAX_EDITS)
			for i: int in entries.size():
				var entry: Variant = entries[i]
				if not entry is Dictionary:
					return Errors.invalid_params("replacements[%d] must be an object {old_text, new_text, replace_all?}." % i)
				var dict: Dictionary = entry
				if not dict.get("old_text") is String or str(dict.get("old_text")).is_empty():
					return Errors.invalid_params("replacements[%d].old_text must be a non-empty string." % i)
				if not dict.get("new_text") is String:
					return Errors.invalid_params("replacements[%d].new_text must be a string." % i)
				if dict.get("replace_all") != null and not dict.get("replace_all") is bool:
					return Errors.invalid_params("replacements[%d].replace_all must be true or false." % i)
		"line_edits":
			if not value is Array:
				return Errors.invalid_params("line_edits must be a non-empty array of {start_line, end_line, text}.")
			var edits: Array = value
			if edits.is_empty():
				return Errors.invalid_params("line_edits must be a non-empty array of {start_line, end_line, text}.")
			if edits.size() > MAX_EDITS:
				return Errors.invalid_params("line_edits may hold at most %d entries." % MAX_EDITS)
			for i: int in edits.size():
				var edit: Variant = edits[i]
				if not edit is Dictionary:
					return Errors.invalid_params("line_edits[%d] must be an object {start_line, end_line, text}." % i)
				var dict: Dictionary = edit
				for key: String in ["start_line", "end_line"]:
					var number: Variant = Params.optional_int(dict, key, 0, -MAX_LINE_NUMBER, MAX_LINE_NUMBER)
					if number is Errors.McpError or dict.get(key) == null:
						return Errors.invalid_params("line_edits[%d].%s must be an integer." % [i, key])
					dict[key] = number
				if not dict.get("text") is String:
					return Errors.invalid_params("line_edits[%d].text must be a string (\"\" deletes the lines)." % i)
	return null


## Applies an edit whose shape check_edit_shape() accepted. Returns {"text",
## "changes"} or an error (a replacement that does not match, line edits
## outside the text or overlapping).
static func apply_edit(text: String, mode: String, value: Variant) -> Variant:
	match mode:
		"replacements":
			var replacements: Array = value
			return apply_replacements(text, replacements)
		"line_edits":
			var line_edits: Array = value
			var bad: Errors.McpError = check_line_edits(line_edits, count_lines(text))
			if bad != null:
				return bad
			return apply_line_edits(text, line_edits)
	var new_text: String = apply_content(text, str(value))
	return {"text": new_text, "changes": 1 if new_text != text else 0}
