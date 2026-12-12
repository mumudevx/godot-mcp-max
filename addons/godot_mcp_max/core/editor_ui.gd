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
## - The Input Map tab (an ActionMapEditor inside ProjectSettingsEditor) is
##   rebuilt from the input/* settings by
##   ProjectSettingsEditor._update_action_map_editor(), the method the dialog
##   calls after its own edits; set_input_action calls it after saving.
## These classes are internal editor classes; their nodes are found by class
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
##
## The editor tools (M2b) use these:
## - Main screens. EditorInterface.set_main_screen_editor() is public; the
##   list of main screens is read from the toggle buttons the main screen bar
##   holds (internal EditorMainScreen; each button's text is the screen's
##   name, which is what set_main_screen_editor takes), and the current one
##   is the pressed button.
## - Docks and bottom panels. Since Godot 4.6 every dock, including the
##   bottom panels, is an EditorDock with a public make_visible(). They are
##   found by class in the editor tree; their name is the title the editor
##   shows. A dock whose parent is the internal EditorBottomPanel is a
##   bottom panel.
## - The 3D editor camera. The camera of each 3D viewport is public
##   (get_editor_viewport_3d(i).get_camera_3d()), but its transform is
##   recomputed from the viewport's internal navigation state (View3DController
##   cursor: pivot, x and y rotation, distance) whenever the view moves, so
##   setting the camera directly would not last. The navigation state is
##   changed the way the user changes it: synthetic input events emitted on
##   the gui_input signal of the viewport's input surface (the Control whose
##   gui_input is connected to Node3DEditorViewport::_sinput): mouse motion
##   with the orbit or pan mouse button held, magnify gestures for the
##   distance, and the items of the viewport's View menu that carry the
##   editor shortcuts spatial_editor/focus_origin and
##   spatial_editor/switch_perspective_orthogonal (their id_pressed signal is
##   emitted, as choosing the item does).
## - The 2D editor view. CanvasItemEditor.center_at() is bound (centres the
##   view on a canvas point, offset rounded to whole pixels); the zoom is set
##   by emitting zoom_changed on the internal EditorZoomWidget, as its own
##   buttons do. The view is read from the edited scene's global canvas
##   transform (get_editor_viewport_2d()), which CanvasItemEditor sets to
##   scale(zoom) and origin -offset * zoom.
## - Scene tabs. save_all saves each unsaved scene by making it current;
##   to make a never-saved scene current again afterwards (it has no path
##   for open_scene_from_path) the tab is selected on the TabBar of the
##   internal EditorSceneTabs, which switches scenes as a click does.
## - Dialog actions. set_auto_dismiss presses a dialog's own OK or Cancel
##   button (pressed.emit()) or hides it, with public AcceptDialog API.

## The runtime tools (M3) use the debugger protocol itself:
## - Continue and break. EditorDebuggerSession has no method to continue a
##   game stopped in the debugger or to pause one. The editor's own Continue
##   and Break buttons send the protocol messages "continue" and "break"
##   (no arguments) to the game; EditorDebuggerSession.send_message() sends a
##   message of any name, so debugger_continue() and debugger_break() send
##   the same ones (verified on Godot 4.7.2: the session emits continued and
##   breaked as it does for the buttons, so the editor UI stays in step).
##   execute_game_script uses debugger_continue() to resume a game its code
##   stopped at a script error; debugger_break() is for tests.

## The visual tools (M4b) use one more:
## - Node configuration warnings. Node.get_configuration_warnings() is not
##   bound for scripts (only the _get_configuration_warnings() override of a
##   script is), so the warnings of engine classes such as GPUParticles3D
##   ("Nothing is visible because meshes have not been assigned to draw
##   passes.") cannot be read through the API. The Scene dock shows them as
##   the tooltip of a button on the node's row in the internal
##   SceneTreeEditor's Tree ("Node configuration warning:" followed by one
##   "•" line per warning); node_configuration_warnings() reads that
##   tooltip, finding the row by its metadata (the node's path, as the dock
##   stores it). Without the dock (or the row) the warnings are unknown (null)
##   and the tools say so. Verified on Godot 4.7.2, headless too.
##
## The physics, navigation and audio tools (M6b) use:
## - The same configuration warnings for many nodes at once
##   (nodes_configuration_warnings(), one wait for the dock).
## - The Audio panel. AudioServer.set_bus_layout() with fewer buses makes
##   the internal EditorAudioBuses rebuild its EditorAudioBus widgets, but
##   the old widgets still process once and read peaks of buses that are
##   gone ("Index p_bus = 1 is out of bounds"). quiet_audio_buses() stops
##   their processing before the layout is applied; the panel builds new
##   widgets from the new layout (verified on Godot 4.7.2).

