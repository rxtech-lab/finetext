import { z } from "zod";
import { file, staged } from "./media";
import { PostError } from "./billing";
import { platforms } from "../oauth-platforms";

const accountID = z
  .string()
  .min(1)
  .max(256)
  .regex(/^[a-zA-Z0-9_:.@-]+$/);
const account = {
  platform: z.enum(["x", "threads", "facebook", "instagram", "linkedin", "youtube", "tiktok", "medium"]),
  accountID,
};
const key = z.uuid();
const nonNegativeInt = z
  .number()
  .refine((v) => typeof v === "number" && Number.isSafeInteger(v) && v >= 0, {
    message: "Expected a non-negative safe integer",
  });

export const manualMetricsSchema = z
  .strictObject({
    views: nonNegativeInt.optional(),
    reads: nonNegativeInt.optional(),
    claps: nonNegativeInt.optional(),
    comments: nonNegativeInt.optional(),
  })
  .refine((m) => Object.keys(m).length > 0, {
    message: "Provide at least one metric.",
  });
export type ManualMetrics = z.infer<typeof manualMetricsSchema>;

export const mediumArticleIDSchema = z
  .string()
  .trim()
  .transform((value) => value.toLowerCase())
  .pipe(z.string().regex(/^[0-9a-f]{8,16}$/));

export const medium2ArticleRequestSchema = z.strictObject({
  articleID: mediumArticleIDSchema,
});
export type Medium2ArticleRequest = z.infer<typeof medium2ArticleRequestSchema>;

export const medium2ArticleResponseSchema = z
  .object({
    id: z.string().min(1),
    claps: nonNegativeInt.nullable().optional(),
    responses_count: nonNegativeInt.nullable().optional(),
  })
  .strip();

export type Medium2Observation = {
  source: "medium2";
  capturedAt: number;
  metrics: {
    claps?: number;
    comments?: number;
  };
};

const post = {
  ...account,
  remoteID: z
    .string()
    .min(1)
    .max(256)
    .regex(/^[a-zA-Z0-9_:-]+$/),
  publishedAt: z.number().nonnegative(),
  postID: key,
};
const baseRequestSchema = z.discriminatedUnion("action", [
  z.strictObject({
    action: z.literal("beginOAuth"),
    platform: z.enum(platforms),
    grantPublishing: z.boolean(),
    grantAnalytics: z.boolean(),
  }),
  z.strictObject({
    action: z.literal("finishOAuth"),
    platform: z.enum(platforms),
    state: key,
    ticket: key,
    renewing: accountID.optional(),
    existing: z.array(accountID).max(1000),
  }),
  z.strictObject({ action: z.literal("disconnect"), platform: z.enum(platforms), accountID }),
  z.strictObject({
    action: z.literal("email"),
    platform: z.enum(["gmail", "outlook"]),
    accountID,
    to: z.array(z.email()).min(1).max(100),
    cc: z.array(z.email()).max(100),
    bcc: z.array(z.email()).max(100),
    subject: z
      .string()
      .min(1)
      .max(500)
      .regex(/^[^\r\n]+$/),
    body: z.string().trim().min(1).max(1000000),
  }),
  z.strictObject({ action: z.literal("wallet") }),
  z.strictObject({ action: z.literal("prices") }),
  z.strictObject({
    action: z.literal("trackingCapabilities"),
    platform: z.literal("medium"),
    postID: key.optional(),
    publicationKey: key.optional(),
    accountID: accountID.optional(),
    remoteID: z.string().max(256).optional(),
  }),
  z.strictObject({
    action: z.literal("record"),
    postID: key,
    key,
    platform: z.union([account.platform, z.literal("custom")]),
    value: nonNegativeInt.optional(),
    metrics: manualMetricsSchema.optional(),
  }),
  z.strictObject({
    action: z.literal("correctCount"),
    postID: key,
    key: key.optional(),
    platform: z.union([account.platform, z.literal("custom")]),
    capturedAtMS: nonNegativeInt,
    previous: z.union([nonNegativeInt, manualMetricsSchema]),
    value: nonNegativeInt.optional(),
    metrics: manualMetricsSchema.optional(),
  }),
  z.strictObject({ action: z.literal("checkout"), topupId: z.string().min(1).max(200) }),
  z.strictObject({ action: z.literal("upload"), file }),
  z.strictObject({ action: z.literal("history"), postID: key }),
  z.strictObject({ action: z.literal("pause"), postID: key }),
  z.strictObject({ action: z.literal("delete"), postID: key }),
  z.strictObject({
    action: z.literal("schedule"),
    ...post,
    expiresAt: z.number().positive().nullable(),
    expectedPrice: z.number().int().positive(),
    sixHourly: z.boolean(),
    maxRefreshes: z.number().int().positive().max(52),
    publicationKey: key.optional(),
    consent: z.boolean().optional(),
  }),
  z.strictObject({
    action: z.literal("analytics"),
    ...post,
    key,
    publicationKey: key.optional(),
    consent: z.boolean().optional(),
    expectedPrice: z.number().int().positive().optional(),
  }),
  z.strictObject({
    action: z.literal("status"),
    ...account,
    key,
    remoteID: z
      .string()
      .max(256)
      .regex(/^[a-zA-Z0-9_:-]*$/),
  }),
  z.strictObject({
    action: z.literal("publish"),
    ...account,
    key,
    title: z.string().max(10000),
    caption: z.string().max(50000),
    description: z.string().max(50000),
    hashtags: z.array(z.string().max(500)).max(100),
    visibility: z.enum(["public", "followersOnly", "private", "unlisted"]),
    media: z.array(staged).max(20),
  }),
]);

