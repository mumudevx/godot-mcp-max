@tool
extends RefCounted
## Finds the process of a game the editor started, and checks whether a
## process is still alive.
##
## The editor starts the game as its own child process with
## "--editor-pid <editor pid>" on the command line (verified on Godot 4.7.2);
## no editor API returns the game's pid. The child is found in the operating
## system's process list: ps on macOS, Linux and the BSDs, Get-CimInstance on
## Windows (not verified, no Windows machine was available). OS.is_process_running()
## is not used: it only knows processes created through OS.create_process()
## in the same process and logs an error for others.


## The pid of the game the editor is running, or -1 when it cannot be found.
static func find_game_pid() -> int:
	var editor_pid: int = OS.get_process_id()
	var marker: String = "--editor-pid %d" % editor_pid
	if OS.get_name() == "Windows":
		var script: String = "Get-CimInstance Win32_Process -Filter 'ParentProcessId=%d' | ForEach-Object { \"$($_.ProcessId) $($_.CommandLine)\" }" % editor_pid
		for line: String in _run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script]):
			var parts: PackedStringArray = line.strip_edges().split(" ", false, 1)
			if parts.size() == 2 and parts[1].contains(marker) and parts[0].is_valid_int():
				return parts[0].to_int()
		return -1
	for line: String in _run(["ps", "-axo", "pid=,ppid=,command="]):
		var parts: PackedStringArray = line.strip_edges().split(" ", false, 2)
		if parts.size() < 3 or not parts[0].is_valid_int() or not parts[1].is_valid_int():
			continue
		if parts[1].to_int() == editor_pid and parts[2].contains(marker):
			return parts[0].to_int()
	return -1


## True when a process with this pid exists.
static func is_alive(pid: int) -> bool:
	if pid <= 0:
		return false
	if OS.get_name() == "Windows":
		for line: String in _run(["tasklist.exe", "/FI", "PID eq %d" % pid, "/NH", "/FO", "CSV"]):
			if line.contains("\"%d\"" % pid):
				return true
		return false
	# A process that has ended but was not reaped yet is a zombie ("Z").
	for line: String in _run(["ps", "-o", "pid=,stat=", "-p", str(pid)]):
		var parts: PackedStringArray = line.strip_edges().split(" ", false)
		if parts.size() >= 2 and parts[0] == str(pid) and not parts[1].begins_with("Z"):
			return true
	return false


static func _run(command: PackedStringArray) -> PackedStringArray:
	var output: Array = []
	var arguments: PackedStringArray = command.slice(1)
	OS.execute(command[0], arguments, output, true)
	if output.is_empty():
		return PackedStringArray()
	return str(output[0]).split("\n", false)
