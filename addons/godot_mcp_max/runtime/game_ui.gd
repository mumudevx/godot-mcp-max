extends RefCounted
## What a player can see and use on screen: find_ui_elements,
## click_button_by_text and assert_screen_text, game side.
##
## Measured on Godot 4.7.2 (headless and windowed):
## - Control.get_screen_transform() maps a control to root viewport
##   coordinates also inside an embedded popup Window or a SubViewport shown
##   by a SubViewportContainer (the root embeds subwindows by default). A
##   SubViewport that is not inside a container is drawn into a texture
##   somewhere, so its controls have no known place on screen.
## - The engine has no public "which control is at this point" query, so the
##   covering check (pick()) follows the rules of the engine's own GUI
##   picking: embedded windows first, then the root controls by canvas layer
##   and tree order (later on top), children before parents, a control with
##   clip_contents only where its rectangle is, controls with mouse_filter
##   IGNORE skipped (their children are still found). covered_by therefore
##   says where a click at the element's centre would land, not whether it
##   is visually hidden: a transparent control that stops the mouse covers.
## - Text lives in: Label.text (visible_characters, uppercase), RichTextLabel
##   .get_parsed_text(), Button / LinkButton / MenuButton .text, OptionButton
##   (its selected item), LineEdit and TextEdit .text (placeholder_text when
##   empty), ItemList, Tree and TabBar items (with their own rectangles),
##   TabContainer tabs, SpinBox (its line edit), ProgressBar (the percentage
##   it shows), tooltip_text (not drawn until hovered, so reported apart),
##   Label3D.text in the 3D world (through the current camera). Text a script
##   draws itself (draw_string in _draw), text in textures, and items of a
##   PopupMenu (no item rectangles are exposed) cannot be placed or found.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const GameInput := preload("res://addons/godot_mcp_max/runtime/game_input.gd")

const DEFAULT_LIMIT: int = 200
const MAX_LIMIT: int = 2000
const MAX_WAIT_MS: int = 60000
const MAX_VISIBLE_TEXTS: int = 50
const MAX_TREE_ITEMS: int = 500
const SEARCHED_KINDS: PackedStringArray = [
	"Label", "RichTextLabel", "Button and every BaseButton with text", "OptionButton (selected item)",
	"LineEdit", "TextEdit", "SpinBox", "ProgressBar (percentage)", "ItemList items", "Tree items",
	"TabBar and TabContainer tabs", "PopupMenu items (no rectangles)", "Label3D",
]
const NOT_SEARCHED: String = "Text drawn by scripts (draw_string in _draw), text inside textures or images, tooltips that are not shown, and Label3D nodes in a SubViewport are not found."
## Click types of click_button_by_text besides engine and script classes.
const CLICK_TABS: PackedStringArray = ["tab", "TabBar", "TabContainer"]
const CLICK_ITEMS: PackedStringArray = ["item", "ItemList"]

var _commands: Object = null
var _input: GameInput = null


func _init(commands: Object, input: GameInput) -> void:
	_commands = commands
	_input = input


static func tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


static func root() -> Window:
	return tree().root


static func _r(value: float) -> float:
	return roundf(value * 100.0) / 100.0


static func rect_array(rect: Rect2) -> Array:
	return [_r(rect.position.x), _r(rect.position.y), _r(rect.size.x), _r(rect.size.y)]


static func _rect_of(holder: Dictionary, key: String) -> Array:
	var rect: Rect2 = holder.get(key, Rect2())
	return rect_array(rect)


static func _point_array(point: Vector2) -> Array:
	return [_r(point.x), _r(point.y)]


# --- where a control is --------------------------------------------------------


## {"xform": Transform2D to root viewport coordinates, "clip": Rect2 the
## control can be seen in (viewport rect, windows and containers it is in),
## "visible": the windows and containers on the way are visible} or
## {"offscreen": reason} for a control whose viewport is not shown on the
## root viewport.
static func placement(control: Control) -> Dictionary:
	var main: Window = root()
	var clip: Rect2 = main.get_visible_rect()
	var visible: bool = true
	var viewport: Viewport = control.get_viewport()
	while viewport != main:
		if viewport is Window:
			var window: Window = viewport
			if not window.is_embedded():
				return {"offscreen": "it is in the separate window %s" % str(window.get_path()), "window": str(window.get_path())}
			visible = visible and window.visible
			clip = clip.intersection(Rect2(Vector2(window.position), Vector2(window.size)))
			var holder: Node = window.get_parent()
			viewport = holder.get_viewport() if holder != null else main
		elif viewport is SubViewport:
			var container: Node = viewport.get_parent()
			if not container is SubViewportContainer:
				return {"offscreen": "it is in the SubViewport %s, which no SubViewportContainer shows" % str(viewport.get_path()), "subviewport": str(viewport.get_path())}
			var shown: SubViewportContainer = container
			visible = visible and shown.is_visible_in_tree()
			var outer: Dictionary = placement(shown)
			if outer.has("offscreen"):
				return outer
			var outer_xform: Transform2D = outer["xform"]
			clip = clip.intersection(outer_xform * Rect2(Vector2.ZERO, shown.size))
			visible = visible and outer["visible"] == true
			break
		else:
			return {"offscreen": "it is in the viewport %s" % str(viewport.get_path())}
	return {"xform": control.get_screen_transform(), "clip": clip, "visible": visible}


