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

const PROJECT_SETTINGS_EDITOR: String = "ProjectSettingsEditor"
const SECTIONED_INSPECTOR: String = "SectionedInspector"
const AUTOLOAD_SETTINGS: String = "EditorAutoloadSettings"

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
