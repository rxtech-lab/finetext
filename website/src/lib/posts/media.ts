import { createHash, randomUUID } from "node:crypto";
import { S3Client, PutObjectCommand, GetObjectCommand, HeadObjectCommand } from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";
import { z } from "zod";
import { PostError, required } from "./billing";

export const file = z
  .object({
    mime: z.enum(["image/jpeg", "image/png", "image/gif", "video/mp4", "video/quicktime"]),
    size: z
      .number()
      .int()
      .positive()
      .max(1024 ** 3),
  })
  .strict()
  .refine((v) => !v.mime.startsWith("image/") || v.size <= 20 * 1024 ** 2);
export const staged = z
  .object({ id: z.uuid(), ...file.shape })
  .strict()
  .refine((v) => file.safeParse({ mime: v.mime, size: v.size }).success);
type Media = z.infer<typeof staged>;

function storage(user: string, id: string) {
  const account = required("R2_ACCOUNT_ID");
  if (!/^[a-f0-9]{32}$/i.test(account)) throw new PostError(503, "Invalid R2 account ID.");
  const client = new S3Client({
    endpoint: `https://${account}.r2.cloudflarestorage.com`,
    region: "auto",
    forcePathStyle: true,
    credentials: {
      accessKeyId: required("R2_ACCESS_KEY_ID"),
      secretAccessKey: required("R2_SECRET_ACCESS_KEY"),
    },
    requestChecksumCalculation: "WHEN_REQUIRED",
  });
  const owner = createHash("sha256").update(user).digest("hex");
  return { client, object: { Bucket: required("POST_MEDIA_BUCKET"), Key: "posts/" + owner + "/" + id } };
}

export async function upload(user: string, input: z.infer<typeof file>) {
  const id = randomUUID();
  const { client, object } = storage(user, id);
  const url = await getSignedUrl(
    client,
    new PutObjectCommand({
      ...object,
      ContentType: input.mime,
      ContentLength: input.size,
      IfNoneMatch: "*",
    }),
    { expiresIn: 900, signableHeaders: new Set(["content-type", "content-length", "if-none-match"]) },
  );
  return { id, url };
}

export async function loadMedia(user: string, item: Media) {
  const { client, object } = storage(user, item.id);
  const info = await client.send(new HeadObjectCommand(object));
  if (info.ContentLength !== item.size || info.ContentType !== item.mime)
    throw new PostError(400, "Upload does not match the selected media.");
  const command = new GetObjectCommand(object);
  return {
    ...item,
    url: await getSignedUrl(client, command, { expiresIn: 3600 }),
    async bytes(start = 0, end = item.size - 1) {
      const { Body } = await client.send(
        new GetObjectCommand({ ...object, Range: "bytes=" + start + "-" + end }),
      );
      if (!Body) throw new PostError(400, "Missing media.");
      return new Uint8Array(await Body.transformToByteArray());
    },
  };
}
export type Attachment = Awaited<ReturnType<typeof loadMedia>>;
