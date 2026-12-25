import { messages } from "@/lib/messages";
import type { Locale } from "@/lib/locales";
import type { Preset } from "@/lib/presets";

const en = {
  intro: "Choose a preset and tone, then copy the prompt into your favorite AI chat.",
  placeholder: "Write or paste your draft here…",
  clean: "Clean up",
  cleanHint: "Remove extra spaces and tidy punctuation spacing",
  cleaned: "Spacing cleaned up",
  unchanged: "Spacing already looks good",
  preset: "Preset",
  tone: "Tone",
  original: "Keep original",
  tones: {
    natural: "Natural", professional: "Professional", casual: "Casual", witty: "Witty",
    friendly: "Friendly", enthusiastic: "Enthusiastic", informative: "Informative",
    storytelling: "Storytelling", bold: "Bold", concise: "Concise", empathetic: "Empathetic",
  } satisfies Record<NonNullable<Preset["tone"]>, string>,
  prompt: "Prompt preview",
  empty: "Start typing to see your prompt.",
  copy: "Copy prompt",
  copied: "Prompt copied",
  copyFailed: "Copy the selected prompt manually.",
  reset: "Reset",
  resetTitle: "Reset the playground?",
  resetBody: "This will replace your draft with the sample and restore the original preset and tone.",
  resetDone: "Playground reset",
  cancel: "Cancel",
  privacy: "Your draft stays in this tab. FineText builds the prompt locally.",
};

const tw = {
  intro: "選好範本和語氣，再把提示詞複製到你常用的 AI 聊天室。",
  placeholder: "在這裡輸入或貼上草稿…",
  clean: "整理空格",
  cleanHint: "移除多餘空格，整理標點符號前的間距",
  cleaned: "已整理空格",
  unchanged: "沒有多餘的空格",
  preset: "範本",
  tone: "語氣",
  original: "保留原語氣",
  tones: {
    natural: "自然", professional: "專業", casual: "輕鬆", witty: "風趣",
    friendly: "友善", enthusiastic: "熱情", informative: "資訊豐富",
    storytelling: "敘事", bold: "大膽", concise: "簡潔", empathetic: "體貼",
  },
  prompt: "提示詞預覽",
  empty: "輸入草稿後就能預覽提示詞。",
  copy: "複製提示詞",
  copied: "已複製提示詞",
  copyFailed: "請手動複製選取的提示詞。",
  reset: "重設",
  resetTitle: "要重設創作體驗嗎？",
  resetBody: "範例會取代你的草稿，範本和語氣也會恢復成預設值。",
  resetDone: "已重設創作體驗",
  cancel: "取消",
  privacy: "草稿只會留在這個分頁，FineText 會在本機產生提示詞。",
};

const copy: Record<Locale, typeof en> = {
  en,
  "zh-TW": tw,
  "zh-HK": {
    ...tw,
    intro: "選好範本和語氣，再將提示詞複製到你常用的 AI 聊天工具。",
    placeholder: "在這裏輸入或貼上草稿…",
    resetBody: "範例會取代你的草稿，範本和語氣亦會還原至預設值。",
    privacy: "草稿只會留在這個分頁，FineText 會在本機生成提示詞。",
  },
  "zh-CN": {
    intro: "选好模板和语气，再把提示词复制到你常用的 AI 对话框里。",
    placeholder: "在这里输入或粘贴草稿…",
    clean: "整理空格",
    cleanHint: "去掉多余空格，整理标点符号前的间距",
    cleaned: "已整理空格",
    unchanged: "没有多余的空格",
    preset: "模板",
    tone: "语气",
    original: "保留原语气",
    tones: {
      natural: "自然", professional: "专业", casual: "随意", witty: "诙谐",
      friendly: "友好", enthusiastic: "热情", informative: "知识性",
      storytelling: "叙事", bold: "大胆", concise: "简洁", empathetic: "共情",
    },
    prompt: "提示词预览",
    empty: "输入草稿后就能预览提示词。",
    copy: "复制提示词",
    copied: "已复制提示词",
    copyFailed: "请手动复制选中的提示词。",
    reset: "重置",
    resetTitle: "要重置创作体验吗？",
    resetBody: "示例将替换你的草稿，模板和语气也会恢复为默认值。",
    resetDone: "已重置创作体验",
    cancel: "取消",
    privacy: "草稿只会留在这个标签页，FineText 会在本地生成提示词。",
  },
};

export function playgroundMessages(locale: Locale) {
  const { playground: title, motion: { original: draft, draft: sample } } = messages[locale];
  return { ...copy[locale], title, draft, sample };
}

export type PlaygroundMessages = ReturnType<typeof playgroundMessages>;
