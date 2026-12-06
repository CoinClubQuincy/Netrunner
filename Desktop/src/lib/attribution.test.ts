import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { ATTRIBUTION } from "./attribution";

const root = resolve(__dirname, "../../..");
const read = (path: string) => readFileSync(resolve(root, path), "utf8");

describe("CPAL-1.0 attribution", () => {
  it("matches Exhibit B of the license", () => {
    const license = read("LICENSES/CPAL-1.0.txt");
    expect(license).toContain(`Attribution Copyright Notice: ${ATTRIBUTION.copyright}\n`);
    expect(license).toContain(`Attribution Phrase (not exceeding 10 words): ${ATTRIBUTION.phrase}\n`);
    expect(license).toContain(`Attribution URL: ${ATTRIBUTION.url}\n`);
    expect(license).toContain("Display of Attribution Information is required in Larger Works");
  });

  it("stays within the ten-word limit", () => {
    expect(ATTRIBUTION.phrase.split(/\s+/).filter((w) => /\w/.test(w)).length).toBeLessThanOrEqual(10);
  });

  it("is shown by the app shell from launch and declared in package metadata", () => {
    const app = read("Desktop/src/App.tsx");
    // On the loading screen, in the shell and in Explore Mode, so it is never absent.
    expect(app.split("<Credit />").length - 1).toBe(3);
    expect(JSON.parse(read("Desktop/package.json")).license).toBe("CPAL-1.0");
    expect(read("Desktop/src-tauri/Cargo.toml")).toContain('license = "CPAL-1.0"');
    expect(JSON.parse(read("Desktop/src-tauri/tauri.conf.json")).bundle.copyright).toContain(ATTRIBUTION.copyright);
  });
});
