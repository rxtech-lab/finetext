import { PostError } from "./billing";
import {
  medium2ArticleRequestSchema,
  medium2ArticleResponseSchema,
  type Medium2ArticleRequest,
  type Medium2Observation,
  type Publish,
  type ReadPost,
} from "./contracts";

export const facebook = "https://graph.facebook.com/v21.0/";
export const threads = "https://graph.threads.net/v1.0/";
export const linkedin = "https://api.linkedin.com/rest/";
export const tiktok = "https://open.tiktokapis.com/v2/";
export const youtube = "https://www.googleapis.com/youtube/v3/videos?part=";
export const x = "https://api.x.com/2/";
export const medium = "https://api.medium.com/v1/";
export const MEDIUM2_HOST = "medium2.p.rapidapi.com";

export async function api(p: Publish | ReadPost, url: string, body?: object, extra?: Record<string, string>) {
  const headers = new Headers(extra);
  headers.set("Authorization", "Bearer " + p.token);
  if (p.platform === "linkedin") {
    headers.set("LinkedIn-Version", "202611");
    headers.set("X-Restli-Protocol-Version", "2.0.0");
  }
  const form = body instanceof FormData || body instanceof URLSearchParams;
  if (body && !form) headers.set("Content-Type", "application/json");
  const r = await fetch(url, {
    signal: AbortSignal.timeout(30000),
    redirect: "error",
    cache: "no-store",
    headers,
    method: body ? "POST" : "GET",
    body: form ? body : body ? JSON.stringify(body) : undefined,
  });
  if (r.status === 401 || r.status === 403)
    throw new PostError(403, "Reconnect this platform and check its permissions.");
  if (r.status === 404) throw new PostError(404, "The platform could not find this post.");
  if (r.status >= 500 || r.status === 408) throw new Error("Platform response uncertain");
  if (!r.ok)
    throw new PostError(422, "The platform rejected this request. Check your content and permissions.");
  return r;
}

export async function json(p: Publish | ReadPost, url: string, body?: object) {
  const result = await (await api(p, url, body)).json();
  if (p.platform === "tiktok" && result.error?.code && result.error.code !== "ok")
    throw new PostError(422, "TikTok declined this operation.");
  return result;
}

export function receipt(id: string, url?: string, state = "published") {
  if (typeof id !== "string" || !id) throw new Error("Missing receipt");
  return { state, remotePostID: id, remotePostURL: url };
}

export async function status(p: Extract<ReadPost, { action: "status" }>) {
  const id = p.remoteID;
  const encoded = encodeURIComponent(id);
  if (!id) throw new PostError(409, "Check the platform before resubmitting.");
  switch (p.platform) {
    case "x":
      await json(p, x + "tweets/" + encoded);
      return receipt(id, "https://x.com/i/status/" + id);
    case "linkedin":
      await json(p, linkedin + "posts/" + encoded);
      return receipt(id, "https://www.linkedin.com/feed/update/" + id + "/");
    case "facebook":
      return receipt(id, (await json(p, facebook + encoded + "?fields=id,permalink_url")).permalink_url);
    case "threads":
      return receipt(id, (await json(p, threads + encoded + "?fields=id,permalink")).permalink);
    case "instagram":
      return receipt(id, (await json(p, facebook + encoded + "?fields=id,permalink")).permalink);
    case "youtube": {
      const item = (await json(p, youtube + "status,processingDetails&id=" + encoded)).items?.[0];
      if (!item) throw new PostError(404, "Video unavailable.");
      if (["failed", "rejected", "deleted"].includes(item.status?.uploadStatus))
        return { state: "rejected", errorMessage: "YouTube rejected the video." };
      return receipt(
        id,
        "https://www.youtube.com/watch?v=" + id,
        item.status?.uploadStatus === "processed" ? "published" : "processing",
      );
    }
    case "tiktok": {
      const { data } = await json(p, tiktok + "post/publish/status/fetch/", { publish_id: id });
      if (data.status === "FAILED") return { state: "rejected", errorMessage: "TikTok rejected the video." };
      const video = data.publicaly_available_post_id?.[0] ?? data.publicly_available_post_id?.[0];
      if (data.status !== "PUBLISH_COMPLETE" || !video) return receipt(id, undefined, "processing");
      return receipt(
        String(video),
        "https://www.tiktok.com/@" + encodeURIComponent(p.handle.replace(/^@/, "")) + "/video/" + video,
      );
    }
    case "medium":
      throw new PostError(409, "Check your Medium profile or drafts before resubmitting.");
  }
}