## The part of a control's rectangle (in viewport coordinates) that is not
## clipped by an ancestor with clip_contents, or an empty rect.
static func clipped_rect(control: Control, rect: Rect2, clip: Rect2) -> Rect2:
	var visible_part: Rect2 = rect.intersection(clip)
	var walker: Node = control.get_parent()
	while walker is Control:
		var ancestor: Control = walker
		if ancestor.clip_contents:
			var ancestor_rect: Rect2 = ancestor.get_screen_transform() * Rect2(Vector2.ZERO, ancestor.size)
			visible_part = visible_part.intersection(ancestor_rect)
		if ancestor.top_level:
			break
		walker = ancestor.get_parent()
	if visible_part.size.x <= 0.0 or visible_part.size.y <= 0.0:
		return Rect2()
	return visible_part


# --- picking -------------------------------------------------------------------


## The Control (or embedded Window) a click at point (root viewport
## coordinates) reaches, or null when it reaches no control.
static func pick(point: Vector2) -> Object:
	return _pick_in(root(), point)


static func _pick_in(viewport: Viewport, point: Vector2) -> Object:
	# Embedded windows are drawn over the viewport's controls.
	var windows: Array[Window] = []
	_embedded_windows(viewport, windows)
	for i: int in range(windows.size() - 1, -1, -1):
		var window: Window = windows[i]
		var area: Rect2 = Rect2(Vector2(window.position), Vector2(window.size))
		if not area.has_point(point):
			continue
		var inner: Vector2 = window.get_final_transform().affine_inverse() * (point - Vector2(window.position))
		var hit: Object = _pick_in(window, inner)
		return hit if hit != null else window
	var roots: Array[Control] = []
	_gui_roots(viewport, roots)
	roots.sort_custom(_draws_before)
	for i: int in range(roots.size() - 1, -1, -1):
		var hit: Control = _find(roots[i], point)
		if hit != null:
			if hit is SubViewportContainer:
				var shown_container: SubViewportContainer = hit
				var deeper: Object = _pick_container(shown_container, point)
				if deeper != null:
					return deeper
			return hit
	return null


static func _pick_container(container: SubViewportContainer, point: Vector2) -> Object:
	var local: Vector2 = container.get_global_transform_with_canvas().affine_inverse() * point
	if container.stretch:
		local /= float(maxi(1, container.stretch_shrink))
	for child: Node in container.get_children():
		if child is SubViewport:
			var inner_viewport: SubViewport = child
			var hit: Object = _pick_in(inner_viewport, local)
			if hit != null:
				return hit
	return null


## Visible windows embedded in a viewport (searched below node, not into
## other viewports).
static func _embedded_windows(node: Node, out: Array[Window]) -> void:
	for child: Node in node.get_children(true):
		if child is Window:
			var window: Window = child
			if window.visible and window.is_embedded():
				out.append(window)
			continue
		if child is SubViewport:
			continue
		_embedded_windows(child, out)


## Visible controls of a viewport whose parent is not a control, or that are
## top_level: the roots the engine's GUI picking starts from.
static func _gui_roots(node: Node, out: Array[Control]) -> void:
	for child: Node in node.get_children(true):
		if child is Viewport:
			continue
		if child is Control:
			var control: Control = child
			if (not control.get_parent() is Control or control.top_level) and control.is_visible_in_tree():
				out.append(control)
		_gui_roots(child, out)


static func _layer_of(control: Control) -> int:
	var layer: CanvasLayer = control.get_canvas_layer_node()
	return layer.layer if layer != null else 0


## Sort order of GUI roots: lower canvas layers first, then tree order.
static func _draws_before(a: Control, b: Control) -> bool:
	var la: int = _layer_of(a)
	var lb: int = _layer_of(b)
	if la != lb:
		return la < lb
	return b.is_greater_than(a)


static func _find(control: Control, point: Vector2) -> Control:
	if not control.visible:
		return null
	var local: Vector2 = control.get_global_transform_with_canvas().affine_inverse() * point
	var inside: bool = Rect2(Vector2.ZERO, control.size).has_point(local)
	if control.clip_contents and not inside:
		return null
	var children: Array[Node] = control.get_children(true)
	for i: int in range(children.size() - 1, -1, -1):
		if not children[i] is Control:
			continue
		var child: Control = children[i]
		if child.top_level:
			continue
		var hit: Control = _find(child, point)
		if hit != null:
			return hit
	if control.mouse_filter != Control.MOUSE_FILTER_IGNORE and inside:
		return control
	return null


## The node a click at the element's centre reaches instead of it, or null
## when the click reaches it (or one of its children or ancestors).
static func covering(control: Control, point: Vector2) -> Object:
	var hit: Object = pick(point)
	if hit == null or hit == control:
		return null
	if hit is Node:
		var node: Node = hit
		if control.is_ancestor_of(node) or node.is_ancestor_of(control):
			return null
		# A container that shows the control's SubViewport is the way in.
		if node is SubViewportContainer and node.is_ancestor_of(control):
			return null
	return hit


# --- text and state of a control ------------------------------------------------


