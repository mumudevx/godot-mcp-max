@tool
extends RefCounted
## The editor's own UI objects that project write tools keep in step.
##
## Writing ProjectSettings and saving project.godot is not enough for the
## editor to show a change without a restart (verified on Godot 4.7.2):
## - The Project Settings dialog (ProjectSettingsEditor) builds its General
##   tab from a SectionedInspector that is not refreshed by
##   ProjectSettings.set_setting(); while the dialog is open it keeps showing
##   old values and new sections until SectionedInspector.update_category_list()
##   runs. The dialog's own edits call the same method.
## - Autoloads are applied by EditorAutoloadSettings.update_autoload(): it
##   rebuilds the Autoload tab, creates or frees the editor-side autoload
##   nodes and registers or removes the singleton as a named global, which is
##   what lets a script that uses the singleton by name compile. Setting
##   autoload/* alone lets the analyzer resolve the name but compilation
##   still fails, and removing it alone leaves the global registered.
## Both classes are internal editor classes; their nodes are found by class
## name in the editor tree and their bound methods are called by name. When
## a class or method is missing (another Godot version), the refresh is
## skipped and the change still takes effect after an editor restart.
##
## Scene tools use two more pieces of the editor UI:
## - Dialogs. Opening a scene with missing dependencies or a broken file,
##   playing a never-saved scene and saving all scenes can pop up modal
##   dialogs (DependencyErrorDialog, AcceptDialog, EditorFileDialog). The
##   tools avoid those code paths, and as a safety net look for dialogs that
##   became visible during a call, close them and report their text. Only
##   public Window / AcceptDialog properties are used for this.
## - The debugger's Errors tab. Errors and warnings a running game reports
##   reach the editor through the debugger protocol and are shown only in
##   that tab (not in the Output log, and EditorDebuggerPlugin cannot capture
##   them). play_scene reads them from the tab's Tree inside the internal
##   ScriptEditorDebugger node.
##
## The log tools use two more:
## - The Output panel (internal class EditorLog) has no API. clear_output
##   presses the panel's own Clear button, found as the Button inside
##   EditorLog whose shortcut is the editor shortcut editor/clear_output
##   (EditorSettings.get_shortcut). Without that button nothing is cleared
##   and the tool says so. Test support reads the panel's RichTextLabel text.
## - The debugger's break reason. A parse or compile error in a script the
##   game loads is sent to the debugger only (the game breaks with it as the
##   reason; it is not printed, so it is not in the game's log file).
##   ScriptEditorDebugger emits breaked(reallydid, can_debug, reason,
##   has_stackdump) and then stack_dump(frames); core/game_log.gd connects to
##   those signals of every ScriptEditorDebugger node to log the reason with
##   the script location. Without the signals such errors are not logged.

const PROJECT_SETTINGS_EDITOR: String = "ProjectSettingsEditor"
const SECTIONED_INSPECTOR: String = "SectionedInspector"
const AUTOLOAD_SETTINGS: String = "EditorAutoloadSettings"
const SCRIPT_EDITOR_DEBUGGER: String = "ScriptEditorDebugger"
const EDITOR_LOG: String = "EditorLog"
const CLEAR_OUTPUT_SHORTCUT: String = "editor/clear_output"
## The Errors tab of a debugger session is named "Errors" or "Errors (n)".
const ERRORS_TAB_PREFIX: String = "Errors"

static var _cache: Dictionary[String, int] = {}


## The first node of class class_text in the editor tree (internal children
## included), or null. The result is cached by instance id.
static func find_node(class_text: String, from: Node = null) -> Node:
	if from == null and _cache.has(class_text):
		var cached: Object = instance_from_id(_cache[class_text])
		if is_instance_valid(cached) and cached is Node:
			var node: Node = cached
			if node.is_inside_tree():
				return node
		_cache.erase(class_text)
	var start: Node = from
	if start == null:
		var tree: SceneTree = Engine.get_main_loop() as SceneTree
		if tree == null:
			return null
		start = tree.root
	var found: Node = _walk(start, class_text)
	if found != null and from == null:
		_cache[class_text] = found.get_instance_id()
	return found


static func _walk(node: Node, class_text: String) -> Node:
	if node.is_class(class_text):
		return node
	for child: Node in node.get_children(true):
		var found: Node = _walk(child, class_text)
		if found != null:
			return found
	return null


static func project_settings_editor() -> Node:
	return find_node(PROJECT_SETTINGS_EDITOR)


## The SectionedInspector of the Project Settings dialog's General tab.
static func general_settings_inspector() -> Node:
	var dialog: Node = project_settings_editor()
	if dialog == null:
		return null
	return find_node(SECTIONED_INSPECTOR, dialog)


static func autoload_settings() -> Node:
	return find_node(AUTOLOAD_SETTINGS)


## Makes the Project Settings dialog show the current settings, also while
## it is open. Returns false when the dialog could not be found.
static func refresh_project_settings() -> bool:
	var inspector: Node = general_settings_inspector()
	if inspector == null or not inspector.has_method("update_category_list"):
		return false
	inspector.call("update_category_list")
	return true


