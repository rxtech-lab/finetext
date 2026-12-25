// MotionSwift fetches its WebAssembly renderer from a versioned path in public/.
import { copyAssets } from "@motionswift/wasm/assets";
import { fileURLToPath } from "node:url";

await copyAssets(fileURLToPath(new URL("../public", import.meta.url)));
