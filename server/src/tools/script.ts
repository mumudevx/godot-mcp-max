import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/** Forwards the validated arguments to the editor method of the same name. */
const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args);

const scriptPath = (what: string): z.ZodString =>
  z.string().min(1).describe(`${what} (res:// path of a .gd file, or a path relative to res://).`);

const GDSCRIPT_ONLY =
  "Only GDScript (.gd) is supported: a .cs path is invalid_params (C# is not supported yet), and a shader or " +
  "scene path is invalid_params naming the right tool.";

const DIAGNOSTICS =
  "Diagnostics (valid, errors [{line, column?, message}], warnings [{line, column?, code, message}]) come from " +
  "the editor's own GDScript language server, so warnings follow the project's debug/gdscript/warnings " +
  "settings (a warning set to error is reported as an error). When that server is not available (another " +
  "editor holds its port), the script is compiled instead: errors only, without columns, diagnostics: " +
  "\"compile\" and warnings_checked: false.";

const OPEN_BUFFER =
  "If the script is open in the script editor, its tab shows the new text when the call returns " +
  "(editor_buffer: \"reloaded\"); a tab with unsaved edits is refused with editor_busy unless " +
  "discard_unsaved is true (editor_buffer: \"discarded\"). editor_buffer is \"not_open\" when no tab shows it.";

