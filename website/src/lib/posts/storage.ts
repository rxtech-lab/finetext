import { createCipheriv, createDecipheriv, randomBytes } from "node:crypto";
import { createClient, type Client, type InValue } from "@libsql/client";
import { PostError, required } from "./billing";

let connection: Client | undefined;
export function database() {
  if (connection && !connection.closed) return connection;
  const url = required("TURSO_DATABASE_URL");
  if (url.startsWith("file:") && process.env.NODE_ENV !== "production") {
    return (connection = createClient({ url }));
  }
  if (!/^(libsql|https):\/\/[a-z0-9.-]+(:[0-9]+)?\/?$/i.test(url))
    throw new PostError(503, "Invalid Turso configuration.");
  return (connection = createClient({ url, authToken: required("TURSO_AUTH_TOKEN") }));
}

// Only static SQL fragments enter the statement. All interpolations are bound values.
export async function sql<T extends object = Record<string, string>>(
  parts: TemplateStringsArray,
  ...args: InValue[]
): Promise<T[]> {
  const { rows } = await database().execute({ sql: parts.join("?"), args });
  return rows as unknown as T[];
}

function encryptionKey() {
  const key = Buffer.from(required("POST_TRACKING_KEY"), "base64");
  if (key.length !== 32) throw new PostError(503, "Server encryption is unavailable.");
  return key;
}
export function seal(owner: string, recordKey: string, input: object) {
  const iv = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", encryptionKey(), iv);
  cipher.setAAD(Buffer.from(JSON.stringify([owner, recordKey])));
  // Workers requires bytes or an explicit input encoding for Cipheriv.update.
  const data = Buffer.concat([cipher.update(Buffer.from(JSON.stringify(input), "utf8")), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), data]).toString("base64");
}
export function unseal<T>(owner: string, recordKey: string, encoded: string) {
  const data = Buffer.from(encoded, "base64");
  const decipher = createDecipheriv("aes-256-gcm", encryptionKey(), data.subarray(0, 12));
  decipher.setAuthTag(data.subarray(12, 28));
  decipher.setAAD(Buffer.from(JSON.stringify([owner, recordKey])));
  const value = Buffer.concat([decipher.update(data.subarray(28)), decipher.final()]);
  return JSON.parse(value.toString()) as T;
}