export const requestSchema = baseRequestSchema.superRefine((data, ctx) => {
  if (data.action === "record") {
    const hasValue = data.value !== undefined;
    const hasMetrics = data.metrics !== undefined;
    if (hasValue === hasMetrics) {
      ctx.addIssue({
        code: "custom",
        message: "Provide either value or metrics.",
      });
    }
  } else if (data.action === "correctCount") {
    const legacy = typeof data.previous === "number" && data.value !== undefined && data.metrics === undefined;
    const multi = typeof data.previous === "object" && data.metrics !== undefined && data.value === undefined;
    if (!legacy && !multi) {
      ctx.addIssue({
        code: "custom",
        message: "Match previous and replacement metric formats.",
      });
    }
  } else if (data.action === "analytics" && data.platform === "medium") {
    if (!data.publicationKey || data.consent !== true || data.expectedPrice === undefined) {
      ctx.addIssue({
        code: "custom",
        message: "Medium analytics requires publicationKey, consent, and expectedPrice.",
      });
    }
  } else if (data.action === "schedule" && data.platform === "medium") {
    if (!data.publicationKey || data.consent !== true) {
      ctx.addIssue({
        code: "custom",
        message: "Medium server tracking requires publicationKey and consent.",
      });
    }
  }
});
export type Operation = z.infer<typeof requestSchema>;
type Access = { token: string; handle: string };
export type Publish = Access & Extract<Operation, { action: "publish" }>;
export type ReadPost = Access & Extract<Operation, { action: "analytics" | "status" | "schedule" }>;

export function publicationKind(p: Extract<Operation, { action: "publish" }>) {
  const count = p.media.length;
  const videos = p.media.filter((m) => m.mime.startsWith("video/")).length;
  const kind = videos ? "video" : count ? "image" : "text";
  if (p.platform === "medium") {
    if (videos > 0) {
      throw new PostError(400, "Medium does not support video uploads. Remove video attachments before publishing.");
    }
    if (count > 0) {
      throw new PostError(400, "Medium direct publishing supports Markdown text and external HTTPS image links.");
    }
    if (!p.title.trim() && !p.caption.trim()) {
      throw new PostError(400, "Add a title or Markdown body before publishing to Medium.");
    }
    return "text";
  }
  const max = { x: 4, threads: 1, facebook: 1, instagram: 1, linkedin: 20, youtube: 1, tiktok: 1 };
  if (
    count > max[p.platform] ||
    (videos && (count !== 1 || p.platform === "x")) ||
    (["youtube", "tiktok"].includes(p.platform) && !videos) ||
    (p.platform === "instagram" && !count) ||
    (!count && !p.caption.trim()) ||
    (p.platform === "youtube" && !p.title.trim() && !p.caption.trim())
  )
    throw new PostError(400, "Choose compatible media and text for this platform.");
  if (p.platform === "tiktok" && process.env.TIKTOK_CONTENT_API_AUDITED !== "1")
    throw new PostError(400, "TikTok direct publishing requires audit approval.");
  if (["instagram", "facebook", "linkedin", "threads"].includes(p.platform) && !p.accountID)
    throw new PostError(400, "Reconnect this publishing account.");
  return kind;
}

export function interval(publishedAt: number, sixHourly = false) {
  const age = (Date.now() / 1000 - publishedAt) / 3600;
  return 3600 * (sixHourly ? 6 : age <= 24 ? 1 : age <= 168 ? 6 : age <= 720 ? 24 : 168);
}