## Internal parts of composite controls, reported through their owner.
static func _is_internal_part(control: Control) -> bool:
	var parent: Node = control.get_parent()
	if parent is SpinBox and control is LineEdit:
		return true
	if control is TabBar:
		# A TabContainer's own TabBar sits in an internal container below it.
		var walker: Node = parent
		for _level: int in 3:
			if walker == null:
				break
			if walker is TabContainer:
				var tabs: TabContainer = walker
				return tabs.get_tab_bar() == control
			walker = walker.get_parent()
	if control is ScrollBar and parent is ScrollContainer:
		return true
	if control is ScrollBar and (parent is ItemList or parent is Tree or parent is TextEdit or parent is RichTextLabel):
		return true
	return false


static func is_interactive(control: Control) -> bool:
	return control is BaseButton or control is LineEdit or control is TextEdit or control is Slider \
		or control is SpinBox or control is ItemList or control is Tree or control is TabBar or control is TabContainer


## {"text", "placeholder"?, "value"?, "disabled"?, "items"?} of a control.
static func describe_control(control: Control) -> Dictionary:
	var out: Dictionary = {"text": ""}
	if control is Label:
		var label: Label = control
		var text: String = label.text
		if label.uppercase:
			text = text.to_upper()
		if label.visible_characters >= 0:
			text = text.substr(0, label.visible_characters)
		out["text"] = text
	elif control is RichTextLabel:
		var rich: RichTextLabel = control
		var parsed: String = rich.get_parsed_text()
		if rich.visible_characters >= 0:
			parsed = parsed.substr(0, rich.visible_characters)
		out["text"] = parsed
	elif control is LineEdit:
		var line: LineEdit = control
		if line.text.is_empty() and not line.placeholder_text.is_empty():
			out["text"] = line.placeholder_text
			out["placeholder"] = true
		else:
			out["text"] = line.text if not line.secret else line.secret_character.repeat(line.text.length())
		if not line.editable:
			out["disabled"] = true
	elif control is TextEdit:
		var edit: TextEdit = control
		if edit.text.is_empty() and not edit.placeholder_text.is_empty():
			out["text"] = edit.placeholder_text
			out["placeholder"] = true
		else:
			out["text"] = edit.text
		if not edit.editable:
			out["disabled"] = true
	elif control is OptionButton:
		var option: OptionButton = control
		out["text"] = option.get_item_text(option.selected) if option.selected >= 0 else option.text
		out["value"] = option.selected
		out["disabled"] = option.disabled
		var options: Array = []
		for i: int in option.item_count:
			options.append({"index": i, "text": option.get_item_text(i), "selected": i == option.selected})
		out["options"] = options
	elif control is Button:
		var button: Button = control
		out["text"] = button.text
		out["disabled"] = button.disabled
		if button.toggle_mode:
			out["value"] = button.button_pressed
	elif control is LinkButton:
		var link: LinkButton = control
		out["text"] = link.text
		out["disabled"] = link.disabled
	elif control is BaseButton:
		var base: BaseButton = control
		out["disabled"] = base.disabled
		if base.toggle_mode:
			out["value"] = base.button_pressed
	elif control is SpinBox:
		var spin: SpinBox = control
		out["text"] = spin.get_line_edit().text
		out["value"] = spin.value
		if not spin.editable:
			out["disabled"] = true
	elif control is ProgressBar:
		var progress: ProgressBar = control
		out["value"] = progress.value
		if progress.show_percentage:
			var span: float = progress.max_value - progress.min_value
			var ratio: float = (progress.value - progress.min_value) / span if span != 0.0 else 0.0
			out["text"] = "%d%%" % roundi(ratio * 100.0)
	elif control is Range:
		var range_control: Range = control
		out["value"] = range_control.value
		if control is Slider:
			var slider: Slider = control
			if not slider.editable:
				out["disabled"] = true
	elif control is ItemList:
		var list: ItemList = control
		var items: Array = []
		var selected: Array = []
		for i: int in list.item_count:
			var item: Dictionary = {"index": i, "text": list.get_item_text(i), "local_rect": list.get_item_rect(i)}
			if list.is_item_disabled(i):
				item["disabled"] = true
			if list.is_selected(i):
				item["selected"] = true
				selected.append(i)
			items.append(item)
		out["items"] = items
		out["value"] = selected
	elif control is Tree:
		var tree_control: Tree = control
		var rows: Array = []
		var start: TreeItem = tree_control.get_root()
		if start != null:
			_tree_rows(tree_control, start, tree_control.hide_root, rows)
		out["items"] = rows
		var current: TreeItem = tree_control.get_selected()
		if current != null:
			out["value"] = current.get_text(0)
	elif control is TabBar:
		var bar: TabBar = control
		out["items"] = _tabs(bar, Transform2D.IDENTITY)
		out["value"] = bar.current_tab
	elif control is TabContainer:
		var tabs: TabContainer = control
		var inner: TabBar = tabs.get_tab_bar()
		var to_container: Transform2D = tabs.get_global_transform_with_canvas().affine_inverse() * inner.get_global_transform_with_canvas()
		out["items"] = _tabs(inner, to_container)
		out["value"] = tabs.current_tab
	if out.get("disabled") == false:
		out.erase("disabled")
	return out