const PROJECT_SETTINGS_EDITOR: String = "ProjectSettingsEditor"
const SECTIONED_INSPECTOR: String = "SectionedInspector"
const AUTOLOAD_SETTINGS: String = "EditorAutoloadSettings"
const SCRIPT_EDITOR_DEBUGGER: String = "ScriptEditorDebugger"
const EDITOR_LOG: String = "EditorLog"
const CLEAR_OUTPUT_SHORTCUT: String = "editor/clear_output"
## The names the editor gives the shortcuts the plugin looks for (the
## untranslated TTRC text of ED_SHORTCUT, kept as the Shortcut's resource
## name). Godot 4.5 has no EditorSettings.get_shortcut(), so there the
## shortcut is recognised by this name.
const SHORTCUT_NAMES: Dictionary = {
	"editor/clear_output": "Clear Output",
	"spatial_editor/switch_perspective_orthogonal": "Switch Perspective/Orthogonal View",
	"spatial_editor/focus_origin": "Focus Origin",
}
## The Errors tab of a debugger session is named "Errors" or "Errors (n)".
const ERRORS_TAB_PREFIX: String = "Errors"
const EDITOR_MAIN_SCREEN: String = "EditorMainScreen"
const EDITOR_DOCK: String = "EditorDock"
const EDITOR_BOTTOM_PANEL: String = "EditorBottomPanel"
const NODE_3D_EDITOR_VIEWPORT: String = "Node3DEditorViewport"
const CANVAS_ITEM_EDITOR: String = "CanvasItemEditor"
const EDITOR_ZOOM_WIDGET: String = "EditorZoomWidget"
const SURFACE_INPUT_METHOD: String = "_sinput"
const SCENE_TREE_EDITOR: String = "SceneTreeEditor"
const SCENE_TREE_DOCK: String = "SceneTreeDock"
const WARNING_BULLET: String = "•"
const EDITOR_AUDIO_BUSES: String = "EditorAudioBuses"
const EDITOR_AUDIO_BUS: String = "EditorAudioBus"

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


## Makes the Project Settings dialog's Input Map tab show the current
## input/* settings (ProjectSettingsEditor._update_action_map_editor, an
## internal method bound to scripts). Returns false when it is not there.
static func refresh_input_map() -> bool:
	var dialog: Node = project_settings_editor()
	if dialog == null or not dialog.has_method("_update_action_map_editor"):
		return false
	dialog.call("_update_action_map_editor")
	return true


## The action names the Input Map tab lists now (its tree's top items), or
## null when the tab could not be found.
static func input_map_tab_actions() -> Variant:
	var dialog: Node = project_settings_editor()
	if dialog == null:
		return null
	var editor: Node = find_node("ActionMapEditor", dialog)
	if editor == null:
		return null
	var tree: Tree = _first_tree(editor)
	if tree == null or tree.get_root() == null:
		return []
	var names: Array = []
	var item: TreeItem = tree.get_root().get_first_child()
	while item != null:
		names.append(item.get_text(0))
		item = item.get_next()
	return names


static func _first_tree(node: Node) -> Tree:
	if node is Tree:
		return node
	for child: Node in node.get_children():
		var found: Tree = _first_tree(child)
		if found != null:
			return found
	return null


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
	var wanted: Variant = editor_shortcut(CLEAR_OUTPUT_SHORTCUT)
	if wanted == null:
		return null
	var stack: Array[Node] = [panel]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is Button:
			var button: Button = node
			if shortcut_is(button.shortcut, wanted):
				return button
		stack.append_array(node.get_children(true))
	return null


