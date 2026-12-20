import type { Locale } from "./locales";

const en = {
  title: "A little polish. A lot more you.",
  description: "Rewrite a draft, translate a message, or create an image right from your Mac’s menu bar.",
  eyebrow: "Writing tools for Mac",
  featuresLink: "Features", playground: "Playground", tryPlayground: "Try playground",
  download: "Download for Mac", github: "View on GitHub",
  requirements: "macOS 26+ · Apple silicon", releaseNotes: "Release notes",
  unavailable: "Download details are temporarily unavailable.",
  language: "Language", chooseLanguage: "Choose your language", close: "Close", remembered: "Your choice will be remembered on this device.",
  sectionTitle: "One draft, three ways.",
  previewNote: "Illustration of the FineText workflow",
  original: "Your draft", draft: "getting up at 5 was worth it. had the whole lake to ourselves until the first sailboat showed up",
  platform: "Travel blog · Natural", result: "At five, we had the whole lake to ourselves. Then the first sailboat came into view. Worth the early alarm.",
  imageAlt: "A lone sailboat on a sunlit lake between green hills",
  features: [
    { title: "Rewrite", body: "Turn a quick note into a LinkedIn post, an email, or a story. Choose a tone and save your own instructions for next time." },
    { title: "Translate", body: "Translate your draft or its polished version into several languages at once. Run TranslateGemma locally on your Mac." },
    { title: "Create images", body: "Use your draft as a starting point. Choose the art style and aspect ratio, or ask for a transparent background." },
  ],
  modelLabel: "Models", modelTitle: "Write with the models you like.",
  modelBody: "Run a local model on your Mac or connect an OpenAI-compatible provider. FineText also works with your existing Codex or Claude Code setup.",
  modelChips: ["Local MLX models", "OpenAI-compatible providers", "Codex", "Claude Code", "TranslateGemma"],
  footer: "Writing tools for Mac", source: "Source code", skip: "Skip to content",
};
export type Messages = typeof en;

const tw: Messages = {
  title: "字句更出色，表達更像你。", description: "在 Mac 選單列就能改寫草稿、翻譯訊息，還能為文字配上插畫。",
  eyebrow: "專為 Mac 打造的寫作工具", featuresLink: "功能", playground: "創作體驗", tryPlayground: "試試創作體驗",
  download: "下載 Mac 版", github: "在 GitHub 上查看", requirements: "macOS 26 以上 · Apple 晶片", releaseNotes: "版本說明",
  unavailable: "暫時無法取得下載資訊。",
  language: "語言", chooseLanguage: "選擇語言", close: "關閉", remembered: "我們會在此裝置上記住你的選擇。",
  sectionTitle: "一份草稿，三種用法。", previewNote: "FineText 操作示意",
  original: "你的草稿", draft: "五點起床太值得了，第一艘帆船出現前整座湖只有我們",
  platform: "旅遊部落格 · 自然", result: "清晨五點，整座湖只屬於我們。直到第一艘帆船駛入視野，才覺得這趟早起真值得。",
  imageAlt: "陽光灑在綠意環繞的湖面上，一艘帆船緩緩駛過",
  features: [
    { title: "改寫文字", body: "把隨手記下的想法寫成 LinkedIn 貼文、電子郵件或故事。選好語氣，儲存常用的指令，下次就能直接套用。" },
    { title: "翻譯內容", body: "將原文或改寫後的內容一次翻譯成多種語言，也可以在 Mac 上執行本機 TranslateGemma 模型。" },
    { title: "生成圖片", body: "從草稿取材，選擇畫風和比例，還能為圖片設定透明背景。" },
  ],
  modelLabel: "模型", modelTitle: "用你喜歡的模型寫作。",
  modelBody: "在 Mac 上執行本機模型、連接相容 OpenAI 的服務，或使用現有的 Codex 或 Claude Code 設定。",
  modelChips: ["本機 MLX 模型", "相容 OpenAI 的服務", "Codex", "Claude Code", "TranslateGemma"],
  footer: "專為 Mac 打造的寫作工具", source: "原始碼", skip: "跳至主要內容",
};