static func _tabs(bar: TabBar, xform: Transform2D) -> Array:
	var items: Array = []
	for i: int in bar.tab_count:
		if bar.is_tab_hidden(i):
			continue
		var item: Dictionary = {"index": i, "text": bar.get_tab_title(i), "local_rect": xform * bar.get_tab_rect(i)}
		if bar.is_tab_disabled(i):
			item["disabled"] = true
		if i == bar.current_tab:
			item["selected"] = true
		items.append(item)
	return items


static func _tree_rows(tree_control: Tree, item: TreeItem, skip: bool, rows: Array) -> void:
	if rows.size() >= MAX_TREE_ITEMS:
		return
	if not skip and item.visible:
		var texts: PackedStringArray = PackedStringArray()
		for column: int in tree_control.columns:
			if not item.get_text(column).is_empty():
				texts.append(item.get_text(column))
		var row: Dictionary = {"index": rows.size(), "text": " ".join(texts), "local_rect": tree_control.get_item_area_rect(item, -1)}
		if item.is_selected(0):
			row["selected"] = true
		row["item"] = item
		rows.append(row)
	if item.collapsed and not skip:
		return
	for child: TreeItem in item.get_children():
		_tree_rows(tree_control, child, false, rows)


# --- the walk ------------------------------------------------------------------


## Every UI element under start, in tree order: Controls with text or that
## take input, PopupMenu windows and Label3D nodes. Each is a Dictionary with
## the node ("node"), its screen rectangle ("rect", Rect2), the part of it
## that can be seen ("visible_rect"), and the fields of find_ui_elements.
func collect(start: Node, with_covering: bool = true) -> Array:
	var out: Array = []
	var camera: Camera3D = root().get_camera_3d()
	_walk(start, out, camera, with_covering)
	return out


func _walk(node: Node, out: Array, camera: Camera3D, with_covering: bool) -> void:
	if node is Control:
		var control: Control = node
		var element: Variant = _control_element(control, with_covering)
		if element is Dictionary:
			out.append(element)
	elif node is PopupMenu:
		var menu: PopupMenu = node
		out.append(_menu_element(menu))
	elif node is Label3D:
		var label: Label3D = node
		out.append(_label3d_element(label, camera))
	if node == GameInput.root().get_node_or_null("GodotMcpMaxBridge"):
		return
	for child: Node in node.get_children(true):
		_walk(child, out, camera, with_covering)


func _control_element(control: Control, with_covering: bool) -> Variant:
	if _is_internal_part(control):
		return null
	var described: Dictionary = describe_control(control)
	var text: String = described["text"]
	var item_list: Array = described.get("items", [])
	var has_items: bool = not item_list.is_empty()
	if text.is_empty() and not has_items and not is_interactive(control) and control.tooltip_text.is_empty():
		return null
	var element: Dictionary = {
		"node": control,
		"path": str(control.get_path()),
		"type": control.get_class(),
		"kind": "control",
	}
	element.merge(described)
	var where: Dictionary = placement(control)
	var shown: bool = control.is_visible_in_tree()
	if where.has("offscreen"):
		element["rect"] = Rect2(control.get_global_position(), control.size)
		element["visible_rect"] = Rect2()
		element["visible"] = shown
		element["on_screen"] = false
		element["offscreen_reason"] = where["offscreen"]
	else:
		var xform: Transform2D = where["xform"]
		var rect: Rect2 = xform * Rect2(Vector2.ZERO, control.size)
		var clip: Rect2 = where["clip"]
		var visible_rect: Rect2 = clipped_rect(control, rect, clip) if shown and where["visible"] == true else Rect2()
		element["rect"] = rect
		element["visible_rect"] = visible_rect
		element["visible"] = shown and where["visible"] == true
		element["on_screen"] = visible_rect.has_area()
		if shown and visible_rect.size.x <= 0.0 and rect.intersects(root().get_visible_rect()):
			element["clipped"] = true
		if has_items:
			var items: Array = described["items"]
			for item: Dictionary in items:
				var local: Rect2 = item["local_rect"]
				var item_rect: Rect2 = xform * local
				item["rect"] = item_rect
				item["visible_rect"] = item_rect.intersection(visible_rect) if visible_rect.has_area() else Rect2()
		if with_covering and visible_rect.has_area():
			var hit: Object = covering(control, visible_rect.get_center())
			if hit != null:
				element["covered_by"] = _node_label(hit)
	if control.has_focus():
		element["focused"] = true
	if not control.tooltip_text.is_empty():
		element["tooltip"] = control.tooltip_text
	return element


func _menu_element(menu: PopupMenu) -> Dictionary:
	var items: Array = []
	for i: int in menu.item_count:
		if menu.is_item_separator(i):
			continue
		var item: Dictionary = {"index": i, "text": menu.get_item_text(i)}
		if menu.is_item_disabled(i):
			item["disabled"] = true
		items.append(item)
	var area: Rect2 = Rect2(Vector2(menu.position), Vector2(menu.size))
	var shown: bool = menu.visible and menu.is_embedded()
	return {
		"node": menu, "path": str(menu.get_path()), "type": menu.get_class(), "kind": "popup_menu", "text": "",
		"items": items, "rect": area, "visible_rect": area.intersection(root().get_visible_rect()) if shown else Rect2(),
		"visible": menu.visible, "on_screen": shown and area.intersects(root().get_visible_rect()),
	}


