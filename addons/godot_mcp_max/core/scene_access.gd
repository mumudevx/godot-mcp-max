@tool
extends RefCounted
## Access to the scenes open in the editor, node-path resolution and scene
## targeting, shared by every tool that reads or edits a scene.
##
## Open scenes. EditorInterface.get_open_scenes() and get_unsaved_scenes()
## (Godot 4.7+; older versions read the "(*)" marks of the scene tabs)
## report a scene by the path it had when it was opened: after "Save Scene
## As" they keep the old path (verified on Godot 4.7.2). The roots returned by
## get_open_scene_roots() carry the current path, so the tab list is built
## from the roots and the unsaved flags are matched to them by tab index.
##
## Node paths. A node is addressed by its path relative to the scene root;
## "." and "" are the root. When the plain lookup fails, a path whose first
## segment is the root's own name is also accepted ("Main/Player" for
## "Player"). "%Name" finds a unique-name node, as in GDScript. Absolute
## "/root/..." paths are refused. Every node is reported back as its path
## relative to the root, "." for the root.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const MAX_SUGGESTIONS: int = 5
const SCENE_EXTENSIONS: PackedStringArray = ["tscn", "scn", "escn"]
## Frames open_scene waits for the editor to make a scene current.
const OPEN_WAIT_FRAMES: int = 30


# --- open scenes -----------------------------------------------------------


static func edited_root() -> Node:
	return EditorInterface.get_edited_scene_root()


## The scene's res:// path, or null when it has never been saved.
static func path_or_null(root: Node) -> Variant:
	if root == null or root.scene_file_path.is_empty():
		return null
	return root.scene_file_path


## One entry per open scene tab that has a root, in tab order:
## {"root": Node, "path": String ("" when never saved), "unsaved": bool}.
static func tabs() -> Array[Dictionary]:
	var roots: Array[Node] = EditorInterface.get_open_scene_roots()
	var stale_paths: PackedStringArray = EditorInterface.get_open_scenes()
	var out: Array[Dictionary] = []
	if not EditorInterface.has_method("get_unsaved_scenes"):
		var flags: Array[bool] = _unsaved_flags_from_tab_titles(roots)
		for i: int in roots.size():
			var root: Node = roots[i]
			out.append({"root": root, "path": root.scene_file_path, "unsaved": flags[i]})
		return out
	var unsaved_paths: PackedStringArray = EditorInterface.call("get_unsaved_scenes")
	var aligned: bool = stale_paths.size() == roots.size()
	for i: int in roots.size():
		var root: Node = roots[i]
		var key: String = stale_paths[i] if aligned else root.scene_file_path
		out.append({"root": root, "path": root.scene_file_path, "unsaved": unsaved_paths.has(key)})
	return out


## Waits until is_unsaved() and tabs() reflect the last history change.
## Before Godot 4.7 they read the scene tab titles, which the editor updates
## in its own process step after an undo or redo (a frame later; the
## process_frame signal comes before that step, so two are awaited); from 4.7
## this returns at once.
static func settle_unsaved() -> void:
	if EditorInterface.has_method("get_unsaved_scenes"):
		return
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	await tree.process_frame
	await tree.process_frame


## Unsaved flags for the roots, read from the scene tab titles: the editor
## appends "(*)" to the title of a tab with unsaved changes. Used before
## Godot 4.7, which has no EditorInterface.get_unsaved_scenes(). The tab bar
## holds one tab per open scene in the order of get_open_scene_roots(), plus
## an "[empty]" tab when no scene is open; when the counts differ the tabs are
## matched in order by title.
static func _unsaved_flags_from_tab_titles(roots: Array[Node]) -> Array[bool]:
	var flags: Array[bool] = []
	flags.resize(roots.size())
	flags.fill(false)
	var titles: PackedStringArray = scene_tab_titles()
	if titles.size() == roots.size():
		for i: int in roots.size():
			flags[i] = titles[i].ends_with("(*)")
		return flags
	var next: int = 0
	for i: int in roots.size():
		var root: Node = roots[i]
		var names: PackedStringArray = [str(root.name)]
		if not root.scene_file_path.is_empty():
			names.append(root.scene_file_path.get_file().get_basename())
		for t: int in range(next, titles.size()):
			var title: String = titles[t].trim_suffix("(*)").strip_edges()
			if names.has(title):
				flags[i] = titles[t].ends_with("(*)")
				next = t + 1
				break
	return flags