## What identifies the editor shortcut at path: the Shortcut itself
## (EditorSettings.get_shortcut, Godot 4.6+), or on 4.5 its name from
## SHORTCUT_NAMES. null when neither is known.
static func editor_shortcut(path: String) -> Variant:
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	if settings != null and settings.has_method("get_shortcut"):
		var found: Variant = settings.call("get_shortcut", path)
		return found if found is Shortcut else null
	if SHORTCUT_NAMES.has(path):
		return str(SHORTCUT_NAMES[path])
	return null


## True when candidate is the shortcut editor_shortcut() returned.
static func shortcut_is(candidate: Shortcut, wanted: Variant) -> bool:
	if candidate == null:
		return false
	if wanted is Shortcut:
		return candidate == wanted
	return wanted is String and candidate.resource_name == wanted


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


# --- main screens ----------------------------------------------------------


## The toggle buttons of the main screen bar ("2D", "3D", "Script", ...), or
## an empty list when the bar cannot be found. Each button is named after its
## main screen; the bar is the container that holds both a "Script" and a
## "3D" or "2D" toggle button.
static func main_screen_buttons() -> Array[Button]:
	var out: Array[Button] = []
	var stack: Array[Node] = [EditorInterface.get_base_control()]
	var bar: Node = null
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is Button and str(node.name) == "Script" and _is_main_screen_bar(node.get_parent()):
			bar = node.get_parent()
			break
		stack.append_array(node.get_children(true))
	if bar == null:
		return out
	for child: Node in bar.get_children(true):
		if child is Button:
			var button: Button = child
			if button.toggle_mode and not button.text.is_empty():
				out.append(button)
	return out


static func _is_main_screen_bar(bar: Node) -> bool:
	if not bar is BoxContainer:
		return false
	var names: PackedStringArray = PackedStringArray()
	for child: Node in bar.get_children(true):
		if child is Button:
			var button: Button = child
			if button.toggle_mode and str(button.name) == button.text:
				names.append(button.text)
	return names.has("Script") and (names.has("3D") or names.has("2D"))


## Names of the main screens, in bar order.
static func main_screen_names() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for button: Button in main_screen_buttons():
		out.append(button.text)
	return out


## Name of the main screen shown now, or "".
static func current_main_screen() -> String:
	for button: Button in main_screen_buttons():
		if button.button_pressed:
			return button.text
	return ""


# --- docks -----------------------------------------------------------------


## Every EditorDock in the editor (Godot 4.6+), or an empty list.
static func docks() -> Array[Control]:
	var out: Array[Control] = []
	if not ClassDB.class_exists(EDITOR_DOCK):
		return out
	var stack: Array[Node] = [EditorInterface.get_base_control()]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node.is_class(EDITOR_DOCK) and node is Control:
			var dock: Control = node
			out.append(dock)
			continue
		stack.append_array(node.get_children(true))
	return out


## The name the editor shows for a dock: its title, or its node name.
static func dock_name(dock: Control) -> String:
	var title: Variant = dock.get("title")
	if title is String and not str(title).is_empty():
		return str(title)
	return str(dock.name)


## True when the dock sits in the bottom panel.
static func is_bottom_panel(dock: Control) -> bool:
	var parent: Node = dock.get_parent()
	return parent != null and parent.is_class(EDITOR_BOTTOM_PANEL)


# --- 3D viewport -----------------------------------------------------------


## The Node3DEditorViewport that holds 3D viewport index, or null.
static func node_3d_viewport(index: int = 0) -> Control:
	var sub: SubViewport = EditorInterface.get_editor_viewport_3d(index)
	var node: Node = sub
	while node != null and not node.is_class(NODE_3D_EDITOR_VIEWPORT):
		node = node.get_parent()
	return node as Control


## The input surface of a 3D viewport: the Control whose gui_input signal
## drives the viewport's navigation, or null.
static func node_3d_surface(index: int = 0) -> Control:
	var viewport: Control = node_3d_viewport(index)
	if viewport == null:
		return null
	for child: Node in viewport.get_children(true):
		if not child is Control:
			continue
		for connection: Dictionary in child.get_signal_connection_list("gui_input"):
			var callable: Callable = connection["callable"]
			if str(callable.get_method()).ends_with(SURFACE_INPUT_METHOD):
				return child as Control
	return null


