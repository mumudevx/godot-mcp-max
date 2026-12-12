# UI

Themes, per-control theme overrides, control layout and an on-screen joystick. All tools are in the `ui` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`create_theme`](#create_theme) | stable | A theme file, optionally from a preset, assigned to a control or the project. |
| [`set_theme_color`](#the-four-setters) | stable | Colours on a theme file or as a control's override. |
| [`set_theme_constant`](#the-four-setters) | stable | Constants (separations, margins, outline size). |
| [`set_theme_font_size`](#the-four-setters) | stable | Font sizes. |
| [`set_theme_stylebox`](#the-four-setters) | stable | Styleboxes in four forms, saved ones and copies, several states at once. |
| [`get_theme_info`](#get_theme_info) | stable | What a theme defines, or what a control uses and where it comes from. |
| [`setup_control`](#setup_control) | stable | Layout, size flags, focus, theme, overrides and container settings in one step. |
| [`add_virtual_joystick`](#add_virtual_joystick) | stable | A touch joystick that presses input actions. |

Examples are real results from a headless Godot 4.7.2 editor with the UI fixture (`test/fixtures/ui/`, copied to `res://ui/`): `theme.tres` (Button `font_color` red and `font_size` 18, a type variation `HeaderLabel` based on `Label` with `font_size` 28, a `Panel` stylebox) and `hud.tscn` (a full-rect `Control` `Hud` with a `Panel` that has the theme and holds a `VBoxContainer` `Menu` with `Title` (`HeaderLabel`), `Start` and `Quit`; a `Control` `Box` at 500, 100 sized 400 x 300 with a 40 x 20 `Child`; a `MarginContainer`, a `GridContainer`, a `Label` `Plain` and a `Node2D` `World`). The fixture project's viewport is 1280 x 720.

## Theme files and overrides

- **Two places for a value.** A theme file (`theme`) is a resource that controls use through their `theme` property, their ancestors' or the project theme (`gui/theme/custom`). An override (`path`) is a `theme_override_*` property of one control, saved in its scene.
- **Theme file edits** follow the [file-resource rules](Resource.md): the editor's loaded copy, which every open scene shares, is changed and the file saved in the same call; open scenes show the change without reopening (`used_by_open_scenes` names them). The edit is one step in the editor's global undo history; undo and redo save the file again. A new file from `create_theme` is written without undo.
- **Overrides** are one step in the scene's history and saved with the scene.
- **Names are checked.** A name the type does not have in the default theme (`Button` has no colour `text_color`) is refused with the type's names. Type variations (declared with `base_type`, or already in the file) and `allow_new: true` accept new names. A class that is not a Control is refused.
- **A call that fails changes nothing**, also when one of several items is wrong.
- **Where a control's value comes from**, in Godot's lookup order: its own override, then the first ancestor (itself included) with a theme that defines the item for one of the control's types (variation, class, parent classes), then the project theme, then the default theme. [`get_theme_info`](#get_theme_info) with `path` reports this as `source`.
- **The project theme** is read from the file `gui/theme/custom` names. The game uses a changed project theme at once; the editor applies it after a restart.

## Stylebox forms

`set_theme_stylebox`, `create_theme` (`styleboxes`) and `setup_control` (`overrides.styleboxes`) take a stylebox in one of these forms. A setting the form does not have is refused with the form's settings in the hint.

| Form | Settings |
|---|---|
| `{"type": "flat", ...}` (`StyleBoxFlat`) | `bg_color`, `border_width` (a number, or `{left, top, right, bottom}`), `border_color`, `border_blend`, `corner_radius` (a number, `[top_left, top_right, bottom_right, bottom_left]` or `{top_left, ...}`), `corner_detail`, `content_margin` (a number or sides), `expand_margin`, `shadow_color`, `shadow_size`, `shadow_offset`, `anti_aliasing`, `skew`, `draw_center` |
| `{"type": "texture", ...}` (`StyleBoxTexture`) | `texture` (a res:// image, must exist), `texture_margin`, `region` (`[x, y, w, h]`), `axis_stretch` (`{horizontal?, vertical?}`: `stretch`, `tile` or `tile_fit`), `modulate`, `draw_center`, `content_margin`, `expand_margin` |
| `{"type": "line", ...}` (`StyleBoxLine`) | `color`, `thickness`, `vertical`, `grow_begin`, `grow_end`, `content_margin` |
| `{"type": "empty", ...}` (`StyleBoxEmpty`) | `content_margin` |
| `"res://box.tres"` | A saved `StyleBox` file, used as it is (shared, not copied). |
| `{"copy_from": {"type"?, "name"}, ...changes}` | A copy of another stylebox with changes. On a theme file it copies the file's stylebox (also one set earlier in the same call), else the default theme's; for an override it copies what the control uses now. `type` defaults to the type being set. Leave the form's `type` out. |

Colours take `"#rrggbb"`, `"#rrggbbaa"`, a name (`"white"`), `[r, g, b, a?]` (0 to 1) or `{r, g, b, a?}`. `states` sets several names of one type at once (`{"normal": ..., "hover": ..., "pressed": ..., "disabled": ..., "focus": ...}`; `null` removes one). Each change in the result lists the stylebox's class and its properties.

## Theme presets

`create_theme` with `preset` fills the theme before the given items (which win). Both presets use the same shapes; only the palette differs.

| Palette entry | `dark` | `light` |
|---|---|---|
| background | `#1e2127` | `#f5f6f8` |
| surface | `#2b303b` | `#ffffff` |
| raised | `#353b48` | `#eef1f5` |
| accent | `#4c8bf5` | `#2563eb` |
| text | `#e6e6e6` | `#1f2328` |
| muted | `#6b7079` | `#8c959f` |
| border | `#3b4252` | `#d0d7de` |
| field | `#15171c` | `#ffffff` |
| on_accent | `#ffffff` | `#ffffff` |

Every stylebox is a `StyleBoxFlat` with anti-aliasing:

| Type | Item | Value |
|---|---|---|
| `Button` | styleboxes `normal` | bg surface, border 1 px border, radius 6, content margin 12 x 6 |
| `Button` | `hover` | bg raised, border 1 px accent, radius 6, margin 12 x 6 |
| `Button` | `pressed` | bg accent, border 1 px accent, radius 6, margin 12 x 6 |
| `Button` | `disabled` | bg background, border 1 px border, radius 6, margin 12 x 6 |
| `Button` | `focus` | no fill (`draw_center` false), border 2 px accent, radius 6, margin 12 x 6 |
| `Button` | colours | `font_color`, `font_hover_color`, `font_focus_color` text; `font_pressed_color` on_accent; `font_disabled_color` muted |
| `Panel`, `PanelContainer` | `panel` | bg background, border 1 px border, radius 8, content margin 12 |
| `LineEdit` | `normal` | bg field, border 1 px border, radius 4, margin 8 x 6 |
| `LineEdit` | `focus` | bg field, border 2 px accent, radius 4, margin 8 x 6 |
| `LineEdit` | `read_only` | bg background, border 1 px border, radius 4, margin 8 x 6 |
| `LineEdit` | colours | `font_color` text, `font_placeholder_color` muted, `caret_color` accent, `selection_color` accent at alpha 0.35 |
| `Label` | `font_color` | text |
| `BoxContainer`, `HBoxContainer`, `VBoxContainer` | `separation` | 8 |
| `GridContainer` | `h_separation`, `v_separation` | 8 |
| `MarginContainer` | `margin_left`, `margin_top`, `margin_right`, `margin_bottom` | 12 |

## create_theme

Writes a new theme to `path` (`.tres`). Inputs: `preset` (`dark` or `light`, see [Theme presets](#theme-presets)), `base_font` (a font file), `base_font_size`, `base_scale`, `variations` (`{"<new type>": "<base type>"}`), items per kind as `{"<Type>": {"<name>": value}}` in `colors`, `constants`, `font_sizes`, `fonts` (font files), `icons` (textures) and `styleboxes` (any [stylebox form](#stylebox-forms)), `allow_new`, `assign_to` (a Control in the scene: one scene step), `set_as_project_theme` (sets `gui/theme/custom` and saves the project settings; the result carries the old value and a note), and `overwrite` (an existing file is `already_exists` without it). Result: `path`, `uid`, `created`, `overwritten`, `types`, `items` (counts per kind), `assigned_to`, `project_theme` and the edit fields of `assign_to`.

```json
{"path": "res://ui/dark.tres", "preset": "dark", "base_font_size": 15, "variations": {"TitleLabel": "Label"}, "font_sizes": {"TitleLabel": {"font_size": 28}}, "assign_to": "Panel"}
```

```json
{
  "path": "res://ui/dark.tres", "uid": "uid://b0n2g5agygxs2", "created": true, "overwritten": false,
  "types": ["BoxContainer", "Button", "GridContainer", "HBoxContainer", "Label", "LineEdit", "MarginContainer", "Panel", "PanelContainer", "TitleLabel", "VBoxContainer"],
  "items": {"colors": 10, "constants": 9, "fonts": 0, "font_sizes": 1, "icons": 0, "styleboxes": 10},
  "assigned_to": "Panel", "scene": "res://ui/hud.tscn", "unsaved": true, "undo_action": "Set theme of Panel"
}
```

## The four setters

`set_theme_color`, `set_theme_constant` (whole numbers), `set_theme_font_size` (pixels, at least 1) and `set_theme_stylebox` share their inputs: `theme` (a theme file) or `path` (a Control: an override), `type` (for a theme file: a Control class or a type variation), `name`, `value`, or `items: [{type?, name, value?, remove?}]` (up to 200, one step), `remove: true` (takes the item out), `allow_new`, and `base_type` (a theme file: declare `type` a variation of this type). `set_theme_stylebox` also takes `states` (`{"normal": ..., "hover": ...}`). Result: `theme` or `path`, `changes: [{type, name, old_value, value, property?, unchanged?}]`, `saved` and `used_by_open_scenes` (theme files), `variations` (declared ones) and `undo_action`. Setting a value an item already has is `unchanged` and adds no step.

On a theme file:

```json
{"theme": "res://ui/theme.tres", "type": "Button", "name": "font_hover_color", "value": "#ffcc00"}
```

```json
{"theme": "res://ui/theme.tres", "changes": [{"type": "Button", "name": "font_hover_color", "old_value": null, "value": "Color(1, 0.8, 0, 1)"}], "saved": true, "undo_action": "Set Button font_hover_color on theme.tres", "used_by_open_scenes": ["res://ui/hud.tscn"]}
```

A new type variation:

```json
{"theme": "res://ui/theme.tres", "type": "SmallButton", "base_type": "Button", "name": "font_size", "value": 12}
```

```json
{"theme": "res://ui/theme.tres", "changes": [{"type": "SmallButton", "name": "font_size", "old_value": null, "value": 12}], "saved": true, "undo_action": "Set SmallButton font_size on theme.tres", "variations": [{"type": "SmallButton", "base_type": "Button"}], "...": "..."}
```

An override:

```json
{"path": "Panel/Menu", "name": "separation", "value": 12}
```

```json
{"path": "Panel/Menu", "changes": [{"type": "VBoxContainer", "name": "separation", "property": "theme_override_constants/separation", "old_value": null, "value": 12}], "scene": "res://ui/hud.tscn", "unsaved": true, "undo_action": "Set separation override on Menu"}
```

Styleboxes for two states, the second a copy of the first:

```json
{"theme": "res://ui/theme.tres", "type": "Button", "states": {
  "normal": {"type": "flat", "bg_color": "#2b303b", "corner_radius": 6, "content_margin": {"left": 12, "right": 12, "top": 6, "bottom": 6}},
  "hover": {"copy_from": {"name": "normal"}, "bg_color": "#353b48"}}}
```

```json
{"theme": "res://ui/theme.tres", "changes": [
  {"type": "Button", "name": "normal", "old_value": null, "value": {"class": "StyleBoxFlat", "bg_color": "Color(0.16862746, 0.1882353, 0.23137255, 1)", "corner_radius_top_left": 6, "content_margin_left": 12, "content_margin_top": 6, "...": "..."}},
  {"type": "Button", "name": "hover", "old_value": null, "value": {"class": "StyleBoxFlat", "bg_color": "Color(0.20784314, 0.23137255, 0.28235295, 1)", "corner_radius_top_left": 6, "content_margin_left": 12, "...": "..."}}],
 "saved": true, "undo_action": "Set 2 theme items on theme.tres", "...": "..."}
```

An unknown name:

```json
{"code": "invalid_params", "message": "Button has no color named text_color in the default theme.",
 "hint": "Its colors: font_color, font_disabled_color, font_focus_color, font_hover_color, font_hover_pressed_color, font_outline_color, font_pressed_color, icon_disabled_color, icon_focus_color, icon_hover_color, icon_hover_pressed_color, icon_normal_color, icon_pressed_color. Pass allow_new: true to add the name anyway (only scripts that read it will use it)."}
```

## get_theme_info

With `theme` (default: the project theme): `default_font`, `default_font_size`, `default_base_scale`, `types` (each with `base_type` for a variation and its items per kind; styleboxes with their class and properties; `defaults` with `include_default`), and `used_by` (open scenes' controls that have the theme, or `{project_setting}`). `type` limits it to one type.

```json
{"theme": "res://ui/theme.tres", "type": "HeaderLabel"}
```

```json
{"theme": "res://ui/theme.tres", "default_font": null, "default_font_size": null, "default_base_scale": null,
 "types": [{"type": "HeaderLabel", "base_type": "Label", "colors": {}, "constants": {}, "fonts": {}, "font_sizes": {"font_size": 28}, "icons": {}, "styleboxes": {}}], "used_by": [{"scene": "res://ui/hud.tscn", "path": "Panel"}]}
```

With `path` (a Control): its lookup `types`, `theme_owners` (ancestors with a theme), `project_theme`, and `items` with `source` (`override`, `theme <file> on <node>`, `project theme`, `default theme`); default-theme values only with `include_default`; `kind` limits it to one kind. After the `create_theme` example above, `Start` uses the dark theme on `Panel`:

```json
{"path": "Panel/Menu/Start", "class": "Button", "theme_type_variation": "", "types": ["Button", "BaseButton", "Control"],
 "theme_owners": [{"path": "Panel", "theme": "res://ui/dark.tres"}], "project_theme": null,
 "items": [
  {"kind": "colors", "name": "font_color", "value": "Color(0.9019608, 0.9019608, 0.9019608, 1)", "source": "theme res://ui/dark.tres on Panel"},
  {"kind": "font_sizes", "name": "font_size", "value": 15, "source": "theme res://ui/dark.tres on Panel"},
  {"kind": "styleboxes", "name": "disabled", "value": {"class": "StyleBoxFlat", "bg_color": "Color(0.11764706, 0.12941177, 0.15294118, 1)", "...": "..."}, "source": "theme res://ui/dark.tres on Panel"},
  "..."]}
```

## setup_control

Sets many things of one Control in one undo step:

| Input | Meaning |
|---|---|
| `preset`, `resize_mode`, `margin` | A layout preset as in [`set_anchor_preset`](Node.md#set_anchor_preset) (`top_left` ... `full_rect`; `minsize` default, `keep_width`, `keep_height`, `keep_size`; pixels from the parent's edges). The grow directions follow the preset, as in the editor's layout menu. |
| `anchors`, `offsets` | `{left?, top?, right?, bottom?}`. |
| `position`, `size` | `[x, y]`. |
| `min_size` | `custom_minimum_size`. |
| `size_flags` | `{horizontal?, vertical?, stretch_ratio?}` with flags `fill`, `expand`, `shrink_begin`, `shrink_center`, `shrink_end` (a name or a list). |
| `grow` | `{horizontal?, vertical?}`: `begin`, `end`, `both`. |
| `pivot` | `[x, y]` or `"center"`. |
| `focus` | `{mode?: none, click, all; neighbors?: {left?, top?, right?, bottom?}; next?; previous?}` with scene paths of Controls, stored as paths relative to the control. |
| `mouse_filter`, `tooltip` | `stop`, `pass`, `ignore`; the tooltip text. |
| `theme`, `theme_type_variation` | A theme file (or `null` to remove it) and a variation name. |
| `overrides` | `{"colors"?: {...}, "constants"?, "font_sizes"?, "fonts"?, "icons"?, "styleboxes"?}`; `null` removes one. |
| `container` | The control's own container settings by plain names: BoxContainer `separation`, `alignment` (`begin`, `center`, `end`); GridContainer `columns`, `h_separation`, `v_separation`; MarginContainer `margins` (a number or sides); FlowContainer `h_separation`, `v_separation`, `alignment`, `vertical`, `reverse_fill`; SplitContainer `separation`, `split_offset`, `vertical`; CenterContainer `use_top_left`; ScrollContainer `follow_focus`. A setting the container does not have is refused with its settings. |
| `properties` | Other properties (`{"text": "Start"}`); `theme_override_*` go in `overrides`. |

Under a Container parent the container places its children, so `preset`, `anchors`, `offsets`, `position` and `size` are skipped with a warning (the rest applies); `size_flags` outside a container are kept with a warning. Result: `changes: [{property, old_value, value}]`, `rect: {position, size, global_position}` after layout, `anchors`, `offsets`, `warnings`, `focus` (resolved scene paths, with `focus`) and the edit fields. A bad setting fails the whole call and puts back what earlier settings of the call changed.

```json
{"path": "Plain", "preset": "top_right", "margin": 16, "resize_mode": "keep_size", "tooltip": "Score", "overrides": {"font_sizes": {"font_size": 24}}}
```

```json
{"path": "Plain", "class": "Label",
 "changes": [{"property": "layout_mode", "old_value": 0, "value": 1}, {"property": "anchors_preset", "old_value": 0, "value": 1}, {"property": "anchor_left", "old_value": 0, "value": 1}, "...",
             {"property": "offset_left", "old_value": 600, "value": -116}, {"property": "offset_top", "old_value": 20, "value": 16}, {"property": "offset_right", "old_value": 700, "value": -16}, {"property": "offset_bottom", "old_value": 43, "value": 50},
             {"property": "grow_horizontal", "old_value": 1, "value": 0}, {"property": "tooltip_text", "old_value": "", "value": "Score"}, {"property": "theme_override_font_sizes/font_size", "old_value": null, "value": 24}],
 "rect": {"position": "Vector2(1164, 16)", "size": "Vector2(100, 34)", "global_position": "Vector2(1164, 16)"},
 "anchors": {"left": 1, "top": 0, "right": 1, "bottom": 0}, "offsets": {"left": -116, "top": 16, "right": -16, "bottom": 50},
 "warnings": [], "scene": "res://ui/hud.tscn", "unsaved": true, "undo_action": "Set up Plain"}
```

(The larger font grew the label to 34 px; with `keep_size` its width stays 100.)

A child of a container:

```json
{"path": "Panel/Menu/Start", "preset": "center", "size_flags": {"horizontal": ["expand", "fill"]}, "focus": {"neighbors": {"bottom": "Panel/Menu/Quit"}}}
```

```json
{"path": "Panel/Menu/Start", "class": "Button",
 "changes": [{"property": "size_flags_horizontal", "old_value": 1, "value": 3}, {"property": "focus_neighbor_bottom", "old_value": "", "value": "../Quit"}],
 "rect": {"position": "Vector2(0, 34)", "size": "Vector2(200, 34)", "global_position": "Vector2(30, 64)"}, "...": "...",
 "warnings": ["Panel/Menu/Start is inside the VBoxContainer Panel/Menu, which sets the position and size of its children on every layout; preset was not applied. Use size_flags and min_size on the child, or the container's settings (container on the parent)."],
 "focus": {"mode": "all", "neighbors": {"left": null, "top": null, "right": null, "bottom": "Panel/Menu/Quit"}, "next": null, "previous": null},
 "scene": "res://ui/hud.tscn", "unsaved": true, "undo_action": "Set up Start"}
```

## add_virtual_joystick

Adds a joystick that presses input map actions with a strength, as a gamepad stick does, so `Input.get_vector()` and `Input.get_action_strength()` read it like any other input.

- **Two implementations.** `implementation: "auto"` (default) uses the engine's own `VirtualJoystick` node where it exists (Godot 4.7 and newer), else `script`; `implementation: "builtin"` before 4.7 is refused with `unsupported_version` (`data.needed`: `"4.7"`). The engine's node reacts to touches only; on a desktop the mouse moves it when `input_devices/pointing/emulate_touch_from_mouse` is on (the result warns when it is off). `script` adds a `Control` with a script written to `script_path` (default `res://ui/virtual_joystick.gd`; this project's own code, part of the user's project from then on) that takes touches and the mouse. An identical file there is reused; a different one needs `overwrite`. `visibility: "touchscreen_only"` picks the script (the engine's node has no such mode).
- **Inputs:** `parent` (default: the scene's first `CanvasLayer`, the root when it is a plain Control, else a new `CanvasLayer` `TouchControls`), `name`, `mode` (`fixed`, `dynamic`: the stick appears where a press starts in its area, `following`: the base also follows the finger), `actions` (`{left?, right?, up?, down?}`, default the `ui_*` actions; each must exist in the input map, else `not_found`), `preset` (corners and centres; default `bottom_left`) with `margin` (default 32), or `position`, `size` (diameter, default 160), `area_size` (the touch area, default the joystick's size), `deadzone` (fraction of the radius that presses nothing, default 0.2), `clamp_zone` (default 1), `visibility` (`always`, `touchscreen_only`, `when_touched`), `colors` (`{base?, tip?}`), `textures` (`{base?, tip?}`).
- **Strength.** The script joystick gives each direction the stick's offset from the centre divided by the radius, per axis (0 to 1): 40 px right on a radius of 80 is 0.5; offsets shorter than the dead zone give nothing. The engine's node measured the same way (10 px on a radius of 50: 0.2).
- **Where it is.** `center` is the stick's centre in the editor's layout, at the project viewport size. A preset anchors the joystick to the window edges, so in a game whose window has another shape (a headless game's window is 64 x 64, which `canvas_items` stretching with `expand` turns into a 1280 x 1280 view) read `global_position` and `size` with [`get_game_node_properties`](Runtime.md#get_game_node_properties) before dragging it with [`simulate_mouse_move`](Input.md#simulate_mouse_move).

Result: `path`, `class`, `implementation`, `mode`, `created_files`, `actions`, `rect`, `center`, `radius`, `warnings`, `script`, `canvas_layer` (when one was made) and the edit fields (one undo step; a written script file stays).

```json
{}
```

```json
{"path": "VirtualJoystick", "class": "VirtualJoystick", "implementation": "builtin", "mode": "fixed", "created_files": [],
 "actions": {"left": "ui_left", "right": "ui_right", "up": "ui_up", "down": "ui_down"},
 "rect": {"position": "Vector2(32, 528)", "size": "Vector2(160, 160)", "global_position": "Vector2(32, 528)"}, "center": "Vector2(112, 608)", "radius": 80,
 "warnings": ["The built-in VirtualJoystick reacts to touches. To try it with the mouse on a desktop, set input_devices/pointing/emulate_touch_from_mouse to true (set_project_setting), or add it with implementation script, which also takes the mouse."],
 "scene": "res://ui/hud.tscn", "unsaved": true, "undo_action": "Add virtual joystick VirtualJoystick"}
```

(The HUD's root is a plain Control, so it is the parent.)

```json
{"implementation": "script", "preset": "bottom_right", "mode": "dynamic", "area_size": [400, 400]}
```

```json
{"path": "VirtualJoystick2", "class": "Control", "implementation": "script", "mode": "dynamic", "created_files": ["res://ui/virtual_joystick.gd"], "...": "...",
 "rect": {"position": "Vector2(848, 288)", "size": "Vector2(400, 400)", "global_position": "Vector2(848, 288)"}, "center": "Vector2(1048, 488)", "radius": 80,
 "warnings": [], "script": "res://ui/virtual_joystick.gd", "scene": "res://ui/hud.tscn", "unsaved": true, "undo_action": "Add virtual joystick VirtualJoystick2"}
```

## Worked example

A themed HUD with a joystick that walks the character of the [TileMap example](TileMap.md#worked-example), with the tools only (the [M7a acceptance test](../../server/test/integration/m7a-acceptance.test.ts)):

1. `add_node {"parent": ".", "type": "CanvasLayer", "name": "HUD"}`, `add_node {"parent": "HUD", "type": "Panel", "name": "Panel"}`, then `setup_control {"path": "HUD/Panel", "preset": "top_left", "margin": 16, "size": [220, 110]}`.
2. `add_node {"parent": "HUD/Panel", "type": "VBoxContainer", "name": "Box"}` and `setup_control {"path": "HUD/Panel/Box", "preset": "full_rect", "margin": 12, "container": {"separation": 10}}`.
3. A label and a button in the box: `add_node {"parent": "HUD/Panel/Box", "type": "Label", "name": "Coins", "properties": {"text": "Coins: 0"}}` and `add_node {..., "type": "Button", "name": "Pause", "properties": {"text": "Pause"}}`.
4. `create_theme {"path": "res://m7a/hud_theme.tres", "preset": "dark", "base_font_size": 18, "colors": {"Label": {"font_color": "#ffd54f"}}, "assign_to": "HUD/Panel"}`; `get_theme_info {"path": "HUD/Panel/Box/Coins", "kind": "colors"}` shows `font_color` from `theme res://m7a/hud_theme.tres on HUD/Panel`.
5. `add_virtual_joystick {"parent": "HUD", "implementation": "script", "size": 160, "script_path": "res://m7a/virtual_joystick.gd"}`: bottom left, centre 112, 608 in the editor. Save.
6. Play the scene. `assert_screen_text {"text": "Coins: 0", "exact": true}` passes, matching `HUD/Panel/Box/Coins`. Read the joystick's place in the game with `get_game_node_properties {"path": "HUD/VirtualJoystick", "names": ["global_position", "size"]}`, then press on its centre with `simulate_mouse_click {"action": "press"}`, drag 70 px right with `simulate_mouse_move`: the character walks right while it is held and stops after the release; dragging left walks it back.

## Tests

`ui-theme` (UI fixture, headless) checks every setter on a theme file (one global step that saves the file; undo and redo save it again; open scenes and a fresh editor see it) and as an override of every kind (the edit cycle), every stylebox form, `copy_from` within one call and from the default theme, type variations, removal, unchanged values, every refusal, `get_theme_info` sources (override, theme on an ancestor, project theme, default theme), `create_theme` with a preset, all item kinds, variations, `assign_to`, `overwrite` and `set_as_project_theme` (the setting is reset afterwards). `ui-controls` checks all 16 presets against the expected rectangles in a 400 x 300 parent with undo back to the start, a many-settings edit cycle, container children (skipped layout with a warning, size flags, focus paths), container settings, refusals, both joystick implementations in the editor (the CanvasLayer that is made, file reuse and `overwrite`, unknown actions), and in a running game the script joystick dragged with the input tools (0.5 for half the radius, about 0.71 per axis on the diagonal, nothing in the dead zone, released at the end) and the engine's `VirtualJoystick` with touch emulation from the mouse. `m7a-acceptance` is the worked example. The windowed `m7a-pixels` test checks a themed button's normal and hover stylebox colours and that the joystick is drawn where the tool placed it.
