import RouteHubCore
import SwiftUI

struct UsageView: View {
    @Environment(AppModel.self) private var model
    @State private var timeline = false
    @State private var group = Grouping.mcp
    @State private var agent: String?
    @State private var mcp: String?
    @State private var outcome: ToolActivity.Outcome?
    @State private var confirming = false

    private enum Grouping: String, CaseIterable {
        case mcp = "MCP", agent = "Agent", tool = "Tool"

        func name(_ event: ToolActivity) -> String {
            switch self {
            case .mcp: event.mcp
            case .agent: event.agent
            case .tool: "\(event.mcp)__\(event.tool)"
            }
        }
    }

    private var history: [ToolActivity] { model.status?.activity ?? [] }

    var body: some View {
        let events = history.filter {
            (agent == nil || agent == $0.agent) && (mcp == nil || mcp == $0.mcp)
                && (outcome == nil || outcome == $0.outcome)
        }
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 20) {
                Text("Usage & Activity").font(.system(size: 26, weight: .semibold))
                SegmentedPicker(label: "View", options: [(false, "Usage"), (true, "Activity")], selection: $timeline)
                Spacer()
                filter("All agents", values: history.map(\.agent), selection: $agent)
                filter("All MCPs", values: history.map(\.mcp), selection: $mcp)
                Button { confirming = true } label: { Icon(.Icons.trash) }
                    .buttonStyle(IconButtonStyle())
                    .accessibilityLabel("Clear history")
                    .help("Clear all usage and activity")
                    .disabled(history.isEmpty && model.status?.activityProblem == nil)
            }
            if let problem = model.status?.activityProblem {
                Notice(title: "History is temporary", detail: problem, tone: .warning)
            }
            if events.isEmpty && (outcome == nil || history.isEmpty) {
                empty
            } else if timeline {
                activity(events)
            } else {
                usage(events)
            }
            Label("RouteHub keeps the latest 1,000 calls per MCP on this Mac. History excludes arguments and results.",
                  systemImage: "lock")
                .font(.system(size: 12)).foregroundStyle(.ink2)
        }
        .foregroundStyle(.ink0)
        .padding(.horizontal, 36).padding(.vertical, 26)
        .alert("Clear all usage and activity?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) {
                resetFilters()
                model.clearActivity()
            }
        } message: {
            Text("This deletes saved history from this Mac for every agent and MCP, including calls hidden by filters. Cached answers are unchanged.")
        }
        .onChange(of: timeline) { outcome = nil }
    }

    private func resetFilters() {
        agent = nil
        mcp = nil
        outcome = nil
    }

    private func filter(_ label: String, values: [String], selection: Binding<String?>) -> some View {
        Picker(label, selection: selection) {
            Text(label).tag(String?.none)
            ForEach(Set(values).union([selection.wrappedValue].compactMap { $0 }).sorted(), id: \.self) {
                Text($0).tag(Optional($0))
            }
        }
        .labelsHidden().frame(width: 148)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(history.isEmpty ? "No calls yet" : "No matching calls", systemImage: "chart.bar.xaxis")
        } description: {
            Text(history.isEmpty ? "Calls appear here when an agent uses a tool through RouteHub." : "Try another filter.")
        } actions: {
            if !history.isEmpty { Button("Reset filters") { resetFilters() }.buttonStyle(HubButtonStyle()) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).cardSurface()
    }

    private func usage(_ events: [ToolActivity]) -> some View {
        let summary = UsageSummary(events)
        let grouped = Dictionary(grouping: events) { group.name($0) }
        var rows: [(name: String, stats: UsageSummary)] = grouped.map { ($0.key, UsageSummary($0.value)) }
        rows.sort { a, b in
            if a.stats.calls == b.stats.calls { return a.name < b.name }
            return a.stats.calls > b.stats.calls
        }
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                metric("Calls", summary.calls.formatted(), "arrow.left.arrow.right", .cyan,
                       "\(summary.cacheHits) cache hits")
                metric("Errors", summary.errors.formatted(), "exclamationmark.triangle", .warning,
                       "\(percent(summary.errors, summary.calls)) of calls")
                metric("Avg. duration", duration(summary.average), "timer", .mint, "Including cache hits")
                metric("Request tokens", UsageSummary.compactTokens(summary.requestTokens), "arrow.up.circle", .violet,
                       coverage(summary.measuredRequests, of: summary.calls))
                    .help(tokenDetail(summary.requestTokens))
                metric("Response tokens", UsageSummary.compactTokens(summary.responseTokens), "arrow.down.circle", .cyan,
                       coverage(summary.measuredResponses, of: summary.calls))
                    .help(tokenDetail(summary.responseTokens))
            }
            Text("RouteHub counts MCP requests and responses locally with cl100k_base. Model providers may count tokens differently.")
                .font(.system(size: 12)).foregroundStyle(.ink2)
            VStack(spacing: 0) {
                HStack {
                    Text("Calls by \(group == .mcp ? "MCP" : group.rawValue.lowercased())").font(.headline)
                    Spacer()
                    SegmentedPicker(label: "Group by", options: Grouping.allCases.map { ($0, $0.rawValue) }, selection: $group)
                }.padding(.bottom, 18)
                columns([group.rawValue, "Calls", "Errors", "Cache hits", "Avg. duration", "Request tokens", "Response tokens"])
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows, id: \.name) { row in
                            summaryRow(row.name, row.stats, total: summary.calls)
                        }
                    }
                }
            }.padding(22).cardSurface()
        }
    }

    private func metric(_ label: String, _ value: String, _ icon: String, _ color: Color, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon).foregroundStyle(color)
                Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(.ink1)
            }
            Text(value).font(.system(size: 28, weight: .semibold)).monospacedDigit().minimumScaleFactor(0.55)
            Text(note).font(.system(size: 12)).foregroundStyle(.ink2)
        }
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(18).cardSurface()
    }

    private func columns(_ names: [String]) -> some View {
        HStack(spacing: 16) {
            ForEach(names.indices, id: \.self) { index in
                Text(names[index]).eyebrowStyle(size: 10.5)
                    .frame(maxWidth: .infinity, alignment: index == 0 ? .leading : .trailing)
            }
        }.padding(.bottom, 10)
    }

    private func summaryRow(_ name: String, _ stats: UsageSummary, total: Int) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(.borderSubtle).frame(height: 1)
            HStack(spacing: 16) {
                identity(name, isAgent: group == .agent)
                HStack {
                    GeometryReader { proxy in
                        Capsule().fill(.control)
                            .overlay(alignment: .leading) {
                                Capsule().fill(LinearGradient.brand(aspect: 6))
                                    .frame(width: proxy.size.width * CGFloat(stats.calls) / CGFloat(total))
                            }
                    }.frame(height: 6)
                    Text(stats.calls.formatted()).fixedSize()
                }.frame(maxWidth: .infinity).help(percent(stats.calls, total) + " of calls")
                number(stats.errors.formatted(), color: stats.errors > 0 ? .danger : .ink2)
                number(stats.cacheHits.formatted())
                number(duration(stats.average))
                number(UsageSummary.compactTokens(stats.requestTokens), detail: tokenDetail(stats.requestTokens))
                number(UsageSummary.compactTokens(stats.responseTokens), detail: tokenDetail(stats.responseTokens))
            }.frame(height: 52)
        }.monospacedDigit()
    }

    private func identity(_ name: String, isAgent: Bool) -> some View {
        HStack(spacing: 8) {
            if isAgent {
                AgentLogo(id: AgentDefinition.all.first { $0.name == name }?.id ?? "", size: 22)
            }
            Text(name).lineLimit(1).truncationMode(.middle).help(name)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func number(_ value: String, color: Color = .ink1, detail: String? = nil) -> some View {
        Text(value).foregroundStyle(color).lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .trailing).help(detail ?? value)
    }

    private func activity(_ events: [ToolActivity]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Recent calls").font(.headline)
                Text(events.count.formatted()).foregroundStyle(.ink2)
                Spacer()
                Picker("Outcome", selection: $outcome) {
                    Text("All outcomes").tag(ToolActivity.Outcome?.none)
                    ForEach(ToolActivity.Outcome.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.labelsHidden().frame(width: 150)
            }.padding(.bottom, 20)
            columns(["Agent", "MCP", "Tool", "Outcome", "Duration", "Completed"])
            if events.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(events.reversed()) { event in
                            Rectangle().fill(.borderSubtle).frame(height: 1)
                            HStack(spacing: 16) {
                                identity(event.agent, isAgent: true)
                                number(event.mcp)
                                number(event.tool)
                                number(event.outcome.rawValue, color: event.outcome.color)
                                number(duration(event.duration))
                                number(event.completedAt.formatted(date: .numeric, time: .standard))
                            }.frame(height: 46).monospacedDigit()
                        }
                    }
                }
            }
        }.padding(22).cardSurface()
    }

    private func percent(_ part: Int, _ total: Int) -> String {
        (Double(part) / Double(total)).formatted(.percent.precision(.fractionLength(0...1)))
    }

    private func coverage(_ count: Int, of total: Int) -> String {
        count == 0 ? "No measurements" : "Measured on \(count) of \(total) calls"
    }

    private func tokenDetail(_ count: Int?) -> String {
        guard let count else { return "No measurement" }
        return count == 1 ? "1 token" : "\(count.formatted()) tokens"
    }

    private func duration(_ value: Duration) -> String {
        if value < .milliseconds(1) { return "<1 ms" }
        if value < .seconds(1) {
            return value.formatted(.units(allowed: [.milliseconds], width: .abbreviated))
        }
        return value.formatted(.units(allowed: [.seconds], width: .abbreviated, fractionalPart: .show(length: 2)))
    }
}

private extension ToolActivity.Outcome {
    var color: Color {
        switch self {
        case .success: .success
        case .cacheHit: .cyan
        case .error: .danger
        case .blocked: .warning
        case .cancelled: .ink2
        }
    }
}
