import { PostError } from "./billing";
import type { Publish } from "./contracts";
import type { Attachment } from "./media";
import { api, facebook, json, linkedin, medium, receipt, threads, tiktok, x } from "./provider";

function extractMediumTitle(markdown: string): string {
  for (const rawLine of markdown.split(/\r?\n/)) {
    const trimmed = rawLine.trim();
    if (!trimmed) continue;
    const heading = trimmed.replace(/^#+\s*/, "").trim();
    if (heading) return heading;
  }
  return "Untitled Story";
}

const wait = () => new Promise((resolve) => setTimeout(resolve, 2000));
async function put(
  url: string,
  file: Attachment,
  domain: string,
  start = 0,
  end = file.size - 1,
  range = false,
) {
  const target = new URL(url);
  if (target.protocol !== "https:" || !(target.hostname === domain || target.hostname.endsWith("." + domain)))
    throw new Error("Invalid platform upload destination");
  const headers = new Headers({ "content-type": file.mime });
  if (range) headers.set("content-range", "bytes " + start + "-" + end + "/" + file.size);
  const response = await fetch(target, {
    method: "PUT",
    headers,
    redirect: "error",
    body: await file.bytes(start, end),
    signal: AbortSignal.timeout(120000),
  });
  if (!response.ok && response.status !== 308) throw new Error("Upload failed");
  return response;
}

async function linkedInMedia(p: Publish, files: Attachment[]) {
  const owner = p.accountID;
  const file = files[0];
  if (!file) return undefined;
  if (file.mime.startsWith("image/")) {
    const images = [];
    for (const image of files) {
      const { value } = await json(p, linkedin + "images?action=initializeUpload", {
        initializeUploadRequest: { owner },
      });
      await put(value.uploadUrl, image, "linkedin.com");
      images.push({ id: value.image });
    }
    return images.length > 1 ? { multiImage: { images } } : { media: images[0] };
  }
  const { value } = await json(p, linkedin + "videos?action=initializeUpload", {
    initializeUploadRequest: {
      owner,
      fileSizeBytes: file.size,
      uploadCaptions: false,
      uploadThumbnail: false,
    },
  });
  const uploadedPartIds = [];
  let offset = 0;
  for (const part of value.uploadInstructions) {
    const end = Math.min(part.lastByte, file.size - 1);
    if (part.firstByte !== offset || !Number.isInteger(end) || end < offset) throw new Error("Invalid range");
    const response = await put(part.uploadUrl, file, "linkedin.com", offset, end);
    const etag = response.headers.get("etag")?.replaceAll('"', "");
    if (!etag) throw new Error("Missing part receipt");
    uploadedPartIds.push(etag);
    offset = end + 1;
  }
  if (offset !== file.size) throw new Error("Incomplete upload");
  await api(p, linkedin + "videos?action=finalizeUpload", {
    finalizeUploadRequest: {
      video: value.video,
      uploadToken: value.uploadToken ?? "",
      uploadedPartIds,
    },
  });
  for (let i = 0; i < 45; i++) {
    const { status } = await json(p, linkedin + "videos/" + encodeURIComponent(value.video));
    if (status === "AVAILABLE") return { media: { id: value.video } };
    if (status === "PROCESSING_FAILED") break;
    await wait();
  }
  throw new Error("Video unavailable");
}

export async function publish(p: Publish, files: Attachment[]) {
  const file = files[0];
  const video = file?.mime.startsWith("video/");
  const owner = encodeURIComponent(p.accountID);
  const text = p.caption.trim();
  const isPublic = p.visibility === "public";
  // Only uncertainty after the final submission can mean an actual post was created.
  let submitted = false;
  try {
    switch (p.platform) {
      case "x": {
        const ids = [];
        for (const image of files) {
          const form = new FormData();
          form.set("media_category", "tweet_image");
          form.set("media", new Blob([await image.bytes()], { type: image.mime }), "image");
          const result = await json(p, x + "media/upload", form);
          const id = result.data?.id ?? result.media_id_string;
          if (!id) throw new Error("Missing media");
          ids.push(id);
        }
        submitted = true;
        const { data } = await json(p, x + "tweets", {
          text,
          media: ids.length ? { media_ids: ids } : undefined,
        });
        return receipt(data.id, "https://x.com/i/status/" + data.id);
      }
      case "linkedin": {
        const content = await linkedInMedia(p, files);
        submitted = true;
        const response = await api(p, linkedin + "posts", {
          author: p.accountID,
          commentary: text,
          visibility: isPublic ? "PUBLIC" : "CONNECTIONS",
          distribution: {
            feedDistribution: "MAIN_FEED",
            targetEntities: [],
            thirdPartyDistributionChannels: [],
          },
          lifecycleState: "PUBLISHED",
          isReshareDisabledByAuthor: false,
          content,
        });
        const urn = response.headers.get("x-restli-id") || "";
        return receipt(urn, "https://www.linkedin.com/feed/update/" + urn + "/");
      }
      case "facebook": {
        const path = !file ? "feed" : video ? "videos" : "photos";
        const form = new URLSearchParams();
        form.set(video ? "description" : "message", text);
        if (file) form.set(video ? "file_url" : "url", file.url);
        submitted = true;
        const result = await json(p, facebook + owner + "/" + path, form);
        const id = result.post_id || result.id;
        return receipt(id, "https://www.facebook.com/" + id);
      }
      case "instagram":
      case "threads": {
        const ig = p.platform === "instagram";
        const base = (ig ? facebook : threads) + owner + "/";
        const form = new URLSearchParams();
        form.set(ig ? "caption" : "text", text);
        if (!ig) form.set("media_type", !file ? "TEXT" : video ? "VIDEO" : "IMAGE");
        if (ig && video) form.set("media_type", "REELS");
        if (file) form.set(video ? "video_url" : "image_url", file.url);
        const container = await json(p, base + (ig ? "media" : "threads"), form);
        if (!container.id) throw new Error("Missing container");
        if (file) {
          for (let i = 0; ; i++) {
            const state = await json(
              p,
              (ig ? facebook : threads) +
                encodeURIComponent(container.id) +
                "?fields=" +
                (ig ? "status_code" : "status"),
            );
            const code = state.status_code ?? state.status;
            if (code === "FINISHED") break;
            if (i >= 44 || code !== "IN_PROGRESS") throw new Error("Media unavailable");
            await wait();
          }
        }
        submitted = true;
        const { id } = await json(
          p,
          base + (ig ? "media_publish" : "threads_publish"),
          new URLSearchParams({ creation_id: container.id }),
        );
        const post = await json(
          p,
          (ig ? facebook : threads) + encodeURIComponent(id) + "?fields=permalink",
        ).catch(() => null);
        return receipt(id, post?.permalink);
      }
      case "youtube": {
        const intro = p.description.trim() === text ? "" : p.description.trim();
        const snippet = {
          title: (p.title.trim() || text).slice(0, 100),
          description: [intro, text, p.hashtags.join(" ")].filter(Boolean).join("\n\n"),
          tags: p.hashtags.map((t) => t.replace(/^#/, "")).filter(Boolean),
        };
        const response = await api(
          p,
          "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status",
          {
            snippet,
            status: { privacyStatus: p.visibility === "followersOnly" ? "unlisted" : p.visibility },
          },
          { "X-Upload-Content-Type": file.mime, "X-Upload-Content-Length": String(file.size) },
        );
        const location = response.headers.get("location");
        if (!location) throw new Error("Missing upload URL");
        const chunk = 8 * 1024 * 1024;
        for (let start = 0; start < file.size; start += chunk) {
          const end = Math.min(start + chunk, file.size) - 1;
          submitted = end + 1 === file.size;
          const result = await put(location, file, "googleapis.com", start, end, true);
          if (submitted) {
            const { id } = await result.json();
            return receipt(id, "https://www.youtube.com/watch?v=" + id, "processing");
          }
          if (result.status !== 308) throw new Error("Incomplete upload");
        }
        throw new Error("Empty upload");
      }
      case "tiktok": {
        const chunk = Math.min(file.size, 10 * 1024 * 1024);
        const count = Math.floor(file.size / chunk);
        const { data } = await json(p, tiktok + "post/publish/video/init/", {
          post_info: { title: text, privacy_level: isPublic ? "PUBLIC_TO_EVERYONE" : "SELF_ONLY" },
          source_info: {
            source: "FILE_UPLOAD",
            video_size: file.size,
            chunk_size: chunk,
            total_chunk_count: count,
          },
        });
        for (let i = 0; i < count; i++) {
          submitted = i === count - 1;
          await put(
            data.upload_url,
            file,
            "tiktokapis.com",
            i * chunk,
            submitted ? file.size - 1 : (i + 1) * chunk - 1,
            true,
          );
        }
        return receipt(data.publish_id, undefined, "processing");
      }
      case "medium": {
        const title = (p.title.trim() || extractMediumTitle(text)).slice(0, 100);
        const content = text || `# ${title}`;
        const tags = p.hashtags
          .map((t) => t.replace(/^#+/, "").trim())
          .filter(Boolean)
          .map((t) => t.slice(0, 25))
          .slice(0, 5);
        const publishStatus =
          p.visibility === "public" ? "public" : p.visibility === "unlisted" ? "unlisted" : "draft";
        submitted = true;
        const { data } = await json(p, medium + "users/" + owner + "/posts", {
          title,
          contentFormat: "markdown",
          content,
          tags,
          publishStatus,
        });
        const confirmedStatus =
          data?.publishStatus === "public" ||
          data?.publishStatus === "unlisted" ||
          data?.publishStatus === "draft"
            ? data.publishStatus
            : publishStatus;
        const normalizedID = typeof data?.id === "string" ? data.id.trim().toLowerCase() : "";
        return {
          ...receipt(normalizedID, data?.url, "published"),
          publishStatus: confirmedStatus,
          accountID: p.accountID,
          publicationKey: p.key,
        };
      }
    }
  } catch (e) {
    if (e instanceof PostError) throw e;
    if (submitted)
      throw new PostError(409, "Acceptance uncertain. Verify on the platform before trying again.");
    throw new PostError(422, "Media upload failed. No post was submitted.");
  }
}
