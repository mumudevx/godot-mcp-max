extends Control
## Every kind of text-bearing control, for the UI walk: counts the presses
## of every button and the clicks on tabs and list rows.

var presses: Dictionary = {}
var tab_clicks: int = 0
var item_clicks: int = 0


func _ready() -> void:
	$Difficulty.add_item("Easy")
	$Difficulty.add_item("Hard")
	$Difficulty.select(0)
	$Items.add_item("Sword")
	$Items.add_item("Shield")
	$Items.add_item("Potion")
	var tree_root: TreeItem = $TreeView.create_item()
	tree_root.set_text(0, "Inventory")
	var child: TreeItem = $TreeView.create_item(tree_root)
	child.set_text(0, "Gold Coins")
	$Tabs.add_tab("Stats")
	$Tabs.add_tab("Map")
	$Tabs.tab_clicked.connect(func(_tab: int) -> void: tab_clicks += 1)
	$Items.item_clicked.connect(func(_i: int, _at: Vector2, _button: int) -> void: item_clicks += 1)
	for node: Node in find_children("*", "BaseButton", true, false):
		var button: BaseButton = node
		button.pressed.connect(_count.bind(button))
	var inner: BaseButton = $ViewportBox/Viewport/InnerButton
	inner.pressed.connect(_count.bind(inner))


func _count(button: BaseButton) -> void:
	presses[str(button.name)] = int(presses.get(str(button.name), 0)) + 1
