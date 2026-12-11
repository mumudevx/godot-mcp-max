extends Node2D
## Main scene of the input fixture: connects the controls to the probe.


func _ready() -> void:
	for control: Control in [$UI/StartButton, $UI/NameEdit, $UI/Volume, $UI/HiddenButton, $UI/FarButton]:
		control.gui_input.connect(InputProbe.record_gui.bind(str(control.name)))
	for button: BaseButton in [$UI/StartButton, $UI/HiddenButton, $UI/FarButton]:
		button.pressed.connect(InputProbe.record_button.bind(str(button.name)))
