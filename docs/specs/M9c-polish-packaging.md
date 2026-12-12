# M9c spec: library polish, toolset profiles, install and packaging

The last group before a release. Nothing here is published: no npm publish, no Asset Library submission, no CI workflow file in `.github/` (those are decisions for the maintainer; prepare them so each is one step).

## 0. Library polish (from the M9b review)

Each item is fixed by looking at a render before and after; the report says what changed.

1. `distortion`: on the review sheet the panel shows the scene behind it with no visible bending. Make the default clearly visible (a refracting, wobbling pane or heat haze) and add a pixel check that it displaces what is behind it.
2. 2D recipes (`hit_spark_2d`, `sparkle_2d`, `dust_2d`, `confetti_2d`, `rain_2d`, `snow_2d`, `explosion_2d`): at a 1280×720 game they are a few small dots. Give them sizes, counts and shapes that read at that resolution (soft sprites, streaks for sparks and rain, rotating rectangles for confetti), and a default `scale` that suits a typical 2D game.
3. `fire_trail`: reads as a blob unless the node moves. Document that, and make the still pose look like a small flame; add a test that moves the node and sees a trail.
4. `dust_motes`: faint. Raise the default so it is visible against a mid-grey background without being a snowstorm.
5. `chromatic_aberration`, `color_grade`, `edge_outline`: defaults are too subtle to see that the call did anything. Choose defaults that are visible and still tasteful.
6. Whole-scene framing in the look-dev captures: with an effect in the scene the bounds come from particle visibility AABBs (radius 58 for a small arena). Frame from meshes and other visible geometry first; use emitters only when there is nothing else, and then their emission extents, not the visibility AABB. Note in the result what was used.
7. `explosion`: the smoke is a grey half-sphere sitting on the ground. Make it billow (several soft puffs rising and expanding, darker at the base, fading out).
8. The `input-sequence` integration flake ("the game did not answer within 10 s", once with "Error when trying to decode Variant" lines in the editor) is still open. Run the file under load (the full suite in parallel, several times) with the M9a diagnostics on, find the cause and fix it, or report exactly what the diagnostics showed.

## 1. Toolset profiles

206 tools is more than most clients should be shown at once.

1. Find out, by measuring on the real tool list: the size of the `tools/list` answer in bytes and approximate tokens, per toolset and in total; which descriptions are longest and whether they can be shorter without losing what a client needs to choose and call the tool.
2. Profiles: `--profile <name>` / `GODOT_MCP_MAX_PROFILE`, a named set of toolsets: `minimal` (connect, read the project and scene, edit nodes and scripts, run and look), `2d`, `3d`, `full` (default: unchanged behaviour), `ci` (headless, export, testing, analysis; no editor needed). `--toolsets` still works and adds to or replaces the profile (decide and document).
3. Two always-present tools in toolset `core`: `list_toolsets` (every toolset with its tool count, a one-line purpose and whether it is on) and `enable_toolsets` (turn toolsets on or off for this session; sends `notifications/tools/list_changed`). So a client can start small and ask for more. Test with a real MCP client that the list changes.
4. Trim descriptions that the measurement shows are wasteful; keep every tool's inputs documented. Report before and after sizes.

## 2. Install and doctor

The server gains subcommands (no extra dependency):

- `godot-mcp-max install <project> [--force] [--no-enable]`: copies the addon into `<project>/addons/godot_mcp_max` (refuses to overwrite a different version without `--force`; never touches anything else), enables the plugin in `project.godot` (the minimal edit to `[editor_plugins]`; refuses while an editor has the project open unless `--force`, because the editor rewrites the file), and prints the MCP client configuration to paste, client-neutral: a JSON block and the plain command line.
- `godot-mcp-max doctor [--project <p>]`: checks Node version, Godot executable and version (4.5+), addon present and its version against the server's, plugin enabled, endpoint file and whether the editor answers, export templates, GUT; each line `ok` / `warn` / `fail` with what to do. Exit code 1 on any `fail`.
- `godot-mcp-max --version`, `--help` listing everything.
- The addon must travel with the package: the npm package includes `addons/godot_mcp_max` (a build step copies it into the package folder; `files` lists it), and `install` works from an installed package and from the repo checkout.
- `npm pack` produces a tarball; a test installs that tarball into a temp folder, runs `install` on a copy of the fixture project, starts a headless editor and gets an answer through the installed server. No network, nothing published.

## 3. Release preparation (files only)

- `README.md`: rewritten top for a first-time reader: what it is in three lines, requirements, quick start (install, enable, configure a client, first call), the toolset table with profiles, then the existing reference. Keep it accurate to what exists.
- `CHANGELOG.md`: 0.1.0, by milestone, short.
- `docs/RELEASING.md`: the steps a maintainer runs to release (version bump in the three places, build, test suites, `npm pack` check, tag, npm publish, Asset Library submission with the fields it needs, wiki copy). Not executed.
- `docs/ci-example.yml`: a GitHub Actions workflow that would run typecheck, unit, integration and e2e on Linux and macOS with a downloaded Godot (headless), kept in `docs/` so it does not run. Mark clearly what was not executed. (Later replaced by `.github/workflows/ci.yml`, which runs; `docs/ci-example.yml` was removed.)
- Version in one place: the server's `package.json`; the plugin's `plugin.cfg` and the handshake read or check against it (a test fails when they differ).
- No licence file is added: the maintainer has not chosen one. `RELEASING.md` lists choosing it as the first open item, and `package.json` gets no `license` field yet.

## 4. Tests

As in each section, plus: profiles (each profile's tool list, `--toolsets` interplay, unknown profile error), `list_toolsets`/`enable_toolsets` (list changes, notification received, a disabled tool call is refused with the hint to enable its toolset), `install` (fresh project, already installed same version, different version with and without `--force`, project open in an editor, a path that is not a Godot project), `doctor` (a healthy project, each failure), the tarball test.

## 5. Docs

`docs/wiki/Install.md` (install, doctor, profiles, client configuration), `docs/wiki/Toolsets.md` (every toolset, its tools, which profiles hold it), updates to `VFX.md` and `Lookdev.md` for section 0, `Home.md`, `docs/TOOLS.md` (2 new tools `stable`: 208).
