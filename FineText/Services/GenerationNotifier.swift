import Foundation
import UserNotifications

/// What to tell the user when a video, a music track or a flow stops generating.
struct GenerationNotice: Equatable, Sendable {
  enum Media: String, Sendable {
    case video = "Video", music = "Music"
  }

  /// The run or draft job. A newer notice about the same one replaces the older one.
  let id: UUID
  let draftID: UUID
  let title: String
  let body: String

  init(id: UUID, draftID: UUID, title: String, body: String) {
    self.id = id
    self.draftID = draftID
    self.title = title
    self.body = body
  }

  init(_ media: Media, id: UUID, draftID: UUID, name: String, error: (any Error)? = nil) {
    self.init(id: id, draftID: draftID, title: media.rawValue + (error == nil ? " ready" : " failed"),
              body: Self.lines(name, error?.localizedDescription))
  }

  /// Nil when the user stopped the flow, because they already know.
  @MainActor init?(flow run: WorkflowRun, error: (any Error)? = nil) {
    let status = error == nil ? run.status : .failed
    let title: String
    switch status {
    case .completed: title = "Flow complete"
    case .needsReview: title = "Flow ready for review"
    case .paused: title = "Flow paused"
    case .interrupted: title = "Flow interrupted"
    case .failed: title = "Flow failed"
    case .idle, .running, .stopped: return nil
    }
    let failure = run.currentResults.first { [.failed, .interrupted, .needsVerification].contains($0.state) }?.errorMessage
    self.init(id: run.id, draftID: run.draftID, title: title, body: Self.lines(
      "\(run.workflowName) · \(run.completedStepCount) of \(run.totalActiveStepCount) steps complete",
      error?.localizedDescription ?? failure))
  }

  /// A video or music step that finished while the rest of its flow keeps running.
  @MainActor init?(step: WorkflowStepDefinition, in run: WorkflowRun) {
    let media: Media
    switch step.kind {
    case .generateVideo, .translateVideo: media = .video
    case .generateMusic: media = .music
    default: return nil
    }
    guard let result = run.result(for: step.id) else { return nil }
    let title: String
    switch result.state {
    case .completed: title = media.rawValue + " ready"
    case .needsReview: title = media.rawValue + " ready for review"
    case .failed: title = media.rawValue + " failed"
    case .interrupted, .needsVerification: title = media.rawValue + " interrupted"
    default: return nil
    }
    self.init(id: run.id, draftID: run.draftID, title: title,
              body: Self.lines("\(run.workflowName) · \(step.title)", result.errorMessage))
  }

  private static func lines(_ first: String, _ detail: String?) -> String {
    [first, detail ?? ""].filter { !$0.isEmpty }.map { String($0.prefix(160)) }.joined(separator: "\n")
  }
}

@MainActor final class GenerationNotifier: NSObject, UNUserNotificationCenterDelegate {
  static let shared = GenerationNotifier()
  private var open: ((_ id: UUID, _ draftID: UUID) -> Void)?

  /// Notification Center raises an exception in a process without a bundle, such as the test runner.
  private var center: UNUserNotificationCenter? {
    Bundle.main.bundleIdentifier == nil ? nil : .current()
  }

  /// Call while the app launches, so a click that opens the app is delivered too.
  func start(open: @escaping (_ id: UUID, _ draftID: UUID) -> Void) {
    self.open = open
    center?.delegate = self
  }

  /// Asks for permission when the first generation starts. The system only shows the prompt once.
  func prepare() {
    guard let center else { return }
    Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
  }

  func send(_ notice: GenerationNotice?) {
    guard let notice, let center else { return }
    let content = UNMutableNotificationContent()
    content.title = notice.title
    content.body = notice.body
    content.sound = .default
    content.userInfo = ["draftID": notice.draftID.uuidString]
    center.add(UNNotificationRequest(identifier: notice.id.uuidString, content: content, trigger: nil),
               withCompletionHandler: nil)
  }

  /// The system hides notifications from the app in front unless asked. Its own overlay already gives feedback, so skip the sound.
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                          withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .list])
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                          withCompletionHandler completionHandler: @escaping () -> Void) {
    let request = response.notification.request
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier, let id = UUID(uuidString: request.identifier),
       let draftID = (request.content.userInfo["draftID"] as? String).flatMap(UUID.init) {
      Task { @MainActor in self.open?(id, draftID) }
    }
    completionHandler()
  }
}
