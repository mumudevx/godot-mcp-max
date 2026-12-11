@tool
extends RefCounted
## Test-support methods for the editor tools. Registered only when the editor
## runs with GODOT_MCP_MAX_TEST=1.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const ScreenshotCommands := preload("res://addons/godot_mcp_max/commands/screenshot_commands.gd")
const EditorReloadCommands := preload("res://addons/godot_mcp_max/commands/editor_reload_commands.gd")

const DIALOG_KINDS: PackedStringArray = ["accept", "confirm"]
const IMAGE_FORMATS: PackedStringArray = ["png", "jpg", "webp"]

## Dialogs opened by internal.open_dialog, by id, with what happened to them.
var _dialogs: Dictionary[int, Dictionary] = {}
var _next_dialog: int = 1


func register(router: CommandRouter) -> void:
	router.register("internal.screenshot_pipeline", screenshot_pipeline)
	router.register("internal.open_dialog", open_dialog)
	router.register("internal.dialog_state", dialog_state)
	router.register("internal.make_image", make_image)
	router.register("internal.restart_arguments", restart_arguments)
	router.register("internal.visible_dialogs", visible_dialogs)
	router.register("internal.image_pixels", image_pixels)


## Runs the get_editor_screenshot pipeline (scale, write, prune) on a
## generated width x height image. Returns the pipeline's result.
func screenshot_pipeline(params: Dictionary) -> Variant:
	var width: Variant = Params.optional_int(params, "width", 640, 1, 8192)
	if width is Errors.McpError:
		return width
	var height: Variant = Params.optional_int(params, "height", 360, 1, 8192)
	if height is Errors.McpError:
		return height
	var max_size: Variant = Params.optional_int(params, "max_size", ScreenshotCommands.DEFAULT_MAX_SIZE, 1, ScreenshotCommands.MAX_SIZE)
	if max_size is Errors.McpError:
		return max_size
	var save_path: Variant = ScreenshotCommands.save_path_param(params)
	if save_path is Errors.McpError:
		return save_path
	var w: int = width
	var h: int = height
	var limit: int = max_size
	var image: Image = Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.2, 0.4, 0.6, 1.0))
	image.fill_rect(Rect2i(0, 0, maxi(1, w >> 1), maxi(1, h >> 1)), Color.WHITE)
	return await ScreenshotCommands.finish(image, limit, str(save_path))


## Opens a dialog under the editor's base control, as editor code does.
## kind "accept" (AcceptDialog) or "confirm" (ConfirmationDialog). Returns
## {"id"}.
func open_dialog(params: Dictionary) -> Variant:
	var kind: Variant = Params.optional_enum(params, "kind", "confirm", DIALOG_KINDS)
	if kind is Errors.McpError:
		return kind
	var title: Variant = Params.optional_string(params, "title", "Test dialog")
	if title is Errors.McpError:
		return title
	var text: Variant = Params.optional_string(params, "text", "A dialog opened by a test.")
	if text is Errors.McpError:
		return text
	var dialog: AcceptDialog = ConfirmationDialog.new() if kind == "confirm" else AcceptDialog.new()
	dialog.title = str(title)
	dialog.dialog_text = str(text)
	var id: int = _next_dialog
	_next_dialog += 1
	var state: Dictionary = {"confirmed": false, "canceled": false}
	_dialogs[id] = state
	dialog.confirmed.connect(func() -> void: state["confirmed"] = true)
	dialog.canceled.connect(func() -> void: state["canceled"] = true)
	dialog.visibility_changed.connect(func() -> void:
		if not dialog.visible:
			dialog.queue_free())
	state["node"] = dialog
	EditorInterface.get_base_control().add_child(dialog)
	dialog.popup_centered()
	return {"id": id, "visible": dialog.visible}


## {"exists", "visible", "confirmed", "canceled"} of a dialog from
## internal.open_dialog.
func dialog_state(params: Dictionary) -> Variant:
	var id_param: Variant = Params.optional_int(params, "id", 0, 1, 1 << 30)
	if id_param is Errors.McpError:
		return id_param
	var id: int = id_param
	if not _dialogs.has(id):
		return Errors.not_found("No test dialog %d." % id)
	var state: Dictionary = _dialogs[id]
	var node: Variant = state.get("node")
	var exists: bool = is_instance_valid(node)
	var visible: bool = false
	if exists:
		var dialog: AcceptDialog = node
		visible = dialog.visible and not dialog.is_queued_for_deletion()
	return {"exists": exists, "visible": visible, "confirmed": state["confirmed"], "canceled": state["canceled"]}


## Every visible editor dialog: [{"class", "title", "text"}].
func visible_dialogs(_params: Dictionary) -> Variant:
	var out: Array = []
	for window: Window in EditorUi.visible_dialogs():
		out.append(EditorUi.dialog_info(window))
	return {"dialogs": out}


