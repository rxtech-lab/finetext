# FineText

![FineText illustration: one draft becomes polished writing, translations, and an image](docs/images/finetext-overview.png)

FineText is a native Mac menu bar app for polishing your words and creating visuals alongside them.

- **Rewrite** drafts for X, Reddit, LinkedIn, blog posts, and messages. Choose a tone or save your own reusable platform instructions.
- **Translate** original text or rewrites into multiple languages, with local TranslateGemma support.
- **Create images** with your choice of aspect ratio, art direction, and transparent backgrounds.
- **Choose your models:** connect an OpenAI-compatible provider, use your Codex or Claude Code setup, or download a local text model.

**[Visit finetext.app for downloads and more information →](https://finetext.app)**

## Tour and new features

Choose **Help → Replay FineText Tour** or **Help → What’s New in FineText** to reopen either sheet. Both are also in the **…** menu of the menu bar popover. After an update, FineText shows each new feature card once.

To announce a feature, append a card with a unique `slug` to `WhatsNewFeature.all` and add its text to every `Localizable.strings` file. Preview the sheets with `-FineTextDemo -FineTextWhatsNew` or `-FineTextDemo -FineTextWelcome`.

## Video captions on Mac

**Generate Video** saves a movie and matching WebVTT and SRT files by default. Captions stay separate from the picture. FineText uses narration timing when available and estimates cue times from the script otherwise. Review timing before publishing.

Open **Result** to reveal or save either file. **Save to Desktop** in Composer copies the movie and its captions together. To export captions again without regenerating the video, add **Export Captions** directly after **Generate Video** or **Translate Video Project** and choose WebVTT, SRT, or both.

## Notifications

FineText sends a notification when a video, a music track or a flow finishes, fails or needs review. In a flow, a video or music step reports on its own if other steps are still running, then the flow's notification replaces it. Nothing is sent when you stop the work yourself. Click a notification to open its flow or draft. FineText asks for permission the first time you start one of these. Change it later in **System Settings → Notifications**. On iPhone and iPad, flows send the same notifications.

## Writing checks

Choose **Drafts → Check Writing** for one draft or **Flows → Add Step → Text** to reuse a check. Choose a text model in the sheet or step inspector. The model receives the draft and any retrieved excerpts.

- **Grammar Fix** suggests changes to spelling, grammar and punctuation.
- **Web Check** compares claims with search excerpts. **News Check** asks for recent reporting and checks event dates. Flowcy does not enforce a date filter.
- **Source Page Check** reads up to five public HTTPS pages linked in the draft, added in the sheet or step instructions, or found by an earlier step. It uses the first 8,000 characters of extracted text per page. Use direct links because redirects, sign-ins and JavaScript rendering are unavailable.
- **Reference Check** compares citations and quotations with linked pages and searches for named references when signed in to Flowcy.

Sign in to **Flowcy** from the check sheet, step inspector or **Settings → Flowcy**. Web Check, News Check, Reference Check and Find References send up to three short model-generated queries per check to `POST /api/v1/search`, even when you use a local text model. Each accepted query uses one unit of your Flowcy Web Search allowance and requests up to five results. Grammar Fix, Source Page Check and Fact Check use no searches. Fact Check evaluates evidence from earlier steps.

Select a highlighted correction to inspect the explanation, choose an alternative or keep the original. Orange marks flag claims for manual review. Check the quoted passages and links before accepting factual changes. **Apply to Draft** updates the original text. In a flow, **Approve & Continue** passes plain text to later steps and leaves the original draft intact.

## References, versions and self-improving flows

- **References** keep a draft's sources. Select text and click the quotation mark in the toolbar to link it to one. Click a linked passage or a reference in the list to preview its title, quote and note. **Open Source** opens the page in your browser.
- In **Composer**, turn on **Include References** to append a numbered list of all saved titles and available web addresses to that post. Quotes and notes stay private. Use **Update from Draft** to refresh the list after a change. Turning the option off leaves links in the caption intact.
- In **References**, right-click a source (touch and hold on iPhone or iPad) and choose **Check Reference**, or choose **Check All** to check every saved source. Each check sends the source title, its quote and the sentences citing it to the text model. Notes are excluded. Web citations are checked against their own public HTTPS page. Sources without a URL use up to three Flowcy searches each when signed in. Expand a result to inspect the evidence. Results stay in the sheet and checks leave the draft unchanged.
- **Ask** (⌘J) queues an edit for the selected text in the assistant, such as finding references or rewriting. Send the queue when you're ready. Each reply shows its changes as a diff with Undo.
- **Version History**, in the draft's menu, lists every change made by the assistant or a flow. Restoring a version adds a new one.
- **Previous chats** are saved in the assistant window.
- **Update Draft** saves a flow's text to the input draft, a chosen draft or a new one. **Loop** repeats the writing, check, review and Update Draft steps before it for 2 to 10 passes. With a goal, a model checks each pass and tells the next one what to improve. Each pass uses your models again.
- **Compose Post** sends a platform's text and media to Composer. Only these steps create posts, so a platform card without one adds nothing. Choose **Add Compose Post** on the card, then its title, text and media. When a card makes several videos, images or captions, add a step after each. Adding one never reruns the steps before it. Flows saved before this change need the step on each card that should post. Posts already in Composer stay there until you delete them.
- After editing a flow, ask the assistant to **fill missing Composer posts from the previous run**. It can inspect local runs and apply all or selected Compose Post steps using saved text, translations, images and videos. Existing posts keep their edits unless you request a refresh. Published posts stay locked. Missing files are reported without starting generation or rendering. You can also ask the assistant to attach saved media from the same draft to a post.

The iPhone and iPad app runs these steps. On iPhone, open **Draft Actions** to find **References** and **Version History**.

## Published reports

Select a post in **Published** to read its report. Choose **Draft Report** to see what worked and what held back all posts linked to the same draft. On Mac, the toolbar uses the selected draft, or the selected post’s draft when viewing All Drafts. On iPhone and iPad, open the post and tap **Draft Report**. The report covers all dates and platforms, even when the list is filtered. It counts missing measurements separately.

Choose a report agent in Settings. When new measurements arrive, FineText updates the existing post and draft reports. Use **Write Report** to start one from saved numbers or **Update Report** to revise it. **Improve Flow with Agent** opens an editable request in the assistant. Review it before sending.

## Platform presets

On Mac, open **Composer → Custom Platforms** to set a name, icon, default tone, character limit and rewrite instructions. Use **Add Variant** inside the editor for a shorter version or a different audience. Variants inherit the platform’s instructions and icon. They can add instructions and override the tone or limit.

Select multiple variants when creating a flow, or use **Composer → Add Variant** to copy a caption and its media into an independent post. Choose **Run** to rewrite the copy. The menu bar uses the same library. Saved flows, posts and rewrite history keep their own copies of the rules when you edit or delete a platform.

Custom posts support copy and export. Set an optional HTTPS publish URL to copy the caption and open the destination in your browser. FineText checks the character limit before opening the page.

The platform presets in **Add Platform** are Markdown files in [`website/presets`](website/presets/README.md). Directories become menus, nested to any depth, and the preset bodies are Jinja-style templates. The website serves them at `/api/presets`. Debug builds read `http://localhost:3000/api/presets` (run `bun run dev` in `website/`), and Release builds read `https://finetext.app/api/presets`. The app checks every 4 hours and caches the last good catalog for offline use, with a bundled copy for first launch. Presets with `fields` (such as Email · Send and Reddit · Post) show each part in its own box with its own copy button. Run `python3 scripts/test-presets.py` to check the app's template renderer against the website's shared cases.

## Film Studio CLI

On Apple silicon with macOS 26.2 or later, choose **Settings → General → Film Studio → Install Film Studio CLI** or use the install button on a media step. FineText verifies the signed standalone release and installs the complete bundle at `~/Applications/FilmStudioCore.app`. Choose **Manage Film Studio CLI → Check for Updates** to see and install a newer version. Finish any active renders before updating.

To remove the standalone CLI, finish any active sessions and choose **Manage Film Studio CLI → Uninstall**. Confirm the location shown. FineText moves that bundle to the Trash along with `~/.local/bin/filmstudio-core` if it links to that copy. Your projects, media, and Film Studio editor stay in place.

Flows and video refinement use the CLI over standard input and output. The editor can stay closed. FineText finds existing `.rxfilmstudio` projects by ID in the top level of **Movies**. Keep the original package there to edit a composition or recover a job. Use **Show Project in Finder** to locate it.

Open **Agent Chat** on a video step to watch the video take shape. The window plays the current draft over its sound, with a timeline below and the agent beside it. When the video is ready, ask for changes in the same chat. The timeline and viewer come from [RxVideoEditor](https://github.com/rxtech-lab/RxVideoEditor), which Film Studio also uses.

Right-click an editable **Generate Video** step and choose **Translate Video Project**. Select the target language and a text model in the inspector. Choose any combination of **Remotion text**, **Captions (SRT)** and **Narration and script**. All three start selected. FineText creates a separate composition in the same project and keeps the original music and cutaways. Captions keep their cue times. Selecting narration translates the script for subsequent steps and re-records any existing voice using Film Studio credits.

In a Flow, select **Generate Video** and choose **Video model** for cloud footage or **Remotion video** for an editable template or agent design. The video and music pickers list Film Studio models. **Generate Narrative** chooses a script writer from your text models and agents. **Generate Narration** chooses a speech provider. For an agent-designed Remotion video, enable Music or Narration to configure that track.

For **Remotion video**, the **Length** menu offers **Short** (30 seconds, the default), **Medium** (1:30), **Long** (5 minutes), **Auto** and **Custom**. Auto lets the agent choose a duration from the draft and directions on each run. With narration, agent designs are adjusted to end within a few seconds of the voice, whichever length you choose. Custom accepts any positive whole-second length as seconds (`750`), minutes and seconds (`12:30`), or hours, minutes and seconds (`1:02:03`). Cloud clips use the durations supported by the selected video model.

For agent designs, the agent builds the animation in steps. It saves a skeleton with every scene timed, then draws one scene per edit. FineText checks each step in Film Studio and keeps the last working version if an edit fails, and the preview updates as scenes arrive. Models and agents that accept images then get one look at the rendered frames to fix layout problems. Local models, and models that can’t call tools, write the complete file in one reply instead.

Agent designs longer than 90 seconds are drawn as consecutive clips of about 45 seconds. The agent first writes one shared file with the palette, fonts, backdrop and recurring subjects. Every clip uses it and starts from the closing pose of the clip before. The final review compares the frames on both sides of each join.

**Auto · Agent decides** selects a compatible option at run time. The choosing agent defaults to your last rewrite model. For audio, the directing agent makes the choice when enabled. **Film Studio default** leaves the choice to Film Studio without asking an agent.

Local renders work offline. For cloud generation, sign in under **Settings → Flowcy**. Film Studio uses `https://flowcy.dev` in both Debug and Release. Cloud requests use Flowcy credits.

For a headless integration test, set `FINETEXT_CLI_FIXTURE` to a directory containing the signed release files `filmstudio-core.json` and `filmstudio-core-macos-arm64.zip`, then run `python3 scripts/test-studio.py`. The test installs into a temporary folder, creates a film, checks frames and renders an MP4. To test generation and interrupted video recovery without spending credits, also set `FINETEXT_CLI_FLOWCY_FIXTURE` to the Film Studio checkout’s `scripts/test-filmstudio-flowcy.py`. This starts a loopback server and checks that recovery never submits the video twice.

## MCP server

FineText runs a local [MCP](https://modelcontextprotocol.io) server so other apps can rewrite with it. Turn it on in **Settings → MCP** (on by default); it listens only on `127.0.0.1` at `http://127.0.0.1:47821/mcp` (the port is configurable). It uses the Streamable HTTP transport; tool calls stream progress notifications over SSE, and closing the connection cancels the call.

| Tool | What it does |
|---|---|
| `list_templates` | Cloud presets (menu paths flattened, with their fields) and your custom presets |
| `list_models` | Text models from your providers, Codex, Claude Code and local MLX models |
| `rewrite` | Writes a fresh draft with the agent and the template's guidelines, then runs the humanization loop and returns the text, fields and AI scores |
| `humanize` | Runs only the humanization loop on existing text |
| `score_text` | Scores text with the selected AI detector |

`rewrite` and `humanize` accept `text` or `fields`, `template_id`, `tone`, `model`, `instructions`, `context` (reference facts), `humanization` overrides (`mode`, `rounds`, `target_score`, `engine`) and `preserve_placeholders`, which keeps every `{{ … }}` placeholder and discards humanization rounds that lose one. MCP spend is recorded in the costs ledger under its own session. **Settings → MCP → View Request Log** lists every request with live progress and the full request and response. Connect Claude Code with `claude mcp add --transport http finetext http://127.0.0.1:47821/mcp`. [vc-email](https://github.com/sirily11/vc-email) uses this server for all of its rewriting.

## iPhone and iPad

Run `xcodegen generate`, open `FineText.xcodeproj` and select **FineTextMobile** with an iOS or iPadOS 26 or later destination. [Mobile/](Mobile/) contains the SwiftUI workspace. It uses the same SwiftData schema, Markdown parser, workflow engine and publishing services as the Mac app. Drafts and flows sync with the Mac app through iCloud.

### iCloud sync

Drafts, their version history and inline images, and flows live in `FineText/Drafts.store`, which SwiftData mirrors to the private database of `iCloud.app.rxlab.finetext`. Media Library, publishing accounts, flow runs, post receipts, insights and Quick Edit history use the local store. Direct social posts, scheduled tracking and analytics use the [FineText server](website/README.md#publishing-and-analytics). It also stores request receipts and new observations. Sync needs the same Apple Account on each device. Without one, everything keeps working on the device. If two devices edit the same draft while offline, the last change to reach iCloud wins. Versions saved on both are kept and renumbered.

The first launch copies existing drafts and flows into the new store and keeps the original files in `FineText/Drafts.before-icloud`. Demo, empty and unsigned Mac sessions never connect to iCloud.

Debug and Release both use the Production database, so its record types must be deployed first. Repeat this after changing a synced model:

1. Build with `ICLOUD_ENVIRONMENT=Development` and automatic signing, then run the executable with `-FineTextInitializeCloudSchema`. It uses a disposable store and quits.
2. In [CloudKit Console](https://icloud.developer.apple.com), review **Deploy Schema Changes** for `iCloud.app.rxlab.finetext`. Folder support requires `CD_ContentDraft.CD_folderID` and the `CD_DraftFolder` record type with `CD_id`, `CD_name`, `CD_createdAt` and `CD_updatedAt`. Deploy the additions to Production.
3. Run `python3 scripts/ci/validate-cloud-schema.py` with a saved cktool management token or pass an exported production schema file as its argument. Set the `CLOUDKIT_MANAGEMENT_TOKEN` Actions secret to run this check before signing iCloud releases. Without the secret the workflow warns and skips the check.

If the earlier schema blocked an export, relaunch FineText after deployment so Core Data can retry pending changes. Keep the existing local store.

For Mac releases, create a Developer ID provisioning profile for `app.rxlab.finetext` with iCloud and push notifications. Save it as the `MACOS_PROVISIONING_PROFILE_BASE64` repository secret. Releases built without it save drafts and flows on the Mac only.

### Using the app

**Drafts → New Draft** opens a full-page editor. The formatting toolbar sits above the text on iPad and above the keyboard on iPhone. Markdown shortcuts such as `# ` and `**bold**` format as you type. **Flow** and **Assistant** open beside the editor on iPad and as sheets on iPhone.

The assistant uses the same tools as the Mac agent window and runs on Flowcy. Sign in under **Settings → Flowcy**. Flow steps that need the Mac, such as images and video, are marked **Requires Mac**.

To prepare posts offline, create a flow in **Flows** with translation and rewriting off. Open the draft, choose **Flow → Run Flow** and review the posts there or in **Composer**. Import attachments from Files in **Media Library**. Share a post with the system share sheet or confirm publishing to a supported connected account.

Quick Edit, translations, checks and platform rewrites also use Flowcy. To use another provider for them, add an OpenAI-compatible endpoint under **Settings → Text Model**. The text then goes to that provider. Desktop agents, local Mac models, Film Studio CLI and email delivery are unavailable on mobile.

For publishing and analytics, sign in to Flowcy and open **Accounts → Connect Account**. Choose a platform and approve access in the system sign-in window. FineText stores provider credentials encrypted on the server. On upgrading, use **Renew** on Mac or **Renew Access** on iOS once for each existing account, then re-enable any scheduled tracking. Disconnect removes the server connection across devices. Debug builds use localhost port 3000 and Release uses finetext.app. See [server setup](website/README.md#connected-accounts).

Run the workspace smoke test on a disposable simulator with a distinct bundle identifier. The test launches with `-FineTextDemo`, checks the sidebar badge and exercises draft editing and offline post preparation.

```sh
xcodebuild -project FineText.xcodeproj -scheme FineTextMobile \
  -destination 'platform=iOS Simulator,id=<simulator-UDID>' \
  MOBILE_BUNDLE_SUFFIX=.verification test
```

## Mac setup

The [Mac app](FineText/) requires macOS 26 or later and Apple silicon. The Next.js website is in [website/](website/).

*The image above is an AI-generated illustration of the workflow.*

For Claude Code, install with `brew install --cask claude-code`, run `claude auth login` in Terminal, then open **Settings → Coding Agents** to detect the CLI. Claude Code uses your existing credentials and choice of model for rewriting and translation. The Codex and Claude Code submenus list models through [RxAgentSDK](https://github.com/rxtech-lab/RxAgentSDK); choose **CLI Default** to keep your CLI configuration.

For Flowcy, open **Settings → Flowcy → Sign In…** and sign in with your rxlab account using the native form from [RxAuthSwift](https://github.com/rxtech-lab/RxAuthSwift). Debug builds also offer passkeys (relying party `rxlab.app`, App ID `T7GYB573Y6.app.rxlab.finetext`). Release builds use password sign-in only because their entitlements omit associated domains. FineText then lists the models enabled for your account (`GET /api/v1/agent/models`) in a **Flowcy** submenu of every text model menu, and through the MCP `list_models` tool. Rewriting, translation and humanization stream from `POST /api/v1/agent/chat` and are billed to your Flowcy plan, so FineText does not record a per-request cost. FineText includes its public rxlab-auth client by default (redirect `finetext://oauth-callback`, scopes `openid read:profile read:email`). To override it, set `FLOWCY_OAUTH_CLIENT_ID` in the environment or root `.env`, then run `xcodegen generate` and rebuild. The macOS release workflow accepts the same override as a repository variable or secret. Model requests and Flowcy Blog use `https://flowcy.dev` in both builds. Web Search uses `http://localhost:3000` in Debug and `https://flowcy.dev` in Release.

For humanization, open **Settings → Humanizer → Translation model** and choose TranslateGemma or **Meta NLLB-200 600M**, then download the selected model in its sheet. NLLB runs entirely on this Mac through native ONNX Runtime Swift bindings with Swift tokenization; it needs no Python installation or API key. Its quantized ONNX weights download from [Xenova on Hugging Face](https://huggingface.co/Xenova/nllb-200-distilled-600M) (about 1.34 GB). Meta licenses [NLLB-200](https://huggingface.co/facebook/nllb-200-distilled-600M) under CC-BY-NC 4.0 for noncommercial use. The selected model is saved and used for humanizer round trips.

For AI scoring, open **Settings → Humanizer → AI detector**, choose **Desklib v1.01** (MIT) or **Tropa Mini** (Apache-2.0), and download its weights in the dedicated sheet. The detector needs Python 3.10–3.13; FineText installs its inference dependencies in a private environment on download. Scoring then runs offline on this Mac. Each detector download is about 1.75 GB, plus the shared inference runtime.

Choose **Automatic · target score** to check after every humanization round until the score is at or below your **Target AI score**. Automatic checking stops after three consecutive rounds without a lower best score, keeping the lowest-scoring completed result. Improving runs have no round limit; **Stop** also cancels the current work and keeps the best result. Choose translation round trips or the selected rewrite model as the humanization engine. Using a remote rewrite model can consume provider credits on every round. Fixed-round and off modes remain available, and can still score text with an enabled detector.

The result’s **AI score** opens a sheet with initial/final scores, the target, detector, and completed rounds. Editing the output hides its stale score. Scores describe detector confidence, not authorship or writing quality; these detectors only score English prose of at least 50 words. Short or unsupported text gets an explanation instead of a score.

While humanizing, the result previews each draft (including streamed rewrite output). The overlay labels the retained score as **Best AI score**, since the preview has not necessarily been scored yet. Completion or cancellation restores the best completed result. Automatic runs explain when they stop after three rounds without improvement; unchanged drafts count toward that limit without repeating detector inference. Rewrite rounds vary their editing focus while preserving the original facts.

Validate automatic checking and subprocess cancellation with `python3 scripts/test-humanization.py`. With the detector dependencies installed, `python3 scripts/test-detector-inference.py` tests real offline inference against tiny synthetic checkpoints; it does not benchmark detector accuracy.

### Animated GIF output

For GPT Image 2.6 Flare/Sunburst (including provider-prefixed model IDs) or Codex Image,
open **Output: Still image** and enable **Animated GIF**. The dedicated sheet controls
2–64 frames and 20–2000 ms per frame. Describe motion and looping in Art Direction.

FineText splits longer animations into up to four still sprite sheets (at most
16 frames per sheet), using each sheet’s final frame as a reference for the next.
It crops the cells in reading order and assembles one looping GIF
locally with native ImageIO. Each sheet is a separate billed image request; costs
are recorded separately. Requests use the normal still-image endpoint and do
not require native GIF support from the provider or Codex CLI. The prompt requests
consistent framing, progressive motion and a smooth loop; visual consistency
still depends on the model's generated grid. GIF mode uses an opaque background.

Previews animate, and copying/saving retains GIF bytes. Refinement uses a still
frame from the previous GIF as its reference and generates a fresh frame grid.
The original image and undo remain available if generation or assembly fails.

Run `python3 scripts/test-image-gif.py` to verify grid requests, cell order, timing,
looping metadata, Codex app-server integration and saved settings without paid
provider requests. Live model quality and UI playback require separate checks.