func _label3d_element(label: Label3D, camera: Camera3D) -> Dictionary:
	var element: Dictionary = {
		"node": label, "path": str(label.get_path()), "type": label.get_class(), "kind": "label3d",
		"text": label.text.to_upper() if label.uppercase else label.text,
		"visible": label.is_visible_in_tree(), "on_screen": false, "rect": Rect2(), "visible_rect": Rect2(),
	}
	if label.get_viewport() != root():
		element["offscreen_reason"] = "it is in the SubViewport %s" % str(label.get_viewport().get_path())
		return element
	if camera == null:
		element["offscreen_reason"] = "the viewport has no current Camera3D"
		return element
	var at: Vector3 = label.global_position
	if camera.is_position_behind(at):
		element["offscreen_reason"] = "it is behind the camera"
		return element
	var point: Vector2 = camera.unproject_position(at)
	var area: Rect2 = Rect2(point, Vector2.ZERO)
	element["rect"] = area
	element["screen_point"] = point
	var inside: bool = root().get_visible_rect().has_point(point)
	element["on_screen"] = inside and label.is_visible_in_tree()
	if inside:
		element["visible_rect"] = Rect2(point, Vector2.ZERO)
	element["distance"] = _r(camera.global_position.distance_to(at))
	return element


static func _node_label(object: Object) -> Dictionary:
	if object is Node:
		var node: Node = object
		var out: Dictionary = {"path": str(node.get_path()), "type": node.get_class()}
		if node is Control:
			var as_control: Control = node
			var text: String = describe_control(as_control)["text"]
			if not text.is_empty():
				out["text"] = text
		return out
	return {"type": object.get_class()}


## The JSON form of an element.
static func element_json(element: Dictionary) -> Dictionary:
	var out: Dictionary = {
		"path": element["path"],
		"type": element["type"],
		"text": element["text"],
		"rect": _rect_of(element, "rect"),
		"visible": element["visible"],
		"on_screen": element["on_screen"],
	}
	for key: String in ["covered_by", "disabled", "focused", "value", "tooltip", "placeholder", "clipped", "offscreen_reason", "distance", "options"]:
		if element.has(key):
			out[key] = VariantCodec.encode(element[key]) if key == "value" else element[key]
	if element["kind"] != "control":
		out["kind"] = element["kind"]
	var visible_rect: Rect2 = element.get("visible_rect", Rect2())
	if element["on_screen"] == true and visible_rect.has_area():
		var full: Rect2 = element["rect"]
		if not visible_rect.is_equal_approx(full):
			out["visible_rect"] = rect_array(visible_rect)
	if element.has("items"):
		var items: Array = []
		for item: Dictionary in element["items"]:
			var entry: Dictionary = {"index": item["index"], "text": item["text"]}
			if item.has("rect"):
				entry["rect"] = _rect_of(item, "rect")
				var item_visible: Rect2 = item.get("visible_rect", Rect2())
				entry["on_screen"] = item_visible.has_area()
			for key: String in ["selected", "disabled"]:
				if item.has(key):
					entry[key] = item[key]
			items.append(entry)
		out["items"] = items
	return out


# --- text matching -------------------------------------------------------------


## A matcher for text, exact and regex params: {"matcher": Callable(String)
## -> bool} or an error.
static func text_matcher(params: Dictionary, required: bool) -> Variant:
	var text: Variant = params.get("text")
	if text == null:
		if required:
			return Errors.invalid_params("text is required.")
		return {"matcher": Callable()}
	if not text is String or str(text).is_empty():
		return Errors.invalid_params("text must be a non-empty string.")
	var exact: Variant = Params.optional_bool(params, "exact", false)
	if exact is Errors.McpError:
		return exact
	var regex: Variant = Params.optional_bool(params, "regex", false)
	if regex is Errors.McpError:
		return regex
	if exact == true and regex == true:
		return Errors.invalid_params("Pass exact or regex, not both.")
	var wanted: String = text
	if regex == true:
		var compiled: RegEx = RegEx.new()
		if compiled.compile(wanted, false) != OK:
			return Errors.invalid_params("text is not a valid regular expression: %s." % wanted)
		return {"matcher": func(candidate: String) -> bool: return compiled.search(candidate) != null}
	if exact == true:
		var stripped: String = wanted.strip_edges()
		return {"matcher": func(candidate: String) -> bool: return candidate.strip_edges() == stripped}
	var lowered: String = wanted.to_lower()
	return {"matcher": func(candidate: String) -> bool: return candidate.to_lower().contains(lowered)}


## The on-screen texts as [{"path", "text"}] (items as "path#index").
static func visible_texts(elements: Array, limit: int = MAX_VISIBLE_TEXTS) -> Array:
	var out: Array = []
	for element: Dictionary in elements:
		if element["on_screen"] != true:
			continue
		if not str(element["text"]).is_empty():
			out.append({"path": element["path"], "text": element["text"]})
		if element.has("items"):
			for item: Dictionary in element["items"]:
				if str(item["text"]).is_empty():
					continue
				var item_area: Rect2 = item.get("visible_rect", Rect2(0, 0, 1, 1))
				if not item_area.has_area():
					continue
				out.append({"path": element["path"], "item": item["index"], "text": item["text"]})
		if out.size() >= limit:
			break
	return out.slice(0, limit)