## The titles of the editor's scene tabs, in tab order (empty when the tab
## bar cannot be found).
static func scene_tab_titles() -> PackedStringArray:
	var out: PackedStringArray = []
	var holder: Node = EditorUi.find_node("EditorSceneTabs")
	if holder == null:
		return out
	var bar: Node = EditorUi.find_node("TabBar", holder)
	if not bar is TabBar:
		return out
	var tab_bar: TabBar = bar
	for i: int in tab_bar.tab_count:
		out.append(tab_bar.get_tab_title(i))
	return out


## Closes the current scene without saving, as EditorInterface.close_scene()
## does, after letting the editor finish the switch to it: switching scenes
## queues deferred calls for the scene's editor plugins, and Godot 4.5
## crashed (EditorPluginList, signal 11) when the scene was closed before
## they ran. Clears the selection first so no editor plugin keeps editing a
## node of the closed scene.
static func close_current() -> Error:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	EditorInterface.get_selection().clear()
	await tree.process_frame
	await tree.process_frame
	return EditorInterface.close_scene()


## Paths of the open scenes that have been saved at least once, in tab order.
static func open_scene_paths() -> Array:
	var out: Array = []
	for tab: Dictionary in tabs():
		var path: String = tab["path"]
		if not path.is_empty():
			out.append(path)
	return out


## The root of the open scene saved at path, or null.
static func find_open_root(path: String) -> Node:
	for tab: Dictionary in tabs():
		if tab["path"] == path:
			var root: Node = tab["root"]
			return root
	return null


static func is_unsaved(root: Node) -> bool:
	if root == null:
		return false
	for tab: Dictionary in tabs():
		if tab["root"] == root:
			return tab["unsaved"]
	return false


## Paths of the open scenes with unsaved changes; never-saved scenes are
## left out because they have no path.
static func unsaved_scene_paths() -> Array:
	var out: Array = []
	for tab: Dictionary in tabs():
		var path: String = tab["path"]
		if tab["unsaved"] and not path.is_empty():
			out.append(path)
	return out


## True when an open scene has never been saved and has changes.
static func has_unsaved_new_scene() -> bool:
	for tab: Dictionary in tabs():
		var path: String = tab["path"]
		if tab["unsaved"] and path.is_empty():
			return true
	return false


# --- scene paths -----------------------------------------------------------


## Normalises a scene path parameter and checks that it names an existing
## scene file. Returns the res:// path or an error.
static func existing_scene_path(input: String, key: String = "path") -> Variant:
	var normalized: Variant = Paths.normalize(input)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if not SCENE_EXTENSIONS.has(path.get_extension().to_lower()):
		return Errors.invalid_params(
			"%s must be a scene file (.tscn, .scn or .escn); got %s." % [key, path],
			"Find scenes with search_files {\"query\": \"*.tscn\", \"match\": \"glob\"}."
		)
	if not Paths.file_exists(path):
		return Paths.not_found(path, "scene")
	return path


## Dependencies of a resource file that do not exist, as res:// paths.
static func missing_dependencies(path: String) -> Array:
	var out: Array = []
	for dep: String in ResourceLoader.get_dependencies(path):
		var dep_path: String = dependency_path(dep)
		if dep_path.is_empty():
			continue
		if not ResourceLoader.exists(dep_path) and not FileAccess.file_exists(dep_path):
			out.append(dep_path)
	return out


## The path part of a ResourceLoader.get_dependencies() entry, which is a
## plain path or "uid://...::Type::res://path".
static func dependency_path(entry: String) -> String:
	var parts: PackedStringArray = entry.split("::")
	var last: String = parts[parts.size() - 1]
	if last.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(last)
		if ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
		return last
	return last


