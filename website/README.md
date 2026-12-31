# FineText website

A Next.js App Router landing page with Material UI, built and managed with Bun.

```sh
cd website
bun install --frozen-lockfile
bun run dev
```

Open http://localhost:3000. For production: `bun run build` then `bun run start`.
Deploy as a Next.js project with **website** as the root directory (for example on Vercel). No static export: GitHub release discovery needs a server. No API key is required for public releases. Optionally set `GITHUB_TOKEN` server-side to increase GitHub rate limits; never use a `NEXT_PUBLIC_` token.

## Cloudflare Workers

Use `/website` as the build root, `bun run build` as the build command and
`npx wrangler deploy` as the deploy command. Workers Builds sets `WORKERS_CI`,
which selects OpenNext. Other environments use the standard Next.js build.

Keep the Worker name and `WORKER_SELF_REFERENCE` service in `wrangler.jsonc`
identical. The Worker is named `finetext`, while the npm package is
`finetext-website`. Runtime variables and secrets stay in the Cloudflare dashboard.

For branch builds, use `npx wrangler preview`. The build stages the prerendered
pages and preset catalog with the static assets because Wrangler previews skip
OpenNext’s deploy step. The preview block binds Images and leaves production
services and credentials out of the preview configuration.

To check the bundle locally without uploading it, run these commands from `website/`.

```sh
bun install --frozen-lockfile
WORKERS_CI=1 bun run build
node --test tests/worker-auth.integration.mjs
npx wrangler deploy --dry-run
```

## Languages

Localized routes: `/en`, `/zh-CN`, `/zh-TW`, `/zh-HK`. `/` redirects using the saved `finetext-locale` cookie, then the browser’s weighted `Accept-Language` header, then English. Explicit locale URLs always win. The language dialog stores an explicit choice for one year. Translation copy lives in `src/lib/messages.ts`.

## Downloads

The localized landing pages are statically prerendered with the latest release found at build time, then refresh in the background from `GET /api/release` so initial HTML stays fast while new releases appear without redeploying. `GET /api/release` caches successful lookups briefly (5 minutes in-process and at the CDN with stale-while-revalidate) and never caches failed lookups. An invalid or restricted optional `GITHUB_TOKEN` falls back to the public API. If the API fails or returns no downloadable release, the server reads GitHub’s latest release page and its lazy-loaded asset list to recover the direct DMG link. Page fallback shows the version without inventing an exact file size. It selects the newest stable, published release with an uploaded `FineText.dmg`, matching the macOS CI workflow. A release whose build is still pending is skipped in favor of the last downloadable release. The download button links directly to the GitHub asset; the app server never proxies the binary. Empty releases, timeouts, API errors, and rate limits render a localized GitHub fallback instead of a broken download. The current build requires Apple silicon and macOS 26+.

The icon is composed from the existing Icon Composer SVG layers.

## Home page motion

