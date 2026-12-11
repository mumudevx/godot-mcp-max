@tool
extends RefCounted
## The script editor's open scripts (ScriptEditor), through public API only.
##
## Verified on Godot 4.7.2 in a headless editor: get_open_scripts(),
## get_current_script(), get_open_script_editors(), EditorInterface.edit_script(),
## get_unsaved_files() and close_file() all work without a window.
## get_unsaved_files(), close_file(), reload_open_files() and
## save_all_scripts() are new in Godot 4.7 (not in the 4.5 and 4.6 class
## reference); the rest exists since 4.0.
##
## Showing new disk content in an open tab: ScriptEditor.reload_open_files()
## compares file times in whole seconds, so a file written twice within a
## second is not reloaded the second time, and it pops up the "files changed
## on disk" dialog when an unsaved buffer or the editor setting
## text_editor/behavior/files/auto_reload_scripts_on_external_change asks
## for it. The tools therefore close the tab (close_file, which also reverts
## an unsaved buffer to the file) and open it again with edit_script(),
## restoring the caret, the scroll position and which tab was current. No
## dialog is involved.
##
## A tab is matched to its script by making it current: after edit_script()
## the current editor is that script's. Tools switch back to the tab that was
## current before.

const MIN_TAB_API: String = "4.7"


static func editor() -> ScriptEditor:
	return EditorInterface.get_script_editor()


## True when ScriptEditor has the Godot 4.7 methods (get_unsaved_files,
## close_file).
static func has_tab_api() -> bool:
	var se: ScriptEditor = editor()
	return se != null and se.has_method("get_unsaved_files") and se.has_method("close_file")


## res:// paths of the scripts open in the script editor, in tab order.
## Built-in scripts are listed by their path ("scene.tscn::GDScript_x").
static func open_paths() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var se: ScriptEditor = editor()
	if se == null:
		return out
	for script: Script in se.get_open_scripts():
		if script != null:
			out.append(script.resource_path)
	return out


static func is_open(path: String) -> bool:
	return open_paths().has(path)


## Paths of open scripts with unsaved buffer edits, or null when this Godot
## version cannot tell (before 4.7).
static func unsaved_paths() -> Variant:
	var se: ScriptEditor = editor()
	if se == null or not se.has_method("get_unsaved_files"):
		return null
	var files: PackedStringArray = se.call("get_unsaved_files")
	return files


## true / false, or null when the version cannot tell.
static func is_unsaved(path: String) -> Variant:
	var unsaved: Variant = unsaved_paths()
	if unsaved == null:
		return null
	var list: PackedStringArray = unsaved
	return list.has(path)


static func current_path() -> String:
	var se: ScriptEditor = editor()
	if se == null:
		return ""
	var current: Script = se.get_current_script()
	return current.resource_path if current != null else ""


## Makes the tab of an open script current and returns its code editor, or
## null. The caller switches back with focus().
static func code_edit_of(path: String) -> CodeEdit:
	if not is_open(path):
		return null
	var script: Script = ResourceLoader.load(path) as Script
	if script == null:
		return null
	EditorInterface.edit_script(script, -1, 0, false)
	var current: ScriptEditorBase = editor().get_current_editor()
	if current == null or current_path() != path:
		return null
	return current.get_base_editor() as CodeEdit


## Makes the tab of path current again (no-op for "" or a closed script).
static func focus(path: String) -> void:
	if path.is_empty() or not is_open(path) or current_path() == path:
		return
	var script: Script = ResourceLoader.load(path) as Script
	if script != null:
		EditorInterface.edit_script(script, -1, 0, false)


## The text of the open buffer of path, or null when it is not open.
static func buffer_text(path: String) -> Variant:
	var previous: String = current_path()
	var code: CodeEdit = code_edit_of(path)
	var text: Variant = null
	if code != null:
		text = code.text
	focus(previous)
	return text


## Closes the tab of path, discarding unsaved edits. Returns OK or an error
## code. Needs Godot 4.7.
static func close(path: String) -> Error:
	var se: ScriptEditor = editor()
	if se == null or not se.has_method("close_file"):
		return ERR_UNAVAILABLE
	var err: int = se.call("close_file", path)
	return err as Error


## Makes the open tab of path show the file on disk: closes it (dropping
## unsaved edits) and opens it again with the caret and scroll position it
## had. Keeps the current tab. Returns OK or an error code. Needs Godot 4.7.
static func reopen(path: String) -> Error:
	if not has_tab_api():
		return ERR_UNAVAILABLE
	var previous: String = current_path()
	var line: int = -1
	var column: int = 0
	var scroll: float = 0.0
	var code: CodeEdit = code_edit_of(path)
	if code != null:
		line = code.get_caret_line()
		column = code.get_caret_column()
		scroll = code.scroll_vertical
	var err: Error = close(path)
	if err != OK:
		focus(previous)
		return err
	var script: Script = ResourceLoader.load(path) as Script
	if script == null:
		focus(previous)
		return ERR_CANT_OPEN
	EditorInterface.edit_script(script, line + 1 if line >= 0 else -1, column, false)
	var reopened: ScriptEditorBase = editor().get_current_editor()
	if reopened != null and current_path() == path:
		var new_code: CodeEdit = reopened.get_base_editor() as CodeEdit
		if new_code != null:
			new_code.scroll_vertical = scroll
	focus(previous if previous != path else path)
	return OK


## Opens a script in the script editor (test support and tools that show a
## script). Keeps the current tab when keep_current is true.
static func open(path: String, keep_current: bool) -> bool:
	var script: Script = ResourceLoader.load(path) as Script
	if script == null:
		return false
	var previous: String = current_path()
	# Without focus, edit_script opens a new tab in the background but switches
	# to a tab that is already open.
	EditorInterface.edit_script(script, -1, 0, false)
	if keep_current:
		focus(previous)
	else:
		focus(path)
	return is_open(path)
