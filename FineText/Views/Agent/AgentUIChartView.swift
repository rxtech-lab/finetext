import Charts
import SwiftUI

extension EnvironmentValues {
  /// Dashboard cards supply the title and background, and their charts fill the space the card has.
  @Entry var agentUIFillsCard = false
  /// Set for the whole card, including when its content is long enough to scroll.
  @Entry var agentUIInCard = false
}

#if os(macOS)
/// Translate pointer positions inside the plot into numeric or categorical x values.
struct ChartHoverArea<X: Plottable>: View {
  let proxy: ChartProxy
  let select: (X?) -> Void

  var body: some View {
    GeometryReader { geometry in
      Color.clear
        .contentShape(Rectangle())
        .onContinuousHover { phase in
          guard case .active(let location) = phase, let frame = proxy.plotFrame,
                geometry[frame].contains(location) else {
            select(nil)
            return
          }
          select(proxy.value(atX: location.x - geometry[frame].minX, as: X.self))
        }
    }
  }
}
#endif

/// Single-series line, column and compact trend charts.
struct AgentUIChartView: View {
  enum Style { case line, columns, spark }

  private struct Point: Identifiable {
    let id: Int
    let label: String
    let value: Double?
    /// Changes after each missing value, so the line breaks there instead of guessing.
    let segment: Int
    var key: String { String(id) }
  }

  let style: Style
  let format: String?
  let currency: String?
  let valueLabel: String
  private let points: [Point]
  @Environment(\.agentUIFillsCard) private var fillsCard
  @State private var selection: String?
  @State private var width: CGFloat = 300

  init(items: [AgentUIValue], style: Style, format: String?, currency: String? = nil, valueLabel: String? = nil) {
    self.style = style
    self.format = format
    self.currency = currency
    self.valueLabel = valueLabel ?? "Value"
    var segment = 0
    points = items.prefix(200).enumerated().map { index, item in
      let value = item["value"]?.numberValue ?? item.numberValue
      if value == nil { segment += 1 }
      return Point(id: index, label: item["label"]?.displayText ?? "", value: value, segment: segment)
    }
  }

  private var measured: [Point] { points.filter { $0.value != nil } }
  private var selected: Point? { selection.flatMap(Int.init).flatMap { points.indices.contains($0) ? points[$0] : nil } }

  /// As many labels as fit without touching.
  private var ticks: Set<String> {
    let longest = points.map(\.label.count).max() ?? 1
    let room = max(1, Int((width - 44) / max(34, CGFloat(longest) * 6.5 + 12)))
    let step = max(1, Int((Double(points.count) / Double(room)).rounded(.up)))
    return Set(stride(from: 0, to: points.count, by: step).map(String.init))
  }

  private var columnWidth: CGFloat { min(24, max(2, (width - 44) / CGFloat(max(1, points.count)) * 0.66)) }

  var body: some View {
    let ticks = ticks
    let chart = Chart {
      ForEach(measured) { point in
        let value = point.value ?? 0
        if style == .columns {
          BarMark(x: .value("Label", point.key), y: .value(valueLabel, value), width: .fixed(columnWidth))
            .foregroundStyle(Color.accentColor.opacity(selection == nil || selection == point.key ? 1 : 0.45))
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: min(4, columnWidth / 2), topTrailingRadius: min(4, columnWidth / 2)))
            .accessibilityLabel(point.label)
            .accessibilityValue(text(value))
        } else {
          if style == .line {
            AreaMark(x: .value("Label", point.key), y: .value(valueLabel, value), series: .value("Segment", point.segment))
              .foregroundStyle(Color.accentColor.opacity(0.1))
              .accessibilityHidden(true)
          }
          LineMark(x: .value("Label", point.key), y: .value(valueLabel, value), series: .value("Segment", point.segment))
            .foregroundStyle(Color.accentColor)
            .lineStyle(StrokeStyle(lineWidth: style == .spark ? 1.5 : 2, lineCap: .round, lineJoin: .round))
            .accessibilityLabel(point.label)
            .accessibilityValue(text(value))
        }
      }
      if style != .columns, let point = selected ?? (style == .line ? measured.last : nil),
         let value = point.value {
        PointMark(x: .value("Label", point.key), y: .value(valueLabel, value))
          .foregroundStyle(Color.accentColor).symbolSize(56).accessibilityHidden(true)
      }
      if let selected {
        RuleMark(x: .value("Label", selected.key))
          .foregroundStyle(style == .columns ? Color.clear : Color.secondary.opacity(0.5))
          .lineStyle(StrokeStyle(lineWidth: 1))
          .annotation(position: .top, spacing: 6,
                      overflowResolution: .init(x: .fit(to: .chart), y: style == .spark ? .disabled : .fit(to: .chart))) {
            VStack(alignment: .leading, spacing: 1) {
              if !selected.label.isEmpty { Text(selected.label).foregroundStyle(.secondary) }
              HStack(spacing: 4) {
                if style != .spark { Text(valueLabel) }
                Text(selected.value.map(text) ?? "No data").fontWeight(.semibold).monospacedDigit()
              }
            }
            .font(.caption).fixedSize().padding(.horizontal, 8).padding(.vertical, 5)
            .background(.regularMaterial, in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator))
            .allowsHitTesting(false)
          }
      }
    }
    .chartXScale(domain: points.map(\.key))
    .chartYScale(domain: .automatic(includesZero: style != .spark))
    #if os(macOS)
    .chartOverlay { proxy in
      ChartHoverArea<String>(proxy: proxy) { selection = $0 }
    }
    #endif

    if style == .spark {
      chart.chartXAxis(.hidden).chartYAxis(.hidden)
        .frame(minHeight: 14, idealHeight: 26, maxHeight: fillsCard ? .infinity : 36)
        .accessibilityHidden(true)
        #if !os(macOS)
        .allowsHitTesting(false)
        #endif
    } else {
      chart
        #if !os(macOS)
        .chartXSelection(value: $selection)
        #endif
        .chartXAxis {
          AxisMarks(values: points.map(\.key)) { tick in
            AxisValueLabel {
              if let key = tick.as(String.self), ticks.contains(key), let index = Int(key) {
                Text(points[index].label).font(.caption2).foregroundStyle(.secondary).fixedSize()
              }
            }
          }
        }
        .chartYAxis {
          AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.secondary.opacity(0.14))
            AxisValueLabel {
              if let value = mark.as(Double.self) { Text(axisText(value)).font(.caption2).foregroundStyle(.secondary).monospacedDigit() }
            }
          }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .frame(minHeight: 96, idealHeight: 170, maxHeight: fillsCard ? .infinity : 190)
        .overlay { if measured.isEmpty { Text("No data yet").font(.caption).foregroundStyle(.secondary) } }
    }
  }

  private func text(_ value: Double) -> String { AgentUIFormatter.format(.number(value), format: format, currency: currency) }

  private func axisText(_ value: Double) -> String {
    guard format == nil || format == "number" || format == "text", abs(value) >= 10_000 else { return text(value) }
    return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
  }
}