func _start_node(params: Dictionary) -> Variant:
	var root_param: Variant = Params.optional_string(params, "root", "")
	if root_param is Errors.McpError:
		return root_param
	if str(root_param).strip_edges().is_empty():
		return root()
	return _commands.call("resolve_node", str(root_param), "root")


# --- find_ui_elements ------------------------------------------------------------


## Returns {"elements", "total", "truncated", "viewport_size"}.
func find_ui_elements(params: Dictionary) -> Variant:
	var start: Variant = _start_node(params)
	if start is Errors.McpError:
		return start
	var matcher_info: Variant = text_matcher(params, false)
	if matcher_info is Errors.McpError:
		return matcher_info
	var type: Variant = Params.optional_string(params, "type", "")
	if type is Errors.McpError:
		return type
	var visible_only: Variant = Params.optional_bool(params, "visible_only", true)
	if visible_only is Errors.McpError:
		return visible_only
	var interactive_only: Variant = Params.optional_bool(params, "interactive_only", false)
	if interactive_only is Errors.McpError:
		return interactive_only
	var limit: Variant = Params.optional_int(params, "limit", DEFAULT_LIMIT, 1, MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var type_name: String = str(type).strip_edges()
	if not type_name.is_empty() and not ClassDB.class_exists(type_name) and not _is_global_class(type_name):
		return Errors.invalid_params("type: %s is not an engine class or a script class_name." % type_name, "Use a class such as Button, Label or LineEdit.")
	var matcher_spec: Dictionary = matcher_info
	var matcher: Callable = matcher_spec["matcher"]
	var start_node: Node = start
	var elements: Array = collect(start_node)
	var out: Array = []
	var total: int = 0
	for element: Dictionary in elements:
		if visible_only == true and element["visible"] != true:
			continue
		var node: Node = element["node"]
		if not type_name.is_empty() and not _is_of_type(node, type_name):
			continue
		if interactive_only == true and not (node is Control and is_interactive(node as Control)):
			continue
		if matcher.is_valid() and not _element_matches(element, matcher):
			continue
		total += 1
		if out.size() < Params.whole(limit):
			out.append(element_json(element))
	return {
		"elements": out,
		"total": total,
		"truncated": total > out.size(),
		"viewport_size": _point_array(GameInput.viewport_size()),
	}


static func _element_matches(element: Dictionary, matcher: Callable) -> bool:
	if matcher.call(str(element["text"])):
		return true
	if element.has("items"):
		for item: Dictionary in element["items"]:
			if matcher.call(str(item["text"])):
				return true
	return false


func _is_of_type(node: Node, type_name: String) -> bool:
	return _commands.call("is_of_type", node, type_name)


static func _is_global_class(name: String) -> bool:
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) == name:
			return true
	return false


# --- click_button_by_text --------------------------------------------------------


## The clickable matches for click_button_by_text: [{"element", "item"?,
## "text", "rect", "visible_rect"}].
func _click_candidates(elements: Array, matcher: Callable, type_name: String) -> Array:
	var out: Array = []
	var tabs: bool = CLICK_TABS.has(type_name)
	var rows: bool = CLICK_ITEMS.has(type_name)
	for element: Dictionary in elements:
		if element["visible"] != true:
			continue
		var node: Object = element["node"]
		if tabs:
			if (node is TabBar or node is TabContainer) and element.has("items"):
				for item: Dictionary in element["items"]:
					if matcher.call(str(item["text"])):
						out.append({"element": element, "item": item, "text": item["text"]})
			continue
		if rows:
			if node is ItemList and element.has("items"):
				for item: Dictionary in element["items"]:
					if matcher.call(str(item["text"])):
						out.append({"element": element, "item": item, "text": item["text"]})
			continue
		if not node is Control:
			continue
		var control: Control = node
		if type_name.is_empty():
			if not control is BaseButton:
				continue
		elif not _is_of_type(control, type_name):
			continue
		if matcher.call(str(element["text"])):
			out.append({"element": element, "text": element["text"]})
	return out


static func _candidate_json(candidate: Dictionary, index: int) -> Dictionary:
	var element: Dictionary = candidate["element"]
	var out: Dictionary = {"index": index, "path": element["path"], "type": element["type"], "text": candidate["text"]}
	if candidate.has("item"):
		var item: Dictionary = candidate["item"]
		out["item"] = item["index"]
		if item.has("rect"):
			out["rect"] = _rect_of(item, "rect")
	else:
		out["rect"] = _rect_of(element, "rect")
	for key: String in ["disabled", "covered_by", "on_screen"]:
		if element.has(key):
			out[key] = element[key]
	return out


