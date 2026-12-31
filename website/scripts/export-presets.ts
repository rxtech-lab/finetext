// Writes the catalog bundled into the macOS app as the first-launch/offline fallback, and the
// website's copy, which adds the presets in website/presets-web.
// Run after editing either directory: `bun run presets:export`.
import { writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { buildPresetCatalog, buildWebPresetCatalog } from "../src/lib/presets";

const bundledCatalogPath = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "FineText", "Resources", "presets.json");
const catalog = buildPresetCatalog();
writeFileSync(bundledCatalogPath, JSON.stringify(catalog, null, 2) + "\n");
console.log(`Exported preset catalog ${catalog.version} to ${bundledCatalogPath}`);

const webCatalogPath = fileURLToPath(new URL("../src/lib/rewrite/presets.json", import.meta.url));
writeFileSync(webCatalogPath, JSON.stringify(buildWebPresetCatalog(), null, 2) + "\n");
console.log(`Exported the website's preset catalog to ${webCatalogPath}`);
