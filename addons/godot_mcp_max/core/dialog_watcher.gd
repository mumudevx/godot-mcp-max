@tool
extends Node
## Closes blocking editor dialogs while auto-dismiss is enabled.
##
## Every POLL_SECONDS the editor tree is searched for visible dialogs
## (AcceptDialog and its subclasses, see core/editor_ui.gd); each one is
## closed with the chosen action and recorded. Off by default; the state
## lives in this node, so it ends with the editor session (and with a plugin
## reload).

const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")

const POLL_SECONDS: float = 0.1
const MAX_RECORDS: int = 50
const ACTIONS: PackedStringArray = ["cancel", "accept"]

var enabled: bool = false
var action: String = "cancel"
var _records: Array[Dictionary] = []
var _timer: Timer = null


func _ready() -> void:
	_timer = Timer.new()
	_timer.wait_time = POLL_SECONDS
	_timer.timeout.connect(check)
	add_child(_timer)


func configure(p_enabled: bool, p_action: String) -> void:
	enabled = p_enabled
	action = p_action
	if _timer == null:
		return
	if enabled:
		_timer.start()
		check()
	else:
		_timer.stop()


## The dialogs closed so far, oldest first, at most MAX_RECORDS:
## {"time" (Unix ms), "title", "text", "class", "action"}.
func records() -> Array:
	return _records.duplicate(true)


## Closes every visible dialog now (when enabled). Returns how many.
func check() -> int:
	if not enabled:
		return 0
	var closed: int = 0
	for window: Window in EditorUi.visible_dialogs():
		if not window is AcceptDialog:
			continue
		var dialog: AcceptDialog = window
		var info: Dictionary = EditorUi.dialog_info(dialog)
		EditorUi.dismiss_dialog(dialog, action)
		_records.append({
			"time": int(Time.get_unix_time_from_system() * 1000.0),
			"title": info["title"],
			"text": info["text"],
			"class": info["class"],
			"action": action,
		})
		closed += 1
	while _records.size() > MAX_RECORDS:
		_records.pop_front()
	return closed
