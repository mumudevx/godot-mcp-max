# M9d spec: minimal by default, with tool search

Decided by the maintainer: the default profile becomes `minimal`, and a session running on it must be able to find and load any other tool at the moment it needs it.

## 1. Default profile

- With no `--profile`, no `GODOT_MCP_MAX_PROFILE` and no `--toolsets`, the session starts on `minimal`. `--profile full` gives everything, as before.
- The server's `instructions` (sent at initialize) say, in a few lines: how many tools exist, that only part is listed, and that `find_tools` finds the rest and `enable_toolsets` loads them. Keep it short; measure its size.
- Help text, README, `Install.md`, `Toolsets.md`, `doctor` output and the printed client configuration follow the new default.

## 2. `find_tools` (toolset `core`, always listed)

Input: `query` (free text: words about what the client wants to do, or a tool name or part of one), `toolset?`, `limit?` (default 8, at most 30), `enable?` (default false: when true, the toolsets of the returned tools are turned on in the same call), `include_enabled?` (default true).
Result: `{"tools": [{"name", "toolset", "enabled", "title", "description": <first sentence>, "score"}], "total", "enabled_now"?: [<toolsets turned on by this call>], "tools_before"?, "tools_after"?, "hint"}`. The hint says how to load what was found (`enable_toolsets`, or the same call with `enable: true`) when any result is off.

Search: over every tool of the manifest whatever the session's toolsets (name, title, description, parameter names, toolset name and purpose). Ranking that works without any model: exact and prefix name matches first, then word matches weighted by field, with simple stemming of plurals and `-ing`/`-ed`, and a small synonym table for the domain (for example light/lighting/lamp, shader/material, particle/vfx/effect, anim/animation, test/assert, screenshot/capture/image, export/build). Queries in the form of a question work ("how do I make an outline") because stop words are dropped. No query → error with examples.

Also:
- `describe_tool {"name"}` is **not** added: once a toolset is on, the tool's full schema is in `tools/list`. Instead, calling a tool whose toolset is off keeps returning `toolset_disabled` with the hint, and that hint now also names `find_tools`.
- **Clients that do not re-read the tool list.** After `enable_toolsets` (or `find_tools` with `enable`), the newly listed tools may not appear in such a client. Add `call_tool {"name", "arguments"}` to `core` (always listed): it calls any tool of the manifest by name, turning its toolset on first if needed, validates `arguments` against that tool's schema and returns exactly what the tool returns. `find_tools` results then carry `"input_schema"` when `schema: true` is passed, so such a client can call what it found without ever seeing it in `tools/list`. Find out whether the SDK lets a tool handler invoke another registered tool's handler with validation, and do it without duplicating handlers.
- Tools of a toolset that is turned on are callable directly as before; `notifications/tools/list_changed` is still sent.

## 3. Tests

- Unit: ranking on a table of real queries with the tool that must be in the top 3 (at least 40 queries across all toolsets, including Turkish-free plain English task phrasings such as "make the enemy flash white when hit", "see how the scene looks from four sides", "run my GUT tests", "paint tiles", "export a pck", "find unused files", "add a joystick"); name and prefix matches; synonyms; empty and nonsense queries; limit; toolset filter.
- With a real MCP client over stdio: default start lists the minimal set plus `find_tools`, `call_tool`, `list_toolsets`, `enable_toolsets`; `find_tools` finds a tool that is off; with `enable: true` the list grows and the notification arrives; `call_tool` on a tool that is off runs it and returns the same result as a direct call after enabling; bad arguments through `call_tool` give the same validation error as a direct call; an unknown name gives `not_found` with the nearest names.
- `--profile full` and `--toolsets` behave as before; existing e2e expectations that assumed the full default are updated to pass `--profile full` or to the new default, and the report lists which.
- Measure and report: `tools/list` size for the default session before and after, and the size of `instructions`.

## 4. Docs

`docs/wiki/Toolsets.md` (the default, `find_tools`, `call_tool`, a worked example: a minimal session that needs an outline shader), `Install.md`, `README.md`, `CHANGELOG.md`, `docs/TOOLS.md` (2 new tools `stable`: 210).