## Loads a scene file without instancing it, to find out whether the editor
## could open it. Returns the PackedScene, or an error naming the missing
## dependencies or the load errors the engine logged.
static func load_packed_scene(path: String, log_buffer: LogBuffer) -> Variant:
	var missing: Array = missing_dependencies(path)
	if not missing.is_empty():
		return Errors.invalid_params(
			"%s has missing dependencies: %s." % [path, ", ".join(PackedStringArray(missing))],
			"Restore the missing files or fix the paths in the scene file; the editor would only show a dependency error dialog.",
			{"path": path, "missing_dependencies": missing}
		)
	var since: int = latest_log_seq(log_buffer)
	var resource: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REUSE)
	var scene: PackedScene = resource as PackedScene
	if scene == null:
		var errors: Array = log_errors_since(log_buffer, since)
		var cause: String = "it is not a valid scene file" if errors.is_empty() else str(errors[0])
		return Errors.invalid_params(
			"%s could not be loaded: %s" % [path, cause],
			"Read the file with get_scene_file_content to see what is wrong with it.",
			{"path": path, "errors": errors}
		)
	return scene


static func latest_log_seq(log_buffer: LogBuffer) -> int:
	if log_buffer == null:
		return 0
	var latest: int = log_buffer.get_since(1 << 62)["latest"]
	return latest


## Texts of the errors logged after sequence number since.
static func log_errors_since(log_buffer: LogBuffer, since: int) -> Array:
	var out: Array = []
	if log_buffer == null:
		return out
	var entries: Array = log_buffer.get_since(since)["entries"]
	for entry: Dictionary in entries:
		if entry.get("kind") == "error":
			out.append(str(entry.get("text", "")))
	return out


# --- opening and targeting -------------------------------------------------


## Makes the scene at path the current edited scene, opening it when it is
## not open. Returns {"root", "already_open", "switched", "opened"} or an
## error. Never leaves an editor dialog open.
static func open(path: String, log_buffer: LogBuffer) -> Variant:
	var starting: Errors.McpError = await EditorFiles.wait_for_startup()
	if starting != null:
		return starting
	var root: Node = edited_root()
	if root != null and root.scene_file_path == path:
		return {"root": root, "already_open": true, "switched": false, "opened": false}
	var already_open: bool = find_open_root(path) != null
	if not already_open:
		var loaded: Variant = load_packed_scene(path, log_buffer)
		if loaded is Errors.McpError:
			return loaded
	var dialogs_before: Array[Window] = EditorUi.visible_dialogs()
	var since: int = latest_log_seq(log_buffer)
	EditorInterface.open_scene_from_path(path)
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	for i: int in OPEN_WAIT_FRAMES:
		root = edited_root()
		if root != null and root.scene_file_path == path:
			break
		await tree.process_frame
	var dialogs: Array = EditorUi.close_new_dialogs(dialogs_before)
	root = edited_root()
	if root == null or root.scene_file_path != path:
		if not dialogs.is_empty():
			return dialog_error("The editor could not open %s." % path, dialogs)
		var errors: Array = log_errors_since(log_buffer, since)
		return Errors.internal(
			"The editor did not open %s." % path,
			"Open the scene in the editor to see what is wrong with it." if errors.is_empty() else str(errors[0]),
			{"path": path, "errors": errors}
		)
	if not dialogs.is_empty():
		return dialog_error("Opening %s raised an editor dialog." % path, dialogs)
	return {"root": root, "already_open": already_open, "switched": already_open, "opened": not already_open}


## The editor_busy error for dialogs a call raised (and closed again).
static func dialog_error(message: String, dialogs: Array) -> Errors.McpError:
	var texts: PackedStringArray = PackedStringArray()
	for info: Dictionary in dialogs:
		var text: String = str(info.get("text", ""))
		texts.append(str(info.get("title", "")) + (": " + text if not text.is_empty() else ""))
	return Errors.editor_busy(
		"%s The editor showed a dialog: %s" % [message, "; ".join(texts)],
		"The dialog was closed again. Fix the cause it names and retry.",
		{"dialogs": dialogs}
	)