## Returns {"clicked": {"path", "text", "position", "type", "item"?},
## "pressed_emitted", "target"?, "frame", "waited_ms"}.
func click_button_by_text(params: Dictionary) -> Variant:
	var matcher_info: Variant = text_matcher(params, true)
	if matcher_info is Errors.McpError:
		return matcher_info
	var type: Variant = Params.optional_string(params, "type", "")
	if type is Errors.McpError:
		return type
	var index: Variant = params.get("index")
	if index != null and (not (index is int or index is float) or Params.num(index) < 0):
		return Errors.invalid_params("index must be a number of 0 or more (which of several matches).")
	var wait_ms: Variant = Params.optional_int(params, "wait_ms", 0, 0, MAX_WAIT_MS)
	if wait_ms is Errors.McpError:
		return wait_ms
	var type_name: String = str(type).strip_edges()
	if not type_name.is_empty() and not CLICK_TABS.has(type_name) and not CLICK_ITEMS.has(type_name) and not ClassDB.class_exists(type_name) and not _is_global_class(type_name):
		return Errors.invalid_params("type: %s is not a class, \"tab\" or \"item\"." % type_name, "Leave type out for buttons, or use a class such as CheckBox, \"tab\" (tabs of a TabBar or TabContainer) or \"item\" (rows of an ItemList).")
	var matcher_spec: Dictionary = matcher_info
	var matcher: Callable = matcher_spec["matcher"]
	var started: int = Time.get_ticks_msec()
	var candidates: Array = []
	var elements: Array = []
	while true:
		elements = collect(root())
		candidates = _click_candidates(elements, matcher, type_name)
		if not candidates.is_empty() or Time.get_ticks_msec() - started >= Params.whole(wait_ms):
			break
		await tree().process_frame
	var waited: int = Time.get_ticks_msec() - started
	var wanted: String = str(params["text"])
	if candidates.is_empty():
		var shown: Array = visible_texts(elements)
		var listed: PackedStringArray = PackedStringArray()
		for entry: Dictionary in shown.slice(0, 15):
			listed.append(JSON.stringify(entry["text"]))
		return Errors.not_found(
			"No visible %s shows the text %s." % [_type_label(type_name), JSON.stringify(wanted)],
			"Texts on screen: %s." % ", ".join(listed) if not listed.is_empty() else "Nothing with text is on screen.",
			{"text": wanted, "visible_texts": shown, "waited_ms": waited}
		)
	var chosen: Dictionary = {}
	if index == null:
		if candidates.size() > 1:
			var listed_matches: Array = []
			for i: int in candidates.size():
				var listed_candidate: Dictionary = candidates[i]
				listed_matches.append(_candidate_json(listed_candidate, i))
			return Errors.invalid_params(
				"%d %ss show the text %s." % [candidates.size(), _type_label(type_name), JSON.stringify(wanted)],
				"Pass index (0 to %d) to pick one, or exact: true." % (candidates.size() - 1),
				{"matches": listed_matches}
			)
		chosen = candidates[0]
	else:
		var wanted_index: int = Params.whole(index)
		if wanted_index >= candidates.size():
			return Errors.invalid_params("index %d is out of range: %d match%s." % [wanted_index, candidates.size(), "" if candidates.size() == 1 else "es"])
		chosen = candidates[wanted_index]
	var element: Dictionary = chosen["element"]
	var chosen_item: Dictionary = chosen.get("item", {})
	var described: Dictionary = _candidate_json(chosen, 0)
	described.erase("index")
	if element.get("disabled") == true or chosen_item.get("disabled") == true:
		return Errors.invalid_params("%s (%s) is disabled, so a click would do nothing." % [element["path"], JSON.stringify(chosen["text"])], "Wait until it is enabled (wait_ms), or check why it is disabled.", {"match": described})
	var visible_rect: Rect2 = element["visible_rect"]
	if chosen.has("item"):
		visible_rect = chosen_item.get("visible_rect", Rect2())
	if not visible_rect.has_area():
		var reason: String = str(element.get("offscreen_reason", "it is outside the viewport or clipped by its container"))
		return Errors.invalid_params("%s (%s) is not on screen: %s." % [element["path"], JSON.stringify(chosen["text"]), reason], "Scroll it into view first.", {"match": described, "viewport_size": _point_array(GameInput.viewport_size())})
	var point: Vector2 = visible_rect.get_center()
	var control: Control = element["node"]
	var hit: Object = covering(control, point)
	if hit != null:
		var cover: Dictionary = _node_label(hit)
		return Errors.invalid_params(
			"%s (%s) is covered by %s at its centre, so a click would land there." % [element["path"], JSON.stringify(chosen["text"]), cover.get("path", cover.get("type"))],
			"Close or hide what covers it first.",
			{"match": described, "covered_by": cover}
		)
	var emitted: Array[int] = [0]
	var sink: Callable = Callable()
	var signal_name: StringName = &""
	if control is BaseButton and not chosen.has("item"):
		signal_name = &"pressed"
		sink = func() -> void: emitted[0] += 1
	elif control is TabBar or control is TabContainer:
		signal_name = &"tab_clicked"
		sink = func(_tab: int) -> void: emitted[0] += 1
	elif control is ItemList:
		signal_name = &"item_clicked"
		sink = func(_i: int, _at: Vector2, _button: int) -> void: emitted[0] += 1
	if sink.is_valid():
		control.connect(signal_name, sink)
	var parsed_click: Variant = GameInput.parse_click({"position": [point.x, point.y]})
	if parsed_click is Errors.McpError:
		return parsed_click
	var plan: Dictionary = parsed_click
	var op: GameInput.Op = GameInput.Op.new()
	var clicked: Variant = await _input.run_click(plan, op)
	if sink.is_valid() and is_instance_valid(control) and control.is_connected(signal_name, sink):
		control.disconnect(signal_name, sink)
	if clicked is Errors.McpError:
		return clicked
	var click: Dictionary = clicked
	var out: Dictionary = {
		"clicked": {"path": element["path"], "type": element["type"], "text": chosen["text"], "position": _point_array(point)},
		"pressed_emitted": emitted[0] > 0,
		"frame": click.get("frame"),
		"events_sent": click.get("events_sent"),
		"waited_ms": waited,
	}
	if chosen.has("item"):
		var clicked_info: Dictionary = out["clicked"]
		clicked_info["item"] = chosen_item["index"]
	if click.has("target"):
		out["target"] = click["target"]
	return out


