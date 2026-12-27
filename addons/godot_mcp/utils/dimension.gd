@tool
## Whether a node is part of a 2D or of a 3D scene.


## "2d", "3d", or "" when neither the node nor anything above it tells. A HUD in a
## 3D scene (CanvasLayer) is 2D.
static func of(node: Node) -> String:
	while node != null:
		if node is Node3D:
			return "3d"
		if node is CanvasItem or node is CanvasLayer:
			return "2d"
		node = node.get_parent()
	return ""