## Resolves the optional "scene" parameter. Without it the current edited
## scene is used (no_scene_open when there is none). With it, that scene is
## made current: switched to when open in another tab, opened otherwise.
## Returns {"root": Node, "path": res path or null, "flags": {"scene_switched"
## or "scene_opened": true, or empty}} or an error.
static func target(params: Dictionary, log_buffer: LogBuffer) -> Variant:
	var starting: Errors.McpError = await EditorFiles.wait_for_startup()
	if starting != null:
		return starting
	var raw: Variant = params.get("scene")
	if raw == null:
		var root: Node = edited_root()
		if root == null:
			return Errors.no_scene_open(
				"No scene is open in the editor.",
				"Open one with open_scene, create one with create_scene, or pass scene: \"res://...\"."
			)
		return {"root": root, "path": path_or_null(root), "flags": {}}
	if not raw is String:
		return Errors.invalid_params("scene must be a non-empty res:// path of a scene file.")
	var raw_text: String = raw
	if raw_text.is_empty():
		return Errors.invalid_params("scene must be a non-empty res:// path of a scene file.")
	var checked: Variant = existing_scene_path(raw_text, "scene")
	if checked is Errors.McpError:
		return checked
	var path: String = checked
	var opened: Variant = await open(path, log_buffer)
	if opened is Errors.McpError:
		return opened
	var info: Dictionary = opened
	var flags: Dictionary = {}
	if info["switched"]:
		flags["scene_switched"] = true
	elif info["opened"]:
		flags["scene_opened"] = true
	return {"root": info["root"], "path": path, "flags": flags}


# --- node paths ------------------------------------------------------------


## Canonical path of node relative to root: "." for the root itself.
static func node_path(root: Node, node: Node) -> String:
	if node == root:
		return "."
	return str(root.get_path_to(node))


## Resolves a node path in the scene of root. Returns the Node, or an error:
## invalid_params for absolute paths, not_found with suggestions otherwise.
static func resolve(root: Node, input: String, key: String = "path") -> Variant:
	var text: String = input.strip_edges()
	if text == "" or text == "." or text == "./":
		return root
	if text.begins_with("/"):
		return Errors.invalid_params(
			"%s must be relative to the scene root; absolute paths such as %s are not accepted." % [key, text],
			"Use the path relative to the scene root, for example \"Player/Sprite\", or \".\" for the root itself."
		)
	if text.begins_with("./"):
		text = text.substr(2)
	var node: Node = _lookup(root, text)
	if node == null:
		var parts: PackedStringArray = text.split("/", false)
		if parts.size() > 0 and parts[0] == str(root.name):
			var rest: String = "/".join(parts.slice(1))
			node = root if rest.is_empty() else _lookup(root, rest)
	if node == null:
		var suggestions: Array = suggest(root, text)
		var hint: String = "Read the scene's node paths with get_scene_tree."
		if not suggestions.is_empty():
			hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
		return Errors.not_found(
			"No node at %s in the scene %s." % [text, str(root.name)],
			hint,
			{"path": text, "suggestions": suggestions}
		)
	if node != root and not belongs_to_scene(root, node):
		var instance: Node = closed_instance_of(root, node)
		var instance_path: String = node_path(root, instance) if instance != null else ""
		var instance_file: String = instance.scene_file_path if instance != null else ""
		return Errors.invalid_params(
			"%s is inside an instanced scene and is not part of this scene: %s is an instance of %s without editable children." % [text, instance_path, instance_file],
			"Address the instance root %s itself, enable editable children on it in the editor (right-click > Editable Children), or open %s and edit it there." % [instance_path, instance_file],
			{"path": text, "instance_root": instance_path, "instance": instance_file}
		)
	return node


static func _lookup(root: Node, text: String) -> Node:
	if text.contains(":"):
		return null
	return root.get_node_or_null(NodePath(text))


## True when node is saved in the scene of root: owned by root, or inside an
## instance whose children are editable.
static func belongs_to_scene(root: Node, node: Node) -> bool:
	if node == root:
		return true
	if not root.is_ancestor_of(node):
		return false
	var owner: Node = node.owner
	if owner == root:
		return true
	while owner != null and owner != root:
		if not root.is_editable_instance(owner):
			return false
		owner = owner.owner
	return owner == root