## Applies the autoload/* settings to the editor: Autoload tab, editor-side
## autoload nodes and the singletons' named globals. Emits the tab's
## autoload_changed signal, as the tab's own add and remove do. Returns false
## when the tab could not be found.
static func refresh_autoloads() -> bool:
	var tab: Node = autoload_settings()
	if tab == null or not tab.has_method("update_autoload"):
		return false
	tab.call("update_autoload")
	if tab.has_signal("autoload_changed"):
		tab.emit_signal("autoload_changed")
	return true


# --- dialogs ---------------------------------------------------------------


## Editor dialogs (AcceptDialog and its subclasses, which include
## ConfirmationDialog and EditorFileDialog) that are visible now. Nodes of the
## edited scene are not looked at.
static func visible_dialogs() -> Array[Window]:
	var out: Array[Window] = []
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if tree == null:
		return out
	_collect_dialogs(tree.root, EditorInterface.get_edited_scene_root(), out)
	return out


static func _collect_dialogs(node: Node, skip: Node, out: Array[Window]) -> void:
	if node == skip:
		return
	if node is AcceptDialog:
		var dialog: AcceptDialog = node
		if dialog.visible:
			out.append(dialog)
	for child: Node in node.get_children(true):
		_collect_dialogs(child, skip, out)


## {"class", "title", "text"} of a dialog.
static func dialog_info(window: Window) -> Dictionary:
	var text: String = ""
	if window is AcceptDialog:
		var dialog: AcceptDialog = window
		text = dialog.dialog_text
	return {"class": window.get_class(), "title": window.title, "text": text.strip_edges()}


## Hides every dialog that is visible now and was not in before, and returns
## their dialog_info() entries.
static func close_new_dialogs(before: Array[Window]) -> Array:
	var out: Array = []
	for window: Window in visible_dialogs():
		if before.has(window):
			continue
		out.append(dialog_info(window))
		window.hide()
	return out


# --- debugger errors -------------------------------------------------------


## Every ScriptEditorDebugger node (one per debugger session tab). They are
## siblings in the debugger's tab container.
static func script_debuggers() -> Array[Node]:
	var out: Array[Node] = []
	var first: Node = find_node(SCRIPT_EDITOR_DEBUGGER)
	if first == null:
		return out
	var parent: Node = first.get_parent()
	if parent == null:
		out.append(first)
		return out
	for child: Node in parent.get_children(true):
		if child.is_class(SCRIPT_EDITOR_DEBUGGER):
			out.append(child)
	return out


## The Tree of the Errors tab of the first debugger session, or null.
static func debugger_errors_tree() -> Tree:
	var debugger: Node = find_node(SCRIPT_EDITOR_DEBUGGER)
	if debugger == null:
		return null
	return _find_errors_tree(debugger)


static func _find_errors_tree(node: Node) -> Tree:
	if node is Tree and str(node.get_parent().name).begins_with(ERRORS_TAB_PREFIX):
		var tree: Tree = node
		return tree
	for child: Node in node.get_children(true):
		var found: Tree = _find_errors_tree(child)
		if found != null:
			return found
	return null


## The entries of the debugger's Errors tab, oldest first: {"kind": "error" or
## "warning", "message", "file"?, "line"?}. Empty when the tab cannot be
## found.
static func debugger_errors() -> Array:
	var out: Array = []
	var tree: Tree = debugger_errors_tree()
	if tree == null or tree.get_root() == null:
		return out
	var item: TreeItem = tree.get_root().get_first_child()
	while item != null:
		var entry: Dictionary = {
			"kind": "warning" if item.get_tooltip_text(1).begins_with("Warning") else "error",
			"message": item.get_text(1) if tree.columns > 1 else item.get_text(0),
		}
		var meta: Variant = item.get_metadata(0)
		if meta is Array:
			var location: Array = meta
			if location.size() >= 2:
				entry["file"] = str(location[0])
				entry["line"] = location[1]
		out.append(entry)
		item = item.get_next()
	return out


# --- output panel ----------------------------------------------------------


## The Clear button of the Output panel, or null.
static func output_clear_button() -> Button:
	var panel: Node = find_node(EDITOR_LOG)
	if panel == null:
		return null
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	var wanted: Shortcut = null
	if settings != null and settings.has_method("get_shortcut"):
		var found: Variant = settings.call("get_shortcut", CLEAR_OUTPUT_SHORTCUT)
		if found is Shortcut:
			wanted = found
	if wanted == null:
		return null
	var stack: Array[Node] = [panel]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is Button:
			var button: Button = node
			if button.shortcut == wanted:
				return button
		stack.append_array(node.get_children(true))
	return null


## Clears the Output panel the way its Clear button does. Returns false when
## the button could not be found.
static func clear_output_panel() -> bool:
	var button: Button = output_clear_button()
	if button == null:
		return false
	button.pressed.emit()
	return true


## The text the Output panel shows, or null when it cannot be found.
static func output_panel_text() -> Variant:
	var panel: Node = find_node(EDITOR_LOG)
	if panel == null:
		return null
	var label: Node = find_node("RichTextLabel", panel)
	if label is RichTextLabel:
		var rich: RichTextLabel = label
		return rich.get_parsed_text()
	return null
