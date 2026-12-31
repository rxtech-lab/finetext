import type { Locale } from "@/lib/locales";
import { FREE_REWRITES } from "@/lib/rewrite/contracts";

/** `{n}` style slots are filled in by `fill`. */
const en = {
  newRewrite: "New rewrite", history: "History", hideHistory: "Hide history", account: "Account", cancel: "Cancel",
  historyNote: "The last 20 rewrites are saved in this tab only.", emptyHistory: "No completed rewrites yet.",
  clearHistory: "Clear history", confirmClear: "Clear all rewrites from this tab?", anonymous: "You’re not signed in.",
  signOutFailed: "Couldn’t sign out. Try again.",
  region: "Try a rewrite", field: "Your text", placeholder: "Paste something you wrote…",
  send: "Rewrite", preset: "Preset", choosePreset: "Choose a preset", close: "Close",
  freeLeft: "{n} of {total} free rewrites left", onPlan: "Rewrites use your Flowcy plan",
  privacy: "Your text is sent to AI models to rewrite it.",
  signedIn: "Signed in as {name}", signIn: "Sign in", signOut: "Sign out", signedOut: "Signed out", signInFailed: "Sign-in didn’t finish. Try again.",
  tooLong: "{n} / {max} characters", imageNote: "Images stay in your browser and aren’t rewritten.",
  image: "Pasted image {n}", removeImage: "Remove image {n}", tooManyImages: "You can attach up to {n} images.",
  view: "Show", old: "Original", both: "Both", fresh: "New",
  removed: "Removed", changed: "Changed", added: "Added",
  stages: {
    rewrite: "Rewriting", score: "Checking the AI score", translate: "Round {n}: translating into {language}",
    return: "Round {n}: translating back", done: "Done",
  },
  languages: { Japanese: "Japanese", English: "English" } as Record<string, string>,
  score: "AI score", scoreHint: "An AI model’s estimate of how machine-written the text sounds. Lower sounds more human.",
  scoreBefore: "Your text", scoreRewrite: "Rewrite", scoreRound: "Round {n}", kept: "kept",
  copy: "Copy", copied: "Copied", copyFailed: "Couldn’t copy. Select the text instead.", again: "Rewrite again",
  failed: "The rewrite didn’t finish.", failedFree: "It didn’t use up a free rewrite.", retry: "Try again",
  gates: {
    signin: { title: `You’ve used your ${FREE_REWRITES} free rewrites`, body: "Sign in to use your Flowcy plan’s AI allowance.", action: "Sign in" },
    plan: { title: "Subscribe to Flowcy to keep going", body: "Your free rewrites are used up. A Flowcy subscription lets you keep rewriting with your plan’s AI allowance.", action: "See plans" },
    limit: { title: "You’ve reached your Flowcy AI limit", body: "Wait for your allowance to reset, or change your plan.", action: "Manage plan" },
    busy: { title: "Too many free rewrites from this network", body: "Try again later, or sign in to use your Flowcy plan now.", action: "Sign in" },
    challenge: { title: "Quick check", body: "There’s been a lot of activity from your network. Confirm you’re a person to continue.", action: "" },
  },
};
export type RewriteMessages = typeof en;

const tw: RewriteMessages = {
  newRewrite: "新增改寫", history: "歷史紀錄", hideHistory: "隱藏歷史紀錄", account: "帳號", cancel: "取消",
  historyNote: "最近 20 次改寫只會儲存在這個分頁。", emptyHistory: "還沒有完成的改寫。",
  clearHistory: "清除紀錄", confirmClear: "清除此分頁的所有改寫紀錄？", anonymous: "尚未登入。",
  signOutFailed: "無法登出，請再試一次。",
  region: "試試改寫", field: "你的文字", placeholder: "貼上你寫的文字…",
  send: "改寫", preset: "範本", choosePreset: "選擇範本", close: "關閉",
  freeLeft: "還可免費改寫 {n} 次（共 {total} 次）", onPlan: "改寫會使用你的 Flowcy 方案",
  privacy: "你的文字會傳送給 AI 模型進行改寫。",
  signedIn: "已登入：{name}", signIn: "登入", signOut: "登出", signedOut: "已登出", signInFailed: "登入未完成，請再試一次。",
  tooLong: "{n} / {max} 個字元", imageNote: "圖片只會留在你的瀏覽器，不會被改寫。",
  image: "貼上的圖片 {n}", removeImage: "移除圖片 {n}", tooManyImages: "最多可附加 {n} 張圖片。",
  view: "顯示", old: "原文", both: "對照", fresh: "新版",
  removed: "刪除", changed: "修改", added: "新增",
  stages: {
    rewrite: "正在改寫", score: "正在檢查 AI 分數", translate: "第 {n} 輪：正在翻譯成{language}",
    return: "第 {n} 輪：正在譯回原語言", done: "完成",
  },
  languages: { Japanese: "日文", English: "英文" },
  score: "AI 分數", scoreHint: "由 AI 模型估計文字聽起來有多像機器寫的。分數越低，越像真人。",
  scoreBefore: "原文", scoreRewrite: "改寫", scoreRound: "第 {n} 輪", kept: "採用",
  copy: "複製", copied: "已複製", copyFailed: "無法複製，請直接選取文字。", again: "再改寫一次",
  failed: "改寫沒有完成。", failedFree: "這次不會計入免費次數。", retry: "再試一次",
  gates: {
    signin: { title: `${FREE_REWRITES} 次免費改寫已用完`, body: "登入後可使用你的 Flowcy 方案繼續改寫。每次改寫都會計入方案的 AI 用量上限。", action: "登入" },
    plan: { title: "訂閱 Flowcy 即可繼續", body: "免費改寫已用完。之後的改寫會使用 Flowcy 方案，並計入方案的 AI 用量上限。", action: "查看方案" },
    limit: { title: "已達到 Flowcy 的 AI 用量上限", body: "請等待額度重設，或變更你的方案。", action: "管理方案" },
    busy: { title: "這個網路的免費改寫次數過多", body: "請稍後再試，或登入並使用你的 Flowcy 方案。", action: "登入" },
    challenge: { title: "快速驗證", body: "你的網路近期活動較多。請確認你是真人，再繼續改寫。", action: "" },
  },
};

