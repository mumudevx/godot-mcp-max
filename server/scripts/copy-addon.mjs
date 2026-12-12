// Copies the editor addon (../addons/godot_mcp_max) into this package folder
// (addons/godot_mcp_max), so the npm package carries it and
// `godot-mcp-max install` works from an installed package. Run by `npm run build`.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const packageRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const source = path.resolve(packageRoot, "..", "addons", "godot_mcp_max");
const target = path.join(packageRoot, "addons", "godot_mcp_max");

if (!fs.existsSync(path.join(source, "plugin.cfg"))) {
  console.error(`copy-addon: ${source} has no plugin.cfg`);
  process.exit(1);
}
const pkgVersion = JSON.parse(fs.readFileSync(path.join(packageRoot, "package.json"), "utf8")).version;
const cfgVersion = /^version\s*=\s*"([^"]*)"/m.exec(fs.readFileSync(path.join(source, "plugin.cfg"), "utf8"))?.[1];
if (cfgVersion !== pkgVersion) {
  console.error(`copy-addon: plugin.cfg version ${cfgVersion} differs from package.json version ${pkgVersion}`);
  process.exit(1);
}
fs.rmSync(target, { recursive: true, force: true });
fs.mkdirSync(path.dirname(target), { recursive: true });
fs.cpSync(source, target, {
  recursive: true,
  filter: (src) => !["", ".DS_Store", ".godot"].includes(path.basename(src)) || src === source,
});

// The licence and the readme live at the repository root; the package gets a copy of each.
for (const name of ["LICENSE", "README.md"]) {
  fs.copyFileSync(path.resolve(packageRoot, "..", name), path.join(packageRoot, name));
}