export const listScripts = defineTool({
  name: "list_scripts",
  toolset: "script",
  status: "stable",
  title: "List GDScript files",
  description:
    "Lists the .gd files below a folder without loading them: path, uid, class_name, extends (base class name or " +
    "base script path; RefCounted when the script has no extends), tool (has @tool) and line count. The " +
    "addons folder is skipped unless include_addons is true (or path is inside it); the godot-mcp-max plugin's " +
    "own folder is never listed. Result: {scripts: [{path, uid?, class_name?, extends, tool, lines}], total, " +
    "truncated}, sorted by path.",
  input: z.object({
    path: z.string().default("res://").describe("Folder to search, recursively. Default res://."),
    include_addons: z.boolean().default(false).describe("Also list scripts in res://addons/. Default false."),
    limit: z.number().int().min(1).max(2000).default(200).describe("Maximum scripts to return (1 to 2000, default 200)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("list_scripts"),
});

export const readScript = defineTool({
  name: "read_script",
  toolset: "script",
  status: "stable",
  title: "Read a GDScript file",
  description:
    "Returns lines of a .gd file as they are on disk, with their original line endings. revision is a hash of " +
    "the whole file; pass it to edit_script as expected_revision to make sure the file did not change in " +
    "between. open_in_editor and unsaved_in_editor tell whether the script editor has the file open and with " +
    "unsaved edits (the result is still the file on disk; unsaved_in_editor is null before Godot 4.7). Result: " +
    "{path, content, start_line, end_line, total_lines, truncated, revision, open_in_editor, unsaved_in_editor}. " +
    GDSCRIPT_ONLY,
  input: z.object({
    path: scriptPath("Script to read"),
    start_line: z.number().int().min(1).default(1).describe("First line to return (1-based). Default 1."),
    max_lines: z.number().int().min(1).max(5000).default(500).describe("Maximum lines to return (1 to 5000, default 500)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("read_script"),
});

export const createScript = defineTool({
  name: "create_script",
  toolset: "script",
  status: "stable",
  title: "Create a GDScript file",
  description:
    "Writes a new .gd file, creating parent folders. Give content (the whole script), or extends (default Node) " +
    "and an optional class_name for a minimal script. The file is written even when it does not compile yet, " +
    "and the result reports the diagnostics. When the call returns the editor knows the file: it has a uid, " +
    "and its class_name is registered (class_registered) and usable by add_node. An existing file is " +
    "already_exists unless overwrite is true. Result: {path, uid, created, overwritten, class_name?, " +
    "class_registered?, valid, errors, warnings, diagnostics, revision, editor_buffer}. " +
    DIAGNOSTICS +
    " " +
    GDSCRIPT_ONLY,
  input: z.object({
    path: scriptPath("Script to create"),
    content: z.string().optional().describe("The whole script text. Leave out to use extends and class_name."),
    extends: z.string().min(1).optional().describe("Base class for the minimal script (engine class or class_name). Default Node."),
    class_name: z.string().min(1).optional().describe("class_name for the minimal script."),
    overwrite: z.boolean().default(false).describe("Replace an existing file. Default false."),
    discard_unsaved: z
      .boolean()
      .default(false)
      .describe("When overwriting a script open in the script editor with unsaved edits, drop those edits. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("create_script"),
});

const replacement = z.object({
  old_text: z.string().min(1).describe("Exact text to find, including indentation."),
  new_text: z.string().describe("Text to put in its place."),
  replace_all: z.boolean().optional().describe("Replace every match instead of requiring exactly one. Default false."),
});

const lineEdit = z.object({
  start_line: z.number().int().describe("First line to replace (1-based)."),
  end_line: z.number().int().describe("Last line to replace, inclusive; start_line - 1 inserts before start_line."),
  text: z.string().describe("Replacement lines (\"\" deletes the range; a trailing newline is optional)."),
});

export const editScript = defineTool({
  name: "edit_script",
  toolset: "script",
  status: "stable",
  title: "Edit a GDScript file",
  description:
    "Changes a .gd file with exactly one of: replacements (exact text swaps applied in order; each old_text must " +
    "match exactly once unless replace_all, otherwise invalid_params names the entry with the matching line " +
    "numbers or the closest line), line_edits (line ranges of the file before the call, not overlapping), or " +
    "content (the whole new text). All or nothing: nothing outside the replaced text changes, line endings " +
    "(LF or CRLF) and the final newline are kept, and the file is written atomically and read back. With " +
    "expected_revision (from read_script) a file that changed in between is invalid_params with the current " +
    "revision. " +
    OPEN_BUFFER +
    " A script loaded by the editor (for example by a @tool node or an autoload) is reloaded with its state " +
    "kept. Result: {path, changes, lines_before, lines_after, valid, errors, warnings, diagnostics, revision, " +
    "editor_buffer, unchanged?}. " +
    DIAGNOSTICS,
  input: z.object({
    path: scriptPath("Script to edit"),
    replacements: z.array(replacement).min(1).max(500).optional().describe("Exact text replacements, applied in order."),
    line_edits: z.array(lineEdit).min(1).max(500).optional().describe("Line range replacements."),
    content: z.string().optional().describe("The whole new script text."),
    expected_revision: z.string().min(1).optional().describe("revision from read_script; the edit is refused if the file changed."),
    discard_unsaved: z.boolean().default(false).describe("Drop unsaved edits of the script's open tab. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("edit_script"),
});

export const attachScript = defineTool({
  name: "attach_script",
  toolset: "script",
  status: "stable",
  title: "Attach or detach a script",
  description:
    "Sets the script of a node in the edited scene, or removes it with script: null. A script whose base class " +
    "does not fit the node, or that does not compile, is invalid_params (errors in data). One undo step; undo " +
    "restores the previous script and the values its variables had. Attaching the script a node already has, " +
    "or detaching from a node without one, changes nothing (unchanged: true, no undo step). Result: {path, " +
    "script, previous_script, scene, unsaved, undo_action}. Node paths are relative to the scene root (\".\" is " +
    "the root).",
  input: z.object({
    scene: z.string().min(1).optional().describe("Scene to work on (res:// path). Default: the scene currently edited."),
    path: z.string().describe('Node, relative to the scene root ("." is the root).'),
    script: z.string().min(1).nullable().describe("Script to attach (res:// path of a .gd file), or null to detach."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("attach_script"),
});

export const validateScript = defineTool({
  name: "validate_script",
  toolset: "script",
  status: "stable",
  title: "Check that a script compiles",
  description:
    "Checks a .gd file on disk for parse and analyzer errors without running or reloading it. Result: {path, " +
    "valid, errors: [{line, column?, message}], diagnostics}. valid is null with a reason when the engine " +
    "cannot decide. Use lint_gdscript for warnings and indentation. " +
    DIAGNOSTICS,
  input: z.object({ path: scriptPath("Script to check") }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("validate_script"),
});

export const lintGdscript = defineTool({
  name: "lint_gdscript",
  toolset: "script",
  status: "stable",
  title: "Lint GDScript",
  description:
    "Errors, warnings and indentation of a .gd file (path) or of GDScript text that is not written anywhere " +
    "(code; nothing is written). base_path tells where code would live so relative preloads and class_name " +
    "resolve: a .gd path is used as is, a folder gets a file name. indentation: {style: tabs | spaces | mixed " +
    "| none, size? (spaces), expected (the editor's indent setting), matches_project, lines (first offending " +
    "line numbers)}. Result: {path?, valid, errors, warnings, diagnostics, indentation}. " +
    DIAGNOSTICS,
  input: z.object({
    path: scriptPath("Script to lint").optional(),
    code: z.string().max(1024 * 1024).optional().describe("GDScript text to lint instead of a file."),
    base_path: z.string().min(1).optional().describe("Where code would live (a .gd path or a folder). Default res://."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("lint_gdscript"),
});

export const getClassReference = defineTool({
  name: "get_class_reference",
  toolset: "script",
  status: "stable",
  title: "Class reference",
  description:
    "The API of an engine class (Node2D), a built-in type (Vector2) or a class_name of the project: methods " +
    "with signatures and flags, properties with type and default, signals, constants, enums and (Control, " +
    "Window) theme items. Descriptions are those of the editor's exact Godot version (descriptions: true); " +
    "they are generated once per project and Godot version, which takes a second or two the first time. " +
    "Project classes have no descriptions. member filters every section by a substring of the name; " +
    "include_inherited adds the members of the base classes (each item then names its class). An unknown name " +
    "is not_found with close names in data.suggestions. Result: {class, kind: engine | builtin | script, " +
    "inherits, brief?, description?, methods, properties, signals, constants, enums, theme_items, totals, " +
    "truncated, descriptions, godot_version}.",
  input: z.object({
    class: z.string().min(1).describe("Class name, for example Node2D, Vector2 or a class_name such as Player."),
    member: z.string().optional().describe("Only members whose name contains this text (case-insensitive)."),
    sections: z
      .array(z.enum(["methods", "properties", "signals", "constants", "enums", "theme_items"]))
      .min(1)
      .optional()
      .describe("Sections to return. Default: all."),
    include_inherited: z.boolean().default(false).describe("Include members of base classes. Default false."),
    limit: z.number().int().min(1).max(1000).default(100).describe("Maximum items per section (1 to 1000, default 100)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_class_reference"),
});

export const getOpenScripts = defineTool({
  name: "get_open_scripts",
  toolset: "script",
  status: "stable",
  title: "Scripts open in the script editor",
  description:
    "Lists the scripts open in the script editor, in tab order: path, current (the tab shown) and unsaved " +
    "(the tab has edits not saved to disk; null before Godot 4.7). Result: {scripts: [{path, current, unsaved}]}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_open_scripts"),
});

export const closeScript = defineTool({
  name: "close_script",
  toolset: "script",
  status: "stable",
  title: "Close a script tab",
  description:
    "Closes a script's tab in the script editor. A tab with unsaved edits is editor_busy unless " +
    "discard_unsaved is true; a script that is not open is not_found. Needs Godot 4.7. Result: {path, closed, " +
    "discarded_unsaved}.",
  input: z.object({
    path: scriptPath("Script whose tab to close"),
    discard_unsaved: z.boolean().default(false).describe("Close even with unsaved edits, dropping them. Default false."),
  }),
  minGodot: "4.7",
  usesEditor: true,
  handler: handler("close_script"),
});

export const reloadOpenScripts = defineTool({
  name: "reload_open_scripts",
  toolset: "script",
  status: "stable",
  title: "Reload script tabs from disk",
  description:
    "Makes open script tabs show their files as they are on disk (after changes made outside the editor). " +
    "Tabs with unsaved edits are kept and listed in kept_unsaved; no dialog is shown. changed lists the tabs " +
    "whose text actually changed. paths limits it to some open scripts (each must be open). Needs Godot 4.7. " +
    "Result: {reloaded, kept_unsaved, changed}.",
  input: z.object({
    paths: z.array(z.string().min(1)).max(500).optional().describe("Open scripts to reload. Default: all open scripts."),
  }),
  minGodot: "4.7",
  usesEditor: true,
  handler: handler("reload_open_scripts"),
});

export const SCRIPT_TOOLS = [
  listScripts,
  readScript,
  createScript,
  editScript,
  attachScript,
  validateScript,
  lintGdscript,
  getClassReference,
  getOpenScripts,
  closeScript,
  reloadOpenScripts,
];
