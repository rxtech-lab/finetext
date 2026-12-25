import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Exports a generated `InsightReport` locally as a styled green paper PDF.
struct ReportPDFExportButton: View {
  @Environment(StudioController.self) private var studio
  let report: InsightReport
  var titleOverride: String?
  var compact = false

  #if !os(macOS)
  private struct ExportedPDF: Identifiable {
    let id = UUID()
    let fileURL: URL
  }
  @State private var exportedPDF: ExportedPDF?
  @State private var temporaryDirectory: URL?
  #endif

  var body: some View {
    let button = Button("Export PDF", systemImage: "arrow.down.doc") {
      export()
    }
    .help("Export report as PDF")
    .accessibilityIdentifier("published.exportPDF")

    #if os(macOS)
    if compact {
      button.labelStyle(.iconOnly)
    } else {
      button
    }
    #else
    Group {
      if compact {
        button.labelStyle(.iconOnly)
      } else {
        button
      }
    }
    .sheet(item: $exportedPDF, onDismiss: cleanupExported) { exported in
      ReportPDFShareSheet(url: exported.fileURL) { completed in
        if completed {
          studio.showOverlay("PDF exported", symbol: "doc.richtext")
        }
      }
    }
    #endif
  }

  private func export() {
    Haptics.tap()
    let document = ReportPDFDocument(report: report, titleOverride: titleOverride)
    let data: Data
    do {
      data = try ReportPDFRenderer.render(document)
    } catch {
      studio.showOverlay("Couldn’t create PDF: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return
    }

    #if os(macOS)
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.nameFieldStringValue = document.suggestedFilename
    panel.canCreateDirectories = true
    panel.title = "Export Report as PDF"
    panel.prompt = "Export"
    NSApp.activate()
    panel.begin { response in
      Task { @MainActor in
        guard response == .OK, let url = panel.url else { return }
        do {
          try data.write(to: url, options: .atomic)
          studio.showOverlay("Exported \(url.lastPathComponent)", symbol: "doc.richtext")
        } catch {
          studio.showOverlay("Couldn’t export PDF: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
        }
      }
    }
    #else
    do {
      cleanupExported()
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("FineTextPDF-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let fileURL = directory.appendingPathComponent(document.suggestedFilename)
      try data.write(to: fileURL, options: .atomic)
      temporaryDirectory = directory
      exportedPDF = ExportedPDF(fileURL: fileURL)
    } catch {
      studio.showOverlay("Couldn’t prepare PDF: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
    }
    #endif
  }

  #if !os(macOS)
  private func cleanupExported() {
    if let dir = temporaryDirectory {
      try? FileManager.default.removeItem(at: dir)
      temporaryDirectory = nil
    }
  }
  #endif
}

#if !os(macOS)
private struct ReportPDFShareSheet: UIViewControllerRepresentable {
  let url: URL
  let onComplete: (Bool) -> Void

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    controller.completionWithItemsHandler = { _, completed, _, _ in
      Task { @MainActor in
        onComplete(completed)
      }
    }
    return controller
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