## Runs the item of a 3D viewport's menus that carries the editor shortcut
## name (as choosing it in the View menu does). Returns false when no menu
## item has that shortcut.
static func run_3d_menu_shortcut(index: int, name: String) -> bool:
	var viewport: Control = node_3d_viewport(index)
	var wanted: Variant = editor_shortcut(name)
	if viewport == null or wanted == null:
		return false
	var stack: Array[Node] = [viewport]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is PopupMenu:
			var menu: PopupMenu = node
			for i: int in menu.item_count:
				if shortcut_is(menu.get_item_shortcut(i), wanted):
					menu.id_pressed.emit(menu.get_item_id(i))
					return true
		stack.append_array(node.get_children(true))
	return false


## Sends a mouse drag with button_mask held, then a motion without buttons
## so the viewport ends its navigation. With "warped mouse panning" on (the
## default) the viewport wraps each motion's relative distance to the
## surface size, so a long drag is sent as steps shorter than half the
## surface. The motions are placed at the surface centre, so the editor never
## warps the real mouse pointer.
static func drag_3d(surface: Control, button_mask: int, relative: Vector2) -> void:
	var rect: Rect2 = surface.get_global_rect()
	var center: Vector2 = rect.get_center()
	var step_limit: float = maxf(1.0, minf(rect.size.x, rect.size.y) * 0.4)
	var steps: int = maxi(1, ceili(maxf(absf(relative.x), absf(relative.y)) / step_limit))
	var step: Vector2 = relative / float(steps)
	for i: int in steps:
		var motion: InputEventMouseMotion = InputEventMouseMotion.new()
		motion.button_mask = button_mask as MouseButtonMask
		motion.position = center - rect.position
		motion.global_position = center
		motion.relative = step
		motion.screen_relative = step
		surface.gui_input.emit(motion)
	var release: InputEventMouseMotion = InputEventMouseMotion.new()
	release.position = center - rect.position
	release.global_position = center
	surface.gui_input.emit(release)


## Sends a magnify gesture: the view distance is divided by factor.
static func magnify_3d(surface: Control, factor: float) -> void:
	var gesture: InputEventMagnifyGesture = InputEventMagnifyGesture.new()
	gesture.position = surface.size / 2.0
	gesture.factor = factor
	surface.gui_input.emit(gesture)


# --- 2D viewport -----------------------------------------------------------


static func canvas_item_editor() -> Control:
	var screen: Node = EditorInterface.get_editor_main_screen()
	if screen == null:
		return null
	for child: Node in screen.get_children(true):
		if child.is_class(CANVAS_ITEM_EDITOR):
			return child as Control
	return find_node(CANVAS_ITEM_EDITOR) as Control


static func zoom_widget() -> Control:
	var editor: Control = canvas_item_editor()
	if editor == null:
		return null
	return find_node(EDITOR_ZOOM_WIDGET, editor) as Control


## The Control that shows the 2D view (the parent of the internal
## CanvasItemEditorViewport), or null.
static func canvas_view_control() -> Control:
	var editor: Control = canvas_item_editor()
	if editor == null:
		return null
	var inner: Node = find_node("CanvasItemEditorViewport", editor)
	if inner == null:
		return null
	return inner.get_parent() as Control


# --- scene tabs ------------------------------------------------------------


## Makes the scene tab at index current, as clicking it does. Returns false
## when the tab bar cannot be found or index is out of range.
static func select_scene_tab(index: int) -> bool:
	var tabs: Node = find_node("EditorSceneTabs")
	if tabs == null:
		return false
	var bar: Node = find_node("TabBar", tabs)
	if not bar is TabBar:
		return false
	var tab_bar: TabBar = bar
	if index < 0 or index >= tab_bar.tab_count:
		return false
	tab_bar.current_tab = index
	return true


# --- dialog actions --------------------------------------------------------


## Closes a dialog with "accept" (its OK button) or "cancel" (its Cancel
## button, or hiding it when it has none, which is what closing the window
## does).
static func dismiss_dialog(dialog: AcceptDialog, action: String) -> void:
	if action == "accept":
		var ok: Button = dialog.get_ok_button()
		if ok != null:
			ok.pressed.emit()
		if dialog.visible:
			dialog.hide()
		return
	if dialog is ConfirmationDialog:
		var confirm: ConfirmationDialog = dialog
		var cancel: Button = confirm.get_cancel_button()
		if cancel != null:
			cancel.pressed.emit()
	if dialog.visible:
		dialog.hide()
		dialog.canceled.emit()


