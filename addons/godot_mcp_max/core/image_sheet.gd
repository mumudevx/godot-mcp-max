@tool
extends RefCounted
## Builds the images the look-dev tools return: labelled contact sheets (a
## grid of equally sized cells), split before/after images, scaling to a
## longest side, and the PNG files they are written to.
##
## Everything here works on Image data on the CPU, so it runs in a headless
## editor too (capture_comparison with image paths, the generated test
## images). Labels use core/pixel_font.gd.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const PixelFont := preload("res://addons/godot_mcp_max/core/pixel_font.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")

## Space between cells of a sheet, in pixels.
const GAP: int = 4
const BACKGROUND: Color = Color(0.12, 0.12, 0.12, 1.0)
const LABEL_BACKGROUND: Color = Color(0.0, 0.0, 0.0, 0.62)
const LABEL_COLOR: Color = Color(1.0, 1.0, 1.0, 1.0)
const LABEL_PADDING: int = 3
## Folder of the images the look-dev tools write when no save_path is given.
const OUTPUT_DIR: String = "res://.godot/mcp_max/lookdev"
## Files kept in OUTPUT_DIR (the newest).
const KEEP_FILES: int = 60

static var _counter: int = 0


## Columns of a sheet of count cells: the most square grid.
static func columns_for(count: int) -> int:
	return maxi(1, ceili(sqrt(float(count))))


## The size of a sheet of count cells of cell size in columns.
static func sheet_size(count: int, cell: Vector2i, columns: int) -> Vector2i:
	var rows: int = ceili(float(count) / float(columns))
	var used_columns: int = mini(columns, count)
	return Vector2i(used_columns * cell.x + (used_columns - 1) * GAP, rows * cell.y + (rows - 1) * GAP)


## A sheet of the images (all resized to cell when they differ), each with
## its label drawn into its top-left corner. Returns the sheet (RGBA8).
static func sheet(images: Array[Image], labels: PackedStringArray, cell: Vector2i, columns: int) -> Image:
	var size: Vector2i = sheet_size(images.size(), cell, columns)
	var out: Image = Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBA8)
	out.fill(BACKGROUND)
	for i: int in images.size():
		var image: Image = rgba(images[i])
		if image.get_size() != cell:
			image.resize(cell.x, cell.y, Image.INTERPOLATE_BILINEAR)
		var at: Vector2i = Vector2i((i % columns) * (cell.x + GAP), floori(float(i) / float(columns)) * (cell.y + GAP))
		out.blit_rect(image, Rect2i(Vector2i.ZERO, cell), at)
		if i < labels.size() and not labels[i].is_empty():
			draw_label(out, at, labels[i], label_scale(cell))
	return out


## Label scale for a cell: 2 for cells 200 pixels high and more, else 1.
static func label_scale(cell: Vector2i) -> int:
	return 2 if mini(cell.x, cell.y) >= 200 else 1


## Draws a label on a dark box with its top-left corner at origin.
static func draw_label(image: Image, origin: Vector2i, text: String, scale: int) -> void:
	var box: Rect2i = Rect2i(
		origin,
		Vector2i(PixelFont.text_width(text, scale) + 2 * LABEL_PADDING, PixelFont.text_height(scale) + 2 * LABEL_PADDING)
	).intersection(Rect2i(Vector2i.ZERO, image.get_size()))
	if not box.has_area():
		return
	var shade: Image = Image.create_empty(box.size.x, box.size.y, false, Image.FORMAT_RGBA8)
	shade.fill(LABEL_BACKGROUND)
	image.blend_rect(shade, Rect2i(Vector2i.ZERO, box.size), box.position)
	PixelFont.draw_text(image, origin + Vector2i(LABEL_PADDING, LABEL_PADDING), text, LABEL_COLOR, scale)


## The left part of before and the right part of after, split at the
## middle with a white line, labelled. after is resized to before's size.
static func split(before: Image, after: Image, labels: PackedStringArray) -> Image:
	var left: Image = rgba(before)
	var right: Image = rgba(after)
	if right.get_size() != left.get_size():
		right.resize(left.get_width(), left.get_height(), Image.INTERPOLATE_BILINEAR)
	var out: Image = left.duplicate() as Image
	var middle: int = floori(left.get_width() * 0.5)
	out.blit_rect(right, Rect2i(middle, 0, left.get_width() - middle, left.get_height()), Vector2i(middle, 0))
	out.fill_rect(Rect2i(maxi(0, middle - 1), 0, mini(2, left.get_width()), left.get_height()), Color.WHITE)
	var scale: int = label_scale(left.get_size())
	if labels.size() > 0:
		draw_label(out, Vector2i.ZERO, labels[0], scale)
	if labels.size() > 1:
		var width: int = PixelFont.text_width(labels[1], scale) + 2 * LABEL_PADDING
		draw_label(out, Vector2i(maxi(middle + 2, left.get_width() - width), 0), labels[1], scale)
	return out


## image as RGBA8 (a converted copy when it has another format).
static func rgba(image: Image) -> Image:
	if image.get_format() == Image.FORMAT_RGBA8 and not image.is_compressed():
		return image
	var copy: Image = image.duplicate() as Image
	if copy.is_compressed():
		copy.decompress()
	copy.convert(Image.FORMAT_RGBA8)
	return copy


## image scaled down so its longest side is at most max_size (a copy; the
## image itself when it is small enough).
static func fit(image: Image, max_size: int) -> Image:
	var longest: int = maxi(image.get_width(), image.get_height())
	if longest <= max_size:
		return image
	var scale: float = float(max_size) / float(longest)
	var copy: Image = image.duplicate() as Image
	copy.resize(maxi(1, roundi(image.get_width() * scale)), maxi(1, roundi(image.get_height() * scale)), Image.INTERPOLATE_LANCZOS)
	return copy


## A new file path in OUTPUT_DIR: <prefix>_<unix ms>_<counter><suffix>.png.
static func output_path(prefix: String, suffix: String = "") -> String:
	_counter = (_counter + 1) % 1000
	return "%s/%s_%d_%03d%s.png" % [OUTPUT_DIR, prefix, int(Time.get_unix_time_from_system() * 1000.0), _counter, suffix]


## Writes image as a PNG at path (a res:// path). A file in the project
## (outside .godot/) is announced to the editor's file system. Returns
## {"path", "absolute_path", "width", "height"} or an error.
static func write_png(image: Image, path: String) -> Variant:
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	var err: Error = image.save_png(path)
	if err != OK:
		return Errors.internal("Could not write %s: %s." % [path, error_string(err)])
	if path.begins_with(OUTPUT_DIR + "/"):
		prune()
	elif not path.to_lower().begins_with("res://.godot/"):
		await EditorFiles.file_written(path)
	return {
		"path": path,
		"absolute_path": ProjectSettings.globalize_path(path),
		"width": image.get_width(),
		"height": image.get_height(),
	}


## Deletes all but the newest KEEP_FILES PNG files in OUTPUT_DIR (names
## carry the time after the first "_").
static func prune() -> void:
	var keyed: Array = []
	for name: String in DirAccess.get_files_at(OUTPUT_DIR):
		if name.get_extension().to_lower() == "png":
			var stamp: PackedStringArray = name.split("_")
			keyed.append([stamp[1] if stamp.size() > 1 else name, name])
	keyed.sort_custom(func(a: Array, b: Array) -> bool: return str(a[0]) < str(b[0]))
	for i: int in maxi(0, keyed.size() - KEEP_FILES):
		var name: String = keyed[i][1]
		DirAccess.remove_absolute(ProjectSettings.globalize_path(OUTPUT_DIR.path_join(name)))