## Writes a test image: width x height filled with color, then each rect
## {"x", "y", "w", "h", "color"} filled. color values are [r, g, b, a] in 0
## to 255. format png, jpg or webp (lossless). path is a res:// path outside
## .godot, or in the screenshot folder. Returns {"path"}.
func make_image(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var path: Variant = ScreenshotCommands.diff_path(str(path_param).get_basename() + ".png")
	if path is Errors.McpError:
		return path
	var width: Variant = Params.optional_int(params, "width", 64, 1, 8192)
	if width is Errors.McpError:
		return width
	var height: Variant = Params.optional_int(params, "height", 64, 1, 8192)
	if height is Errors.McpError:
		return height
	var format: Variant = Params.optional_enum(params, "format", "png", IMAGE_FORMATS)
	if format is Errors.McpError:
		return format
	var w: int = width
	var h: int = height
	var image: Image = Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	image.fill(_color(params.get("color", [0, 0, 0, 255])))
	var rects: Variant = params.get("rects", [])
	if rects is Array:
		var list: Array = rects
		for item: Variant in list:
			if item is Dictionary:
				var rect: Dictionary = item
				var area: Rect2i = Rect2i(Params.whole(rect.get("x", 0)), Params.whole(rect.get("y", 0)), Params.whole(rect.get("w", 1)), Params.whole(rect.get("h", 1)))
				image.fill_rect(area, _color(rect.get("color", [255, 255, 255, 255])))
	var target: String = str(path).get_basename() + "." + str(format)
	DirAccess.make_dir_recursive_absolute(target.get_base_dir())
	var err: Error = OK
	match format:
		"jpg":
			err = image.save_jpg(target, 1.0)
		"webp":
			err = image.save_webp(target, false)
		_:
			err = image.save_png(target)
	if err != OK:
		return Errors.internal("Could not write %s: %s." % [target, error_string(err)])
	return {"path": target}


static func _color(value: Variant) -> Color:
	if value is Array:
		var parts: Array = value
		if parts.size() >= 3:
			var alpha: int = Params.whole(parts[3]) if parts.size() >= 4 else 255
			return Color8(Params.whole(parts[0]), Params.whole(parts[1]), Params.whole(parts[2]), alpha)
	return Color.BLACK


## Reads pixels of an image file (a res:// path, also inside .godot/), for
## tests that check what a screenshot shows. points are [x, y] fractions of
## the width and height; each gets its colour as [r, g, b] in 0 to 255.
## find {"color": [r, g, b], "tolerance"} returns the bounding box of the
## pixels within tolerance of that colour (per channel), in pixels and as
## fractions, and how many there are. Returns {"width", "height", "pixels",
## "found"?}.
func image_pixels(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var file: String = str(path_param)
	if file.begins_with("res://"):
		file = ProjectSettings.globalize_path(file)
	var image: Image = Image.load_from_file(file)
	if image == null or image.is_empty():
		return Errors.not_found("Could not read an image from %s." % path_param)
	image.convert(Image.FORMAT_RGBA8)
	var width: int = image.get_width()
	var height: int = image.get_height()
	var pixels: Array = []
	var points: Variant = params.get("points", [])
	if points is Array:
		var list: Array = points
		for item: Variant in list:
			if not item is Array:
				continue
			var pair: Array = item
			if pair.size() == 2:
				var x: int = clampi(int(Params.num(pair[0]) * width), 0, width - 1)
				var y: int = clampi(int(Params.num(pair[1]) * height), 0, height - 1)
				var c: Color = image.get_pixel(x, y)
				pixels.append([c.r8, c.g8, c.b8])
	var out: Dictionary = {"width": width, "height": height, "pixels": pixels}
	var find: Variant = params.get("find")
	if find is Dictionary:
		var spec: Dictionary = find
		var wanted: Color = _color(spec.get("color", [0, 0, 0]))
		var tolerance: int = Params.whole(spec.get("tolerance", 40))
		var min_x: int = width
		var min_y: int = height
		var max_x: int = -1
		var max_y: int = -1
		var count: int = 0
		for y: int in height:
			for x: int in width:
				var c: Color = image.get_pixel(x, y)
				if absi(c.r8 - wanted.r8) <= tolerance and absi(c.g8 - wanted.g8) <= tolerance and absi(c.b8 - wanted.b8) <= tolerance:
					count += 1
					min_x = mini(min_x, x)
					min_y = mini(min_y, y)
					max_x = maxi(max_x, x)
					max_y = maxi(max_y, y)
		var found: Dictionary = {"count": count}
		if count > 0:
			found["box"] = {"x": min_x, "y": min_y, "width": max_x - min_x + 1, "height": max_y - min_y + 1}
			found["fraction"] = {
				"x": float(min_x) / width, "y": float(min_y) / height,
				"width": float(max_x - min_x + 1) / width, "height": float(max_y - min_y + 1) / height,
			}
		out["found"] = found
	return out


## Runs EditorReloadCommands.restart_arguments() on given lists.
func restart_arguments(params: Dictionary) -> Variant:
	var own: Variant = Params.optional_string_array(params, "own", PackedStringArray())
	if own is Errors.McpError:
		return own
	var real: Variant = Params.optional_string_array(params, "real", PackedStringArray())
	if real is Errors.McpError:
		return real
	var headless: Variant = Params.optional_bool(params, "headless", false)
	if headless is Errors.McpError:
		return headless
	var own_list: PackedStringArray = own
	var real_list: PackedStringArray = real
	var is_headless: bool = headless == true
	return {"arguments": Array(EditorReloadCommands.restart_arguments(own_list, real_list, is_headless))}