export const messages: Record<Locale, Messages> = {
  en,
  "zh-CN": {
    title: "字句更出色，表达更像你。", description: "在 Mac 菜单栏就能改写草稿、翻译消息，还能为文字配上插画。",
    eyebrow: "专为 Mac 打造的写作工具", featuresLink: "功能", playground: "创作体验", tryPlayground: "试试创作体验",
    download: "下载 Mac 版", github: "在 GitHub 上查看", requirements: "macOS 26 及以上 · Apple 芯片", releaseNotes: "更新说明",
    unavailable: "暂时无法获取下载信息。",
    language: "语言", chooseLanguage: "选择语言", close: "关闭", remembered: "我们会在此设备上记住你的选择。",
    sectionTitle: "一份草稿，三种用法。", previewNote: "FineText 操作示意",
    original: "你的草稿", draft: "五点起床太值了，第一艘帆船出现之前整个湖边就我们几个",
    platform: "旅行博客 · 自然", result: "清晨五点，整片湖都属于我们。直到第一艘帆船驶入视野，才觉得这趟早起真值。",
    imageAlt: "阳光洒在绿意环绕的湖面上，一艘帆船缓缓驶过",
    features: [
      { title: "改写文字", body: "把随手记下的想法写成 LinkedIn 动态、邮件或故事。选好语气，保存常用的指令，下次就能直接套用。" },
      { title: "翻译内容", body: "将原文或改写后的内容一次翻译成多种语言，也可以在 Mac 上运行本地 TranslateGemma 模型。" },
      { title: "生成图片", body: "从草稿取材，选择画风和比例，还能为图片设置透明背景。" },
    ],
    modelLabel: "模型", modelTitle: "用你喜欢的模型写作。",
    modelBody: "在 Mac 上运行本地模型、连接兼容 OpenAI 的服务，或使用已有的 Codex 或 Claude Code 配置。",
    modelChips: ["本地 MLX 模型", "兼容 OpenAI 的服务", "Codex", "Claude Code", "TranslateGemma"],
    footer: "专为 Mac 打造的写作工具", source: "源代码", skip: "跳至正文",
  },
  "zh-TW": tw,
  "zh-HK": {
    ...tw, title: "字句更出色，表達更似你。", description: "在 Mac 選單列就可以改寫草稿、翻譯訊息，仲可以為文字配上插畫。",
    requirements: "macOS 26 或以上 · Apple 晶片", releaseNotes: "更新內容",
    remembered: "我們會在這部裝置上記住你的選擇。",
    draft: "五點起身真係值，第一隻帆船出現之前成個湖得我哋幾個",
    platform: "旅遊網誌 · 自然", result: "朝早五點，成個湖就得我哋幾個。望住第一隻帆船慢慢駛過，咁早起身都值。",
    features: [
      { title: "改寫文字", body: "把隨手記低的想法寫成 LinkedIn 帖文、電郵或故事。選好語氣，儲存常用的指令，下次就可以直接套用。" },
      { title: "翻譯內容", body: "將原文或改寫後的內容一次過翻譯成多種語言，亦可以在 Mac 上運行本機 TranslateGemma 模型。" },
      tw.features[2],
    ],
    modelBody: "在 Mac 上運行本機模型、連接兼容 OpenAI 的服務，或使用現有的 Codex 或 Claude Code 設定。",
    modelChips: ["本機 MLX 模型", "兼容 OpenAI 的服務", "Codex", "Claude Code", "TranslateGemma"], source: "源代碼", skip: "跳至主要內容",
  },
};

/** Splits the headline after its first clause so each half can be lit on its own line. */
export function headline(title: string): [string, string] {
  const match = title.match(/^(.+?[.。，,])\s*(.+)$/);
  return match ? [match[1], match[2]] : [title, ""];
}