export const rewriteMessages: Record<Locale, RewriteMessages> = {
  en,
  "zh-TW": tw,
  "zh-HK": {
    ...tw, region: "試下改寫", placeholder: "貼上你寫嘅文字…", freeLeft: "仲可以免費改寫 {n} 次（共 {total} 次）",
    onPlan: "改寫會使用你的 Flowcy 計劃", privacy: "你的文字會傳送到 AI 模型進行改寫。",
    imageNote: "圖片只會留在你的瀏覽器，唔會被改寫。", scoreHint: "由 AI 模型估計段文字聽落有幾似機器寫。分數愈低，愈似真人。",
    failed: "改寫未完成。", failedFree: "今次唔會計入免費次數。",
    gates: {
      signin: { title: `${FREE_REWRITES} 次免費改寫已經用完`, body: "登入後可以用你的 Flowcy 計劃繼續改寫。每次改寫都會計入計劃的 AI 用量上限。", action: "登入" },
      plan: { title: "訂閱 Flowcy 就可以繼續", body: "免費改寫已經用完。之後的改寫會使用 Flowcy 計劃，並計入計劃的 AI 用量上限。", action: "查看計劃" },
      limit: { title: "已達到 Flowcy 的 AI 用量上限", body: "請等待額度重設，或者更改你的計劃。", action: "管理計劃" },
      busy: { title: "這個網絡的免費改寫次數過多", body: "請稍後再試，或者登入並使用你的 Flowcy 計劃。", action: "登入" },
      challenge: { title: "快速驗證", body: "你的網絡最近活動較多。請確認你是真人，再繼續改寫。", action: "" },
    },
  },
  "zh-CN": {
    newRewrite: "新建改写", history: "历史记录", hideHistory: "隐藏历史记录", account: "账号", cancel: "取消",
    historyNote: "最近 20 次改写只保存在当前标签页中。", emptyHistory: "还没有完成的改写。",
    clearHistory: "清空记录", confirmClear: "清空当前标签页的所有改写记录？", anonymous: "尚未登录。",
    signOutFailed: "退出登录失败，请重试。",
    region: "试试改写", field: "你的文字", placeholder: "粘贴你写的文字…",
    send: "改写", preset: "模板", choosePreset: "选择模板", close: "关闭",
    freeLeft: "还可免费改写 {n} 次（共 {total} 次）", onPlan: "改写会使用你的 Flowcy 套餐",
    privacy: "你的文字会发送给 AI 模型进行改写。",
    signedIn: "已登录：{name}", signIn: "登录", signOut: "退出登录", signedOut: "已退出登录", signInFailed: "登录未完成，请重试。",
    tooLong: "{n} / {max} 个字符", imageNote: "图片只会留在你的浏览器里，不会被改写。",
    image: "粘贴的图片 {n}", removeImage: "移除图片 {n}", tooManyImages: "最多可以附加 {n} 张图片。",
    view: "显示", old: "原文", both: "对照", fresh: "新版",
    removed: "删除", changed: "修改", added: "新增",
    stages: {
      rewrite: "正在改写", score: "正在检查 AI 分数", translate: "第 {n} 轮：正在翻译成{language}",
      return: "第 {n} 轮：正在译回原语言", done: "完成",
    },
    languages: { Japanese: "日语", English: "英语" },
    score: "AI 分数", scoreHint: "由 AI 模型估计文字读起来有多像机器写的。分数越低，越像真人。",
    scoreBefore: "原文", scoreRewrite: "改写", scoreRound: "第 {n} 轮", kept: "采用",
    copy: "复制", copied: "已复制", copyFailed: "无法复制，请直接选中文字。", again: "再改写一次",
    failed: "改写没有完成。", failedFree: "这次不会计入免费次数。", retry: "重试",
    gates: {
      signin: { title: `${FREE_REWRITES} 次免费改写已用完`, body: "登录后可使用你的 Flowcy 套餐继续改写。每次改写都会计入套餐的 AI 用量上限。", action: "登录" },
      plan: { title: "订阅 Flowcy 即可继续", body: "免费改写已用完。之后的改写会使用 Flowcy 套餐，并计入套餐的 AI 用量上限。", action: "查看套餐" },
      limit: { title: "已达到 Flowcy 的 AI 用量上限", body: "请等待额度重置，或更改你的套餐。", action: "管理套餐" },
      busy: { title: "这个网络的免费改写次数过多", body: "请稍后再试，或登录并使用你的 Flowcy 套餐。", action: "登录" },
      challenge: { title: "快速验证", body: "你的网络近期活动较多。请确认你是真人，再继续改写。", action: "" },
    },
  },
};

export const fill = (text: string, slots: Record<string, string | number>) =>
  text.replace(/\{(\w+)\}/g, (match, name) => String(slots[name] ?? match));
