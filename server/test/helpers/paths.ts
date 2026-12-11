import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));

export const SERVER_ROOT = path.resolve(here, "..", "..");
export const REPO_ROOT = path.resolve(SERVER_ROOT, "..");
export const FIXTURE_PROJECT = path.join(REPO_ROOT, "test", "fixtures", "project");
export const ADDON_DIR = path.join(REPO_ROOT, "addons", "godot_mcp_max");
export const BUILT_SERVER = path.join(SERVER_ROOT, "dist", "index.js");
/** Prefix of every temp folder the helpers create; used to recognise our editors. */
export const TEMP_PREFIX = "godot-mcp-max-test-";
/** Prefix of the temp home folder Godot processes of a test run get (see godotEnv). */
export const HOME_PREFIX = "godot-mcp-max-home-";