The feature section follows one draft through six chapters. Each chapter is a localized illustration, not an app screenshot. [MotionSwift](https://www.motionswift.dev) draws it live in the browser with `@motionswift/wasm`.

- `src/lib/motion/scenes.ts` holds the scenes. Each one is a function of time that returns MotionSwift layers through the helpers in `painter.ts`. Coordinates use a 600 × 560 stage. `still` is the moment shown when motion is paused or reduced.
- `src/components/motion-stage.tsx` submits each frame as a project revision. Layers that share a `magicId` glide between chapters. The renderer loads as the section approaches the viewport and stops drawing offscreen or when nothing changes. If it can't load, the panorama and text remain.
- Text inside the scenes lives under `motion` in `src/lib/messages.ts`. Check line lengths in every locale after editing it.
- `scripts/copy-motion-assets.mjs` copies the renderer to `public/motionswift/` before `bun run dev` and `bun run build`. The folder is ignored by Git. Keep the package version exact, because the scenes use a `clipRect` layer field that its types don't declare.

Scroll effects use CSS scroll timelines at the end of `home.css`. Browsers without them, and visitors who prefer reduced motion, get the finished layout.

## Online rewriter

The field at the bottom of the landing page sends a draft to `POST /api/rewrite` and plays the reply in a full-screen page. Old `/playground` links redirect to the landing page.

- `src/lib/rewrite/loop.ts` rewrites with the chosen preset, then translates the draft to Japanese and back for up to three rounds. It stops at an AI score of 20 and keeps the best draft, like the Mac app. Proofreading and Cantonese skip the rounds.
- `src/lib/rewrite/models.ts` holds the models. AI Gateway runs `openai/gpt-6-luna` for the rewrite, `tencent/hy-mt2-pro` for translation and `openai/gpt-6-luna-decisions` for the score. The gateway lists no zero-retention or no-training guarantee for the translation model. Set `REWRITE_TRANSLATION_MODEL` to use another one.
- `src/lib/rewrite/quota.ts` counts 10 free rewrites per browser in the `provider_usage` table. More than 15 free rewrites a day or 5 a minute from one network ask for a Turnstile check. Without Turnstile keys those free requests are refused. One network gets at most 60 free rewrites a day.
- For signed-in visitors, the server checks `GET /api/v1/subscriptions` before reserving a free rewrite. Active and trialing paid plans use Flowcy's `/api/v1/agent/chat` for rewrites and translations, including the first rewrite. An exhausted plan or unavailable subscription service never falls back to free quota. Scoring still uses FineText's gateway account.
- The results page can start a new draft or open the account dialog. Its collapsible history sidebar shows the last 20 completed rewrites in this tab. On narrow screens the History button opens the same list in a drawer. History includes the input, result, preset and scores. It clears on sign-out or when the visitor clears it. Opening a saved rewrite makes no model request.
- Pasted images appear as thumbnails and never leave the browser.

Setup:

From `website/`, check that `TURSO_DATABASE_URL` points to the intended database and `TURSO_AUTH_TOKEN` has write access. Run `bun run db:setup` once per database. It creates missing tables and indexes without resetting existing quotas. If the server logs `no such table: provider_usage`, run the same command against the database used by the website and retry the rewrite.

1. On Vercel, AI Gateway uses OIDC and needs no key. On Cloudflare Workers, set the `AI_GATEWAY_API_KEY` secret.
2. Register `https://finetext.app/api/auth/callback` and `http://localhost:3000/api/auth/callback` as redirect addresses of the `FLOWCY_OAUTH_CLIENT_ID` client in rxlab-auth. Set `FLOWCY_OAUTH_CLIENT_SECRET` only for a confidential client.
3. Create a Turnstile widget for the domain and set `TURNSTILE_SITE_KEY` and `TURNSTILE_SECRET_KEY`.

`TURSO_DATABASE_URL`, `TURSO_AUTH_TOKEN` and `POST_TRACKING_KEY` are shared with publishing. The key also encrypts the session cookie, so replacing it signs visitors out.

## Tutorials

`/[locale]/tutorials` is the tutorial hub. Each guide has its own page, an accessible screenshot zoom dialog, and topic navigation through the sidebar. The language picker preserves the current guide. Tutorial copy lives in `src/lib/tutorials.ts`.

All tutorial images are local WebP assets in `public/tutorials/`. The Hugging Face browser, local-model list, provider editor, and Humanizer were captured from the installed Mac app. Flowcy and the rewrite example are clearly labeled interface illustrations based on branch source; they do not claim a successful authenticated request. Regenerate those illustrations from `website/` with `node scripts/tutorials/generate-assets.mjs`. The branch build could not expose a usable app window during capture. Replace the illustrated assets with native captures when that build is available, and update their captions. Screenshots use English app controls in every locale.

## Checks

```sh
bun run typecheck
bun run test
bun run build
bunx playwright install chromium
bun run test:e2e
```

Alternatively, use an installed Chrome browser with `PLAYWRIGHT_CHANNEL=chrome bun run test:e2e`.

Playwright launches a local dev server on port 3100. Set `PLAYWRIGHT_PORT=3000` to reuse an existing server on port 3000. Tutorial tests cover all 20 localized guide pages, WebP loading, mobile overflow, guide navigation, image dialog focus/Escape, and language switching within a guide. Tests cover locale negotiation, persistence, translated content, the language dialog, responsive layout, and both download/fallback behavior. Unit tests cover release selection and language matching.

## Publishing and analytics

The native apps call `POST /api/posts` on localhost port 3000 in Debug and finetext.app in Release. FineText verifies the signed RxLab access token and its OAuth client against `FLOWCY_OAUTH_CLIENT_ID`. The authenticated subject owns the balance, receipts, uploads and analytics. Never expose the secret key or database URL to the app.

### Setup

1. Fill in `website/.env` locally using [the server template](.env.example). Supply production values through the deployment secret store. Keep `FLOWCY_OAUTH_CLIENT_ID` consistent with the native build. The server does not inherit the repository root file.
2. Set `TURSO_DATABASE_URL` to your private Turso database URL (`libsql://…`) and `TURSO_AUTH_TOKEN` to a database-scoped write token. From `website/`, run `bun run db:setup` once per database. This creates the OAuth sessions, connected accounts, receipts and tracking tables with their indexes. Re-running it preserves existing data. Keep development and production databases and encryption keys separate.
3. Configure a whole-number `points` balance unit and active eligible top-ups in the FineText RxSubscription project. Set `RXSUBSCRIPTION_SECRET_KEY` to its server key for the intended environment. The API uses catalog.read, checkout.create, balances.read, balances.reserve, balances.reservations.settle and balances.reservations.release. Test with a sandbox key before switching to live billing. Hosted checkout handles payment. Only a new balance read confirms credit.
4. For image and video posts, create a private Cloudflare R2 bucket and set `POST_MEDIA_BUCKET` and `R2_ACCOUNT_ID`. Leave public access disabled and expire objects under `posts/` after one day. Create an R2 token with Object Read & Write limited to that bucket. Store its S3-compatible access key ID and secret in `R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY` on the server. FineText uses the R2 endpoint with region `auto`. Native clients upload directly using 15-minute signed PUT URLs with signed length, type and If-None-Match headers. Providers receive short-lived signed GET URLs or byte ranges. Text-only posts, analytics and OAuth work without R2.
5. Generate a separate 32-byte key with `openssl rand -base64 32` for `POST_TRACKING_KEY` and a random `CRON_SECRET`. The Vercel cron in `vercel.json` calls `GET /api/posts` every ten minutes with the cron bearer token. It handles up to 20 due posts and 50 outstanding settlements per run. Monitor backlog before increasing traffic. Keep the encryption key stable across deployments. Replacing it without re-encrypting records requires new account authorizations and schedules.

### Connected accounts

Deploy the website and apply the database migration before updating the apps. Register each provider's exact HTTPS web callback at `https://finetext.app/api/oauth/<platform>/callback`. The supported paths use `x`, `youtube`, `gmail`, `outlook`, `threads`, `instagram`, `facebook`, `linkedin`, `tiktok` and `medium`. Use Google web application clients for YouTube and Gmail, a Microsoft web registration for Outlook and OAuth 2.0 credentials for X. Instagram and Facebook share the Meta credentials. Medium OAuth (`MEDIUM_CLIENT_ID`, `MEDIUM_CLIENT_SECRET`) covers profile and Markdown publishing; optional public Claps and Responses polling uses the server-only RapidAPI `medium2` subscription (`MEDIUM_ANALYTICS_ENABLED=1`, `MEDIUM_RAPIDAPI_KEY`, `MEDIUM_RAPIDAPI_HOST=medium2.p.rapidapi.com`) and never receives Medium OAuth tokens. See [.env.example](.env.example) for the variable names. Local development uses `http://localhost:3000` for callbacks. Set `OAUTH_BROKER_PUBLIC_ORIGIN` to a reachable origin pointing at the same deployment and database if a provider requires HTTPS.

The signed-in app calls `beginOAuth` and opens the returned provider URL. Authorization sessions expire after ten minutes. The callback redirects to the native sign-in session with a two-minute single-use ticket. Only the same authenticated subject can redeem it through `finishOAuth`. The server stores provider access and refresh tokens encrypted per user and account, rotating them on demand. The client receives account metadata. Publishing, tracking, Gmail and Microsoft Graph delivery use the authenticated owner's connection. The server processes mail content for delivery without persisting the message. Disconnect deletes the grant and associated schedules on the server.

Upgrade clients together. The previous public start, exchange and refresh endpoints are retired. Existing local accounts need **Renew** once. The new Turso database starts empty. Old device tokens and legacy schedules are never imported. Users can enable tracking again after renewal. Existing device history remains available.

### Behavior and verification

The default point costs per destination are 3 for text, 5 for images and 10 for video. One analytics refresh for one post costs 1 point. Set the four POST_POINTS variables to positive whole numbers to change the rates. Status checks, manual counts, browser handoffs and exports are free. The server reserves before provider work and settles on accepted publication (including processing) or a measured snapshot. Errors release the hold. Ambiguous submissions require verification. The operation UUID is scoped to the authenticated user. The server persists receipts before settlement and retries pending settlements with the same key. Holds expire after an hour, so investigate persistent billing outages promptly.

Opt-in schedules reference a connected account for at most seven days, bounded by the post's tracking window and selected count. A rate change, insufficient balance, expired access or a missing post ends the schedule. Pausing or disconnecting stops future collection. An already running request may finish. Existing device history remains on the device. New observations are mirrored locally when opening Insights or the post. Manual counts require a FineText sign-in in normal sessions. Demo sessions remain offline.

Run `bun run typecheck`, `bun test src/lib/*.test.ts` and `bun run build`. Run `bun test ./tests/rewrite-access.integration.mjs` separately to verify subscription routing with simulated billing and an in-memory database. Run `bun run test:posts` for the integration suite. It uses in-memory libSQL with mocked billing, email and social providers. It never connects to the configured Turso database.