static func _type_label(type_name: String) -> String:
	if type_name.is_empty():
		return "button"
	if CLICK_TABS.has(type_name):
		return "tab"
	if CLICK_ITEMS.has(type_name):
		return "item"
	return type_name


# --- assert_screen_text -----------------------------------------------------------


## The texts assert_screen_text searches: [{"path", "text", "rect", "kind",
## "item"?, "covered_by"?}] of what is on screen.
func screen_texts(region: Variant) -> Array:
	var out: Array = []
	for element: Dictionary in collect(root()):
		if element["on_screen"] != true:
			continue
		var base: Dictionary = {"path": element["path"], "type": element["type"]}
		if element.has("covered_by"):
			base["covered_by"] = element["covered_by"]
		var text: String = element["text"]
		var rect: Rect2 = element["visible_rect"] if element["kind"] != "label3d" else element["rect"]
		if not text.is_empty() and _in_region(rect, region):
			var entry: Dictionary = base.duplicate()
			entry["text"] = text
			entry["rect"] = rect_array(rect)
			if element.get("placeholder") == true:
				entry["placeholder"] = true
			if element["kind"] == "label3d":
				entry["kind"] = "label3d"
			out.append(entry)
		if element.has("items"):
			for item: Dictionary in element["items"]:
				var item_rect: Rect2 = item.get("visible_rect", element["visible_rect"])
				if str(item["text"]).is_empty() or (item.has("visible_rect") and not item_rect.has_area()):
					continue
				if not _in_region(item_rect, region):
					continue
				var item_entry: Dictionary = base.duplicate()
				item_entry["text"] = item["text"]
				item_entry["item"] = item["index"]
				item_entry["rect"] = rect_array(item_rect)
				out.append(item_entry)
	return out


static func _in_region(rect: Rect2, region: Variant) -> bool:
	if not region is Rect2:
		return true
	var area: Rect2 = region
	if rect.size == Vector2.ZERO:
		return area.has_point(rect.position)
	return area.intersects(rect)


## Returns {"passed", "matches", "visible_texts"? (when it fails),
## "waited_ms", "searched", "not_searched"}.
func assert_screen_text(params: Dictionary) -> Variant:
	var matcher_info: Variant = text_matcher(params, true)
	if matcher_info is Errors.McpError:
		return matcher_info
	var absent: Variant = Params.optional_bool(params, "absent", false)
	if absent is Errors.McpError:
		return absent
	var wait_ms: Variant = Params.optional_int(params, "wait_ms", 0, 0, MAX_WAIT_MS)
	if wait_ms is Errors.McpError:
		return wait_ms
	var region: Variant = null
	if params.get("region") != null:
		var raw: Variant = params["region"]
		var parts: Array = raw if raw is Array else []
		if parts.size() != 4:
			return Errors.invalid_params("region must be [x, y, width, height] in viewport coordinates.")
		for part: Variant in parts:
			if not (part is float or part is int):
				return Errors.invalid_params("region must be [x, y, width, height] in viewport coordinates.")
		region = Rect2(Params.num(parts[0]), Params.num(parts[1]), Params.num(parts[2]), Params.num(parts[3]))
	var matcher_spec: Dictionary = matcher_info
	var matcher: Callable = matcher_spec["matcher"]
	var started: int = Time.get_ticks_msec()
	var matches: Array = []
	var texts: Array = []
	var passed: bool = false
	while true:
		texts = screen_texts(region)
		matches = []
		for entry: Dictionary in texts:
			if matcher.call(str(entry["text"])):
				matches.append(entry)
		passed = matches.is_empty() if absent == true else not matches.is_empty()
		if passed or Time.get_ticks_msec() - started >= Params.whole(wait_ms):
			break
		await tree().process_frame
	var out: Dictionary = {
		"passed": passed,
		"text": params["text"],
		"matches": matches,
		"waited_ms": Time.get_ticks_msec() - started,
		"searched": Array(SEARCHED_KINDS),
		"not_searched": NOT_SEARCHED,
	}
	if absent == true:
		out["absent"] = true
	if region is Rect2:
		var region_rect: Rect2 = region
		out["region"] = rect_array(region_rect)
	if not passed:
		var listed: Array = []
		for entry: Dictionary in texts.slice(0, MAX_VISIBLE_TEXTS):
			var item: Dictionary = {"path": entry["path"], "text": entry["text"]}
			if entry.has("item"):
				item["item"] = entry["item"]
			listed.append(item)
		out["visible_texts"] = listed
		if absent == true:
			out["message"] = "%s is shown, but should not be (%d match%s)." % [JSON.stringify(params["text"]), matches.size(), "" if matches.size() == 1 else "es"]
		else:
			out["message"] = "%s is not shown on screen." % JSON.stringify(params["text"])
	return out
