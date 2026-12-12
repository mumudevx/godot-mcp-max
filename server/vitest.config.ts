import { defineConfig } from "vitest/config";

// Integration and e2e files start real Godot editors. Integration files run
// in parallel (four at a time, or GODOT_MCP_MAX_TEST_WORKERS; CI runners
// with few cores use 2): each file has its own temp project and the
// editors pick free ports, so they do not share state. The e2e files run one
// at a time. The windowed files (test/windowed) open game and editor windows
// on the screen; they run one at a time so their windows never cover each
// other (macOS stops drawing a covered window), and only in the windowed
// project, which sets GODOT_MCP_MAX_WINDOWED_TESTS=1 itself (npm run
// test:windowed). The global setup gives every Godot process an isolated
// home folder and checks that no editor outlives the suite.
const integrationWorkers = (() => {
  const raw = Number.parseInt(process.env.GODOT_MCP_MAX_TEST_WORKERS ?? "", 10);
  return Number.isInteger(raw) && raw >= 1 ? raw : 4;
})();

export default defineConfig({
  test: {
    projects: [
      {
        test: {
          name: "unit",
          include: ["test/unit/**/*.test.ts"],
          testTimeout: 15_000,
        },
      },
      {
        test: {
          name: "integration",
          include: ["test/integration/**/*.test.ts"],
          fileParallelism: true,
          maxWorkers: integrationWorkers,
          testTimeout: 90_000,
          hookTimeout: 180_000,
          globalSetup: ["test/helpers/global-setup.ts"],
        },
      },
      {
        test: {
          name: "windowed",
          include: ["test/windowed/**/*.test.ts"],
          fileParallelism: false,
          env: { GODOT_MCP_MAX_WINDOWED_TESTS: "1" },
          testTimeout: 120_000,
          hookTimeout: 180_000,
          globalSetup: ["test/helpers/global-setup.ts"],
        },
      },
      {
        test: {
          name: "e2e",
          include: ["test/e2e/**/*.test.ts"],
          fileParallelism: false,
          testTimeout: 90_000,
          hookTimeout: 180_000,
          globalSetup: ["test/helpers/global-setup.ts"],
        },
      },
    ],
  },
});
