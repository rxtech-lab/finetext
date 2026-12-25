import { defineCloudflareConfig } from "@opennextjs/cloudflare";
import staticAssets from "@opennextjs/cloudflare/overrides/incremental-cache/static-assets-incremental-cache";

export default {
  ...defineCloudflareConfig({ incrementalCache: staticAssets }),
  // Run Next directly so the Workers build doesn't invoke itself.
  buildCommand: "bun run build:next",
};
