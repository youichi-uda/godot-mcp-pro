## run_smoke_test starts this in an empty project, to see whether the game would
## really get the empty user:// folder, before any script of the game runs.
extends SceneTree


func _init() -> void:
	print("[mcp user dir] ", OS.get_user_data_dir())
	quit()