export function medium2ProviderConfig(): { key: string; host: typeof MEDIUM2_HOST } {
  if (process.env.MEDIUM_ANALYTICS_ENABLED !== "1") {
    throw new PostError(422, "Medium does not provide an official analytics API. Log stats manually in Published.");
  }
  const configuredHost = process.env.MEDIUM_RAPIDAPI_HOST?.trim() || MEDIUM2_HOST;
  if (configuredHost !== MEDIUM2_HOST) {
    throw new PostError(503, "Medium analytics provider is temporarily unavailable.");
  }
  const key = process.env.MEDIUM_RAPIDAPI_KEY?.trim();
  if (!key) {
    throw new PostError(503, "Medium analytics provider is temporarily unavailable.");
  }
  return { key, host: MEDIUM2_HOST };
}

function parseRetryAfterSeconds(headers: Headers): number | undefined {
  const retryAfter = headers.get("retry-after")?.trim();
  if (retryAfter) {
    if (/^\d+$/.test(retryAfter)) {
      return Math.max(1, Number(retryAfter));
    }
    const at = Date.parse(retryAfter);
    if (Number.isFinite(at)) {
      return Math.max(1, Math.ceil((at - Date.now()) / 1000));
    }
  }
  const reset = headers.get("x-ratelimit-requests-reset")?.trim();
  if (reset && /^\d+$/.test(reset)) {
    const val = Number(reset);
    if (val > 1_000_000_000) {
      return Math.max(1, Math.ceil(val - Date.now() / 1000));
    }
    return Math.max(1, val);
  }
  return undefined;
}

/**
 * Isolated RapidAPI medium2 fetcher. Strictly pinned to medium2.p.rapidapi.com,
 * accepts no OAuth credentials, and never sends an Authorization header.
 */
async function rapidApiFetch(articleID: string): Promise<Response> {
  const { key, host } = medium2ProviderConfig();
  const url = `https://${host}/article/${encodeURIComponent(articleID)}`;
  try {
    return await fetch(url, {
      method: "GET",
      redirect: "error",
      cache: "no-store",
      signal: AbortSignal.timeout(15000),
      headers: {
        "X-RapidAPI-Key": key,
        "X-RapidAPI-Host": host,
      },
    });
  } catch {
    throw new PostError(503, "Medium analytics provider is temporarily unavailable.");
  }
}

export async function readMedium2Article(input: Medium2ArticleRequest): Promise<Medium2Observation> {
  const parsedRequest = medium2ArticleRequestSchema.safeParse(input);
  if (!parsedRequest.success) {
    throw new PostError(422, "Public Medium stats aren't available for this story.");
  }
  const id = parsedRequest.data.articleID;
  const response = await rapidApiFetch(id);
  const retryAfterSeconds = parseRetryAfterSeconds(response.headers);

  if (
    response.status === 401 ||
    response.status === 403 ||
    response.status === 429 ||
    response.status === 408 ||
    response.status >= 500
  ) {
    throw new PostError(503, "Medium analytics provider is temporarily unavailable.", {
      retryAfterSeconds,
      quotaExhausted: response.status === 429,
    });
  }
  if (response.status === 404) {
    throw new PostError(
      422,
      "Public Medium stats aren't available for this story yet (newly published, draft, or unlisted stories cannot be fetched automatically).",
    );
  }

  let raw: unknown;
  try {
    const text = await response.text();
    raw = JSON.parse(text);
  } catch {
    throw new PostError(503, "Medium analytics provider is temporarily unavailable.");
  }

  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    throw new PostError(502, "Medium analytics provider returned an unexpected response.");
  }

  if ("error" in raw || "message" in raw) {
    throw new PostError(
      422,
      "Public Medium stats aren't available for this story yet (newly published, draft, or unlisted stories cannot be fetched automatically).",
    );
  }

  if (!response.ok) {
    throw new PostError(503, "Medium analytics provider is temporarily unavailable.");
  }

  const parsed = medium2ArticleResponseSchema.safeParse(raw);
  if (!parsed.success || parsed.data.id.trim().toLowerCase() !== id) {
    throw new PostError(502, "Medium analytics provider returned an unexpected response.");
  }

  const metrics: { claps?: number; comments?: number } = {};
  if (typeof parsed.data.claps === "number") {
    metrics.claps = parsed.data.claps;
  }
  if (typeof parsed.data.responses_count === "number") {
    metrics.comments = parsed.data.responses_count;
  }
  if (Object.keys(metrics).length === 0) {
    throw new PostError(
      422,
      "Public Medium stats aren't available for this story yet (newly published, draft, or unlisted stories cannot be fetched automatically).",
    );
  }

  return {
    source: "medium2",
    capturedAt: Date.now() / 1000,
    metrics,
  };
}