## The instance (owner) without editable children that hides node from the
## scene of root, or null when node is part of the scene.
static func closed_instance_of(root: Node, node: Node) -> Node:
	var owner: Node = node.owner
	var found: Node = null
	while owner != null and owner != root:
		if not root.is_editable_instance(owner):
			found = owner
		owner = owner.owner
	return found


## Children of node that are listed as part of the scene: all children
## owned by the scene or by an editable instance. Children of a
## non-editable instance are hidden.
static func scene_children(root: Node, node: Node) -> Array[Node]:
	var out: Array[Node] = []
	if node != root and is_instance_root(root, node) and not root.is_editable_instance(node):
		return out
	for child: Node in node.get_children():
		if belongs_to_scene(root, child):
			out.append(child)
	return out


## True when node is the root of a scene instanced into the scene of root.
static func is_instance_root(root: Node, node: Node) -> bool:
	return node != root and not node.scene_file_path.is_empty()


## Number of nodes of the scene below (and including) node.
static func count_nodes(root: Node, node: Node) -> int:
	var count: int = 1
	for child: Node in scene_children(root, node):
		count += count_nodes(root, child)
	return count


## Up to five node paths of the scene that look most like text.
static func suggest(root: Node, text: String) -> Array:
	var wanted: String = text.to_lower()
	var wanted_name: String = text.get_file().to_lower()
	var scored: Array = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		var path: String = node_path(root, node)
		var score: float = maxf(wanted.similarity(path.to_lower()), wanted_name.similarity(str(node.name).to_lower()))
		if score > 0.0:
			scored.append([score, path])
		stack.append_array(scene_children(root, node))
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


## Groups of node that are saved in the scene of root, sorted. The engine's
## internal groups (names starting with "_") are left out, and so are groups
## that come from an instanced or inherited scene, which are saved in that
## scene's own file.
static func saved_groups(root: Node, node: Node) -> Array:
	var inherited: Array = inherited_groups(root, node)
	var out: Array = []
	for group: StringName in node.get_groups():
		var text: String = str(group)
		if not text.begins_with("_") and not inherited.has(text):
			out.append(text)
	out.sort()
	return out


## Groups node gets from the scene it was instanced or inherited from.
static func inherited_groups(root: Node, node: Node) -> Array:
	var state: SceneState = null
	var relative: String = "."
	if is_instance_root(root, node):
		state = _file_state(node.scene_file_path)
	elif node == root or node.owner == root:
		var own: SceneState = _file_state(root.scene_file_path)
		state = own.get_base_scene_state() if own != null else null
		relative = node_path(root, node)
	elif node.owner != null:
		state = _file_state(node.owner.scene_file_path)
		relative = str(node.owner.get_path_to(node))
	if state == null:
		return []
	return _state_groups(state, relative, 0)


static func _file_state(path: String) -> SceneState:
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var packed: PackedScene = ResourceLoader.load(path) as PackedScene
	return packed.get_state() if packed != null else null


## Groups the node at relative has in state, its instanced scene and its base
## scenes.
static func _state_groups(state: SceneState, relative: String, depth: int) -> Array:
	var out: Array = []
	if depth > 32:
		return out
	for i: int in state.get_node_count():
		if state_path(state.get_node_path(i)) != relative:
			continue
		for group: String in state.get_node_groups(i):
			out.append(group)
		var instance: PackedScene = state.get_node_instance(i)
		if instance != null:
			out.append_array(_state_groups(instance.get_state(), ".", depth + 1))
	var base: SceneState = state.get_base_scene_state()
	if base != null:
		out.append_array(_state_groups(base, relative, depth + 1))
	return out


## "." for the root, "A/B" for others (SceneState paths may start with "./").
static func state_path(path: NodePath) -> String:
	var text: String = str(path)
	if text == "." or text.is_empty():
		return "."
	if text.begins_with("./"):
		return text.substr(2)
	return text
