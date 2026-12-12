extends Node
## Shows the post-processing effects under this node when the game runs.
##
## Each screen effect is a CanvasLayer holding a full-screen ColorRect with a
## shader that reads the screen. The layers are saved hidden, because a
## CanvasLayer also draws in the editor's 2D view and would cover it; this
## script shows them when the scene starts. Effects draw in the order of
## their layer numbers, each over what the layers below left on the screen.
## To turn an effect off, hide its ColorRect (named Effect); to change it,
## edit its material's shader parameters.
##
## Written by the add_post_process tool of godot-mcp-max; it is part of your
## project now, change it as you like.


func _ready() -> void:
	for child: Node in get_children():
		if child is CanvasLayer:
			var layer: CanvasLayer = child
			layer.visible = true
