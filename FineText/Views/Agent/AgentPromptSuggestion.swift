import Foundation

/// Example requests shown in an empty chat and beside the composer.
struct AgentPromptSuggestion: Identifiable {
  let title: String
  let prompt: String
  let icon: String
  var id: String { title }

  static let createFlow = AgentPromptSuggestion(
    title: "Create a launch flow",
    prompt: "Create a new flow called Product Launch for X, LinkedIn, and YouTube with a rewrite step for each platform.",
    icon: "arrow.triangle.branch"
  )
  static let overview = AgentPromptSuggestion(
    title: "Show workspace overview",
    prompt: "Inspect my workspace and render a visual dashboard showing my drafts, flows, and connected accounts.",
    icon: "rectangle.grid.2x2"
  )
  static let insights = AgentPromptSuggestion(
    title: "Create an Insights component",
    prompt: "Look at how my posts performed, then create an Insights component that helps me decide what to post next.",
    icon: "chart.bar.xaxis"
  )
  static let publish = AgentPromptSuggestion(
    title: "Review & publish posts",
    prompt: "Check my active draft compositions, summarize what's ready, and open the publish confirmation sheet.",
    icon: "paperplane"
  )
  static let addAccount = AgentPromptSuggestion(
    title: "Connect a social account",
    prompt: "Help me connect a new publishing account.",
    icon: "person.badge.plus"
  )
  static let draftPost = AgentPromptSuggestion(
    title: "Draft an announcement",
    prompt: "Ask me a few quick questions about my announcement, then create a draft and tailored compositions for X and LinkedIn.",
    icon: "square.and.pencil"
  )
  static let improveDraft = AgentPromptSuggestion(
    title: "Create a self-improving flow",
    prompt: "Create a flow that rewrites my draft, updates it, and repeats up to 3 times until it is clear, specific and free of filler. Ask me before running it.",
    icon: "repeat"
  )
  static let references = AgentPromptSuggestion(
    title: "Find references for my draft",
    prompt: "Read my active draft, find reliable sources for its main claims, and link them.",
    icon: "text.magnifyingglass"
  )
  static let learn = AgentPromptSuggestion(
    title: "Improve from my reports",
    prompt: "Read my latest post reports, then improve my active draft and its flow so the next post is seen by more people.",
    icon: "wand.and.sparkles"
  )
  static let updateFlow = AgentPromptSuggestion(
    title: "Update an existing flow",
    prompt: "List my saved flows and ask which one I want to update with a translation step.",
    icon: "slider.horizontal.3"
  )

  static let video = [
    AgentPromptSuggestion(title: "Make the opening stronger",
      prompt: "Redesign the first three seconds with a bolder hook and faster movement.", icon: "bolt"),
    AgentPromptSuggestion(title: "Improve the pacing",
      prompt: "Tighten the slow scenes, add smoother transitions and keep every scene moving.", icon: "metronome"),
    AgentPromptSuggestion(title: "Try a new visual style",
      prompt: "Suggest three visual styles that suit this video and let me choose one.", icon: "paintpalette"),
    AgentPromptSuggestion(title: "Change the music",
      prompt: "Replace the music with something calmer that leaves more room for the voice.", icon: "music.note"),
  ]
  static let featured = [learn, improveDraft, references, createFlow, insights, publish]
  static let all = [learn, improveDraft, references, createFlow, insights, overview, publish, addAccount, draftPost, updateFlow]
}