type Metrics = Record<string, unknown>;
async function read(p: ReadPost & { publishedAt: number }): Promise<Metrics> {
  const id = encodeURIComponent(p.remoteID);
  switch (p.platform) {
    case "x": {
      const { data } = await json(
        p,
        x + "tweets/" + id + "?tweet.fields=public_metrics,non_public_metrics,organic_metrics",
      );
      const m = data.public_metrics;
      return {
        impressions:
          data.non_public_metrics?.impression_count ??
          data.organic_metrics?.impression_count ??
          m?.impression_count,
        likes: m?.like_count,
        replies: m?.reply_count,
        reposts: m?.retweet_count,
        quotes: m?.quote_count,
        saves: m?.bookmark_count,
      };
    }
    case "threads":
    case "instagram": {
      const ig = p.platform === "instagram";
      const names = ig
        ? ["views", "reach", "likes", "comments", "shares", "saved"]
        : ["views", "likes", "replies", "reposts", "quotes"];
      const result: Metrics = {};
      try {
        const { data } = await json(
          p,
          (ig ? facebook : threads) + id + "/insights?metric=" + names.join(","),
        );
        for (const item of data)
          if (names.includes(item.name))
            result[item.name === "saved" ? "saves" : item.name] =
              item.values?.[0]?.value ?? item.total_value?.value;
      } catch (e) {
        if (!ig || !(e instanceof PostError) || e.status !== 422) throw e;
        const basic = await json(p, facebook + id + "?fields=like_count,comments_count");
        return { likes: basic.like_count, comments: basic.comments_count };
      }
      return result;
    }
    case "facebook": {
      const basic = await json(
        p,
        facebook + id + "?fields=reactions.summary(total_count),comments.summary(total_count),shares",
      );
      const insight = await json(p, facebook + id + "/insights?metric=post_impressions_unique").catch(
        () => null,
      );
      return {
        reach: insight?.data?.[0]?.values?.[0]?.value,
        comments: basic.comments?.summary?.total_count,
        reactions: basic.reactions?.summary?.total_count,
        shares: basic.shares?.count,
      };
    }
    case "linkedin": {
      const fields = {
        impressions: "IMPRESSION",
        reactions: "REACTION",
        comments: "COMMENT",
        reposts: "RESHARE",
      };
      return Object.fromEntries(
        await Promise.all(
          Object.entries(fields).map(async ([key, type]) => {
            const result = await json(
              p,
              linkedin + "memberCreatorPostAnalytics?q=entity&entity=(share:" + id + ")&queryType=" + type,
            );
            return [key, result.elements?.[0]?.count];
          }),
        ),
      );
    }
    case "youtube": {
      const video = (await json(p, youtube + "statistics,status&id=" + id)).items?.[0];
      if (!video) throw new PostError(404, "Video unavailable.");
      const query = new URLSearchParams({
        ids: "channel==MINE",
        filters: "video==" + p.remoteID,
        metrics: "estimatedMinutesWatched",
        startDate: new Date(p.publishedAt * 1000).toISOString().slice(0, 10),
        endDate: new Date().toISOString().slice(0, 10),
      });
      const report = await json(p, "https://youtubeanalytics.googleapis.com/v2/reports?" + query).catch(
        () => null,
      );
      const stats = video.statistics;
      return {
        views: stats?.viewCount,
        likes: stats?.likeCount,
        comments: stats?.commentCount,
        watchTimeSeconds: Math.round(report?.rows?.[0]?.[0] * 60),
      };
    }
    case "tiktok": {
      const { data } = await json(
        p,
        tiktok + "video/query/?fields=id,view_count,like_count,comment_count,share_count",
        { filters: { video_ids: [p.remoteID] } },
      );
      const v = data.videos?.[0];
      if (!v) throw new PostError(404, "Video unavailable.");
      return { views: v.view_count, likes: v.like_count, comments: v.comment_count, shares: v.share_count };
    }
    case "medium": {
      const observation = await readMedium2Article({ articleID: p.remoteID });
      return observation.metrics;
    }
  }
}

export async function analytics(p: ReadPost & { publishedAt: number }) {
  const data = await read(p);
  const metrics: Record<string, number> = {};
  for (const [key, value] of Object.entries(data)) {
    if (value != null && Number.isSafeInteger(Number(value)) && Number(value) >= 0)
      metrics[key] = Number(value);
  }
  if (!Object.keys(metrics).length) throw new PostError(422, "No metrics available yet.");
  return { metrics, capturedAt: Date.now() / 1000 };
}
