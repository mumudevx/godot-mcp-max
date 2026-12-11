@tool
extends RefCounted
## The editor's real command line.
##
## OS.get_cmdline_args() drops the engine options it consumed (in Godot 4.7,
## `--import` is reported as just `--editor`, and `--lsp-port <port>` is not
## reported at all), so the command line is read from the operating system.

static var _cached: PackedStringArray = PackedStringArray()
static var _cached_ready: bool = false


## Every launch argument (the operating system's view, after the engine's).
static func arguments() -> PackedStringArray:
	if _cached_ready:
		return _cached
	var args: PackedStringArray = OS.get_cmdline_args()
	var pid: int = OS.get_process_id()
	match OS.get_name():
		"Linux", "FreeBSD", "NetBSD", "OpenBSD", "BSD":
			var raw: PackedByteArray = FileAccess.get_file_as_bytes("/proc/%d/cmdline" % pid)
			if not raw.is_empty():
				for part: String in raw.get_string_from_utf8().split(String.chr(0), false):
					args.append(part)
			else:
				args.append_array(_run_for_words("ps", ["-o", "args=", "-p", str(pid)]))
		"macOS":
			args.append_array(_run_for_words("ps", ["-o", "command=", "-p", str(pid)]))
		"Windows":
			args.append_array(_run_for_words("powershell.exe", [
				"-NoProfile", "-NonInteractive", "-Command",
				"(Get-CimInstance Win32_Process -Filter 'ProcessId=%d').CommandLine" % pid,
			]))
	_cached = args
	_cached_ready = true
	return args


## The value after the last occurrence of flag ("--lsp-port 6010" or
## "--lsp-port=6010"), or "" when the flag is not on the command line.
static func value_of(flag: String) -> String:
	var args: PackedStringArray = arguments()
	var value: String = ""
	for i: int in args.size():
		var arg: String = args[i]
		if arg == flag and i + 1 < args.size():
			value = args[i + 1]
		elif arg.begins_with(flag + "="):
			value = arg.substr(flag.length() + 1)
	return value


static func _run_for_words(command: String, arguments_in: PackedStringArray) -> PackedStringArray:
	var output: Array = []
	if OS.execute(command, arguments_in, output, true) != 0 or output.is_empty():
		return PackedStringArray()
	return str(output[0]).strip_edges().split(" ", false)
