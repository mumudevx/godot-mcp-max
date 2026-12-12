# Releasing

The steps a maintainer runs to publish a release. None of them has been run yet: nothing is published, there is no tag, no npm package and no Asset Library entry.

## Open items before the first release

1. **Choose a licence.** There is no licence file and `server/package.json` has no `license` field on purpose: the maintainer has not chosen one. Without a licence nobody may use, copy or change the code, and the Godot Asset Library refuses the submission (it requires an OSI-approved licence, chosen from its list). When it is chosen: add `LICENSE` at the repository root (the npm package does not include the root, so also copy it into `server/` or list it in `files` through the build step), set `"license"` in `server/package.json` to its SPDX id, and name it in `README.md`.
2. Decide the npm package name and owner (`godot-mcp-max`, unscoped, as `server/package.json` has it now; check that it is free with `npm view godot-mcp-max`).
3. Decide whether CI runs on every push: [ci-example.yml](ci-example.yml) is a starting point that was never run.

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

7. **Publish to npm** (needs an npm account with publish rights and two-factor authentication):

   ```sh
   npm publish --access public
   ```

   Then check from a clean folder: `npx -y godot-mcp-max@0.2.0 --version`.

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
   | License | the licence chosen in open item 1 |
   | Description | what it is in three lines (from the README), that the MCP server is installed with `npx godot-mcp-max install <project>` or from npm, and the requirements |

   The Asset Library downloads the repository archive at that commit and installs everything under `addons/`, which here is only `addons/godot_mcp_max`. The test fixtures live in `test/fixtures/` and are not installed. A `.gitattributes` with `export-ignore` for `server/`, `test/` and `docs/` keeps the download small; add it before the first submission. Updates are submitted as a new version of the same asset with the new commit hash.

9. **Wiki.** The documentation lives in `docs/wiki/`. If the repository's GitHub wiki is used, copy the pages over (the wiki is its own git repository):

   ```sh
   git clone https://github.com/<owner>/<repo>.wiki.git ../wiki
   cp docs/wiki/*.md ../wiki/
   cd ../wiki && git add . && git commit -m "Docs for 0.2.0" && git push
   ```

   Links between pages are relative (`Install.md`), which the GitHub wiki also resolves; links to `../TOOLS.md` and other files outside `docs/wiki` must point at the repository instead.

10. **Afterwards.** Open a new `## Unreleased` section in `CHANGELOG.md`.