# --- debugger protocol -------------------------------------------------------


## Lets a game stopped in the debugger continue, as the Continue button does.
static func debugger_continue(session: EditorDebuggerSession) -> void:
	if session != null and session.is_active():
		session.send_message("continue", [])


## Stops a running game in the debugger, as the Break (pause) button does.
static func debugger_break(session: EditorDebuggerSession) -> void:
	if session != null and session.is_active():
		session.send_message("break", [])


## The configuration warnings the Scene dock shows for node (an Array of
## strings, empty when there are none), or null when the dock or the node's
## row was not found. Waits a few frames so the dock has caught up with
## changes made just before.
static func node_configuration_warnings(node: Node) -> Variant:
	node.update_configuration_warnings()
	var tree_loop: SceneTree = Engine.get_main_loop() as SceneTree
	for i: int in 3:
		await tree_loop.process_frame
	var dock: Node = find_node(SCENE_TREE_DOCK)
	if dock == null:
		return null
	var editor: Node = find_node(SCENE_TREE_EDITOR, dock)
	if editor == null:
		return null
	var tree: Tree = null
	for child: Node in editor.get_children(true):
		if child is Tree:
			tree = child
			break
	if tree == null or tree.get_root() == null:
		return null
	var wanted: NodePath = node.get_path()
	var stack: Array[TreeItem] = [tree.get_root()]
	while not stack.is_empty():
		var item: TreeItem = stack.pop_back()
		var meta: Variant = item.get_metadata(0)
		if meta is NodePath and NodePath(str(meta)) == wanted:
			var out: Array = []
			for b: int in item.get_button_count(0):
				var tooltip: String = item.get_button_tooltip_text(0, b)
				if not tooltip.contains(WARNING_BULLET):
					continue
				for line: String in tooltip.split("\n"):
					var text: String = line.strip_edges()
					if text.begins_with(WARNING_BULLET):
						out.append(text.trim_prefix(WARNING_BULLET).strip_edges())
			return out
		stack.append_array(item.get_children())
	return null


## node_configuration_warnings() for many nodes at once: {node: Array or
## null}, waiting for the dock only once.
static func nodes_configuration_warnings(nodes: Array[Node]) -> Dictionary:
	var out: Dictionary = {}
	if nodes.is_empty():
		return out
	for node: Node in nodes:
		node.update_configuration_warnings()
	var tree_loop: SceneTree = Engine.get_main_loop() as SceneTree
	for i: int in 3:
		await tree_loop.process_frame
	var rows: Dictionary = {}
	var dock: Node = find_node(SCENE_TREE_DOCK)
	var editor: Node = find_node(SCENE_TREE_EDITOR, dock) if dock != null else null
	var tree: Tree = null
	if editor != null:
		for child: Node in editor.get_children(true):
			if child is Tree:
				tree = child
				break
	if tree != null and tree.get_root() != null:
		var stack: Array[TreeItem] = [tree.get_root()]
		while not stack.is_empty():
			var item: TreeItem = stack.pop_back()
			var meta: Variant = item.get_metadata(0)
			if meta is NodePath:
				rows[str(meta)] = item
			stack.append_array(item.get_children())
	for node: Node in nodes:
		var key: String = str(node.get_path())
		if not rows.has(key):
			out[node] = null
			continue
		var row: TreeItem = rows[key]
		var warnings: Array = []
		for b: int in row.get_button_count(0):
			var tooltip: String = row.get_button_tooltip_text(0, b)
			if not tooltip.contains(WARNING_BULLET):
				continue
			for line: String in tooltip.split("\n"):
				var text: String = line.strip_edges()
				if text.begins_with(WARNING_BULLET):
					warnings.append(text.trim_prefix(WARNING_BULLET).strip_edges())
		out[node] = warnings
	return out


## Stops the processing of the Audio panel's bus widgets, before a bus
## layout with fewer buses is applied (see the header).
static func quiet_audio_buses() -> void:
	var panel: Node = find_node(EDITOR_AUDIO_BUSES)
	if panel == null:
		return
	var stack: Array[Node] = [panel]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node.get_class() == EDITOR_AUDIO_BUS:
			node.set_process(false)
			node.set_physics_process(false)
			continue
		stack.append_array(node.get_children(true))
