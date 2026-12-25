import { readFile } from "node:fs/promises";
import { database } from "../src/lib/posts/storage";

try {
  const db = database();
  try {
    await db.executeMultiple(await readFile(new URL("./posts.sql", import.meta.url), "utf8"));
    console.log("FineText Turso schema is ready.");
  } finally {
    db.close();
  }
} catch {
  console.error(
    "Could not set up Turso. Check TURSO_DATABASE_URL, TURSO_AUTH_TOKEN and database write access.",
  );
  process.exitCode = 1;
}
