# Releasing

The steps a maintainer runs to publish a release. Releases are GitHub releases with the package tarball attached; the package is not on npm and there is no Asset Library entry yet.

## Open items before the first release

1. ~~Choose a licence.~~ Done: MIT. `LICENSE` is at the repository root and in the addon folder, `server/package.json` names it, and `npm run build` copies `LICENSE` and `README.md` into `server/` so the npm package carries both.
2. npm: not used so far. If the package is published there later (`godot-mcp-max` is unscoped in `server/package.json`), `npx -y godot-mcp-max` becomes the short form of the install command.
3. ~~Set up CI.~~ Done: [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs the typecheck, build and the unit, integration and e2e suites, headless, on Linux and macOS with Godot 4.5, 4.6 and 4.7.2, on every push to `main`, on pull requests and by hand.

## Where the version lives

One version for everything, in `server/package.json`. Two more places must carry the same text; a unit test (`server/test/unit/toolsets.test.ts`, "plugin.cfg carries package.json's version") fails when `plugin.cfg` differs, and `npm run build` refuses to copy an addon of another version:

| File | Field |
|---|---|
| `server/package.json` | `"version"` (the source of truth; the server reads it at start, and the handshake sends it) |
| `server/package-lock.json` | `"version"` at the top and under `packages[""]` (npm updates both) |
| `addons/godot_mcp_max/plugin.cfg` | `version="..."` (the plugin reads it at start and sends it in `hello_ok`) |

The server logs a warning when the editor plugin it connects to has another version, and `godot-mcp-max doctor` reports it as a failure.

## Steps

All commands run in `server/` unless noted.

1. **Version.** Edit the three places above, for example to `0.2.0`:

   ```sh
   npm version 0.2.0 --no-git-tag-version   # package.json and package-lock.json
   # then set version="0.2.0" in ../addons/godot_mcp_max/plugin.cfg
   ```

2. **Changelog.** Move the release's lines in `CHANGELOG.md` under a heading with the version and the date.

3. **Build and check.**

   ```sh
   npm ci
   npm run typecheck
   npm run build
   ```

4. **Test suites.** With Godot (the oldest supported, 4.5, and the newest stable) on `PATH` or in `GODOT_BIN`:

   ```sh
   npm run fetch:gut          # once: the pinned GUT release for the GUT tests
   npm test                   # unit
   npm run test:integration   # headless editors
   npm run test:e2e           # builds, then MCP over stdio; includes the package test
   npm run test:windowed      # pixel tests: opens windows, run on a desktop session
   ```

   With export templates installed, also set `GODOT_MCP_MAX_EXPORT_TEMPLATES` to the templates folder so the real export test runs.

5. **Package check.**

   ```sh
   npm pack --dry-run
   ```

   The list must hold `dist/**/*.js`, `addons/godot_mcp_max/**` and `package.json` (plus the licence file once there is one), and nothing from `src/`, `test/`, `.cache/` or source maps. The e2e package test (`test/e2e/package.test.ts`) packs the tarball, unpacks it into a temp folder, runs `install` from it on a fixture project and talks to a headless editor through it.

6. **Commit and tag** (from the repository root):

   ```sh
   git commit -am "Release 0.2.0"
   git tag -a v0.2.0 -m "godot-mcp-max 0.2.0"
   git push origin main v0.2.0
   ```

7. **Publish the GitHub release** with the package tarball attached (releases are distributed from GitHub; the package is not on npm):

   ```sh
   cd server && npm run build && npm pack
   gh release create v0.2.0 godot-mcp-max-0.2.0.tgz --title "godot-mcp-max 0.2.0" --notes-file <notes from CHANGELOG.md>
   ```

   Then check from a clean folder: `npx -y https://github.com/mumudevx/godot-mcp-max/releases/download/v0.2.0/godot-mcp-max-0.2.0.tgz --version`. The release address with the version appears in `README.md` and `docs/wiki/Install.md`: update it there in the release commit (step 6). `install` prints the address of the running version by itself.

8. **Godot Asset Library.** Submit the addon at https://godotengine.org/asset-library/asset/submit (an account on the Asset Library is needed). The fields:

   | Field | Value |
   |---|---|
   | Asset name | Godot MCP Max |
   | Category | Tools (addons) |
   | Godot version | 4.5 |
   | Version | the release version, e.g. 0.2.0 |
   | Repository host | GitHub |
   | Repository URL | the public repository URL |
   | Issues URL | the repository's issues page |
   | Download commit | the full commit hash of the release tag |
   | Icon URL | a 128 x 128 or larger PNG in the repository (none exists yet: add one) |
   | License | MIT |
   | Description | what it is in three lines (from the README), that the MCP server is installed with `npx -y <release tarball address> install <project>`, and the requirements |

   The Asset Library downloads the repository archive at that commit and installs everything under `addons/`, which here is only `addons/godot_mcp_max`. The test fixtures live in `test/fixtures/` and are not installed. A `.gitattributes` with `export-ignore` for `server/`, `test/` and `docs/` keeps the download small; add it before the first submission. Updates are submitted as a new version of the same asset with the new commit hash.

9. **Wiki.** The documentation lives in `docs/wiki/`. If the repository's GitHub wiki is used, copy the pages over (the wiki is its own git repository):

   ```sh
   git clone https://github.com/<owner>/<repo>.wiki.git ../wiki
   cp docs/wiki/*.md ../wiki/
   cd ../wiki && git add . && git commit -m "Docs for 0.2.0" && git push
   ```

   Links between pages are relative (`Install.md`), which the GitHub wiki also resolves; links to `../TOOLS.md` and other files outside `docs/wiki` must point at the repository instead.

10. **Afterwards.** Open a new `## Unreleased` section in `CHANGELOG.md`.
