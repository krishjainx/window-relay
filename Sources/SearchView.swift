import AppKit
import SwiftUI

enum SearchResult: Identifiable {
    enum ID: Hashable {
        case window(WindowID)
        case tab(String)
    }

    case window(WindowEntry)
    case tab(ChromeTab)

    var id: ID {
        switch self {
        case .window(let window): .window(window.id)
        case .tab(let tab): .tab(tab.id)
        }
    }

    var title: String {
        switch self {
        case .window(let window): window.title
        case .tab(let tab): tab.displayTitle
        }
    }

    var detail: String {
        switch self {
        case .window(let window):
            return window.minimized ? "\(window.appName) · Minimized" : window.appName
        case .tab(let tab):
            let context = [tab.website, tab.windowTitle.isEmpty ? nil : "In \(tab.windowTitle)"]
                .compactMap { $0 }.joined(separator: " · ")
            return context.isEmpty ? "Google Chrome" : context
        }
    }

    var searchableDetail: String {
        switch self {
        case .window: detail
        case .tab(let tab): "Google Chrome Chrome tab \(tab.windowTitle) \(tab.url)"
        }
    }

    var typeLabel: String {
        switch self {
        case .window: "Window"
        case .tab: "Chrome Tab"
        }
    }

    var typeIcon: String {
        switch self {
        case .window: "macwindow"
        case .tab: "rectangle.on.rectangle"
        }
    }
}

@MainActor @Observable
final class SearchModel {
    enum Scope: String, CaseIterable {
        case all = "All"
        case windows = "Windows"
        case chromeTabs = "Chrome Tabs"
    }

    enum ChromeStatus: Equatable {
        case notRunning, disabled, loading, ready, permission, unavailable
    }

    var query = "" {
        didSet { updateResults(keepSelection: false) }
    }
    var scope = Scope.all {
        didSet { updateResults(keepSelection: true) }
    }
    var chromeStatus: ChromeStatus = .notRunning
    var message: String?
    var isOpeningTab = false
    var isClosingDuplicates = false
    var isReviewingDuplicates = false
    var selectedDuplicateIDs: Set<String> = []
    private(set) var duplicateGroups: [ChromeDuplicateGroup] = []
    private(set) var results: [SearchResult] = []
    private(set) var selection: SearchResult.ID?
    private var windows: [WindowEntry]?
    private var tabs: [ChromeTab] = []
    private(set) var tabsByWindow: [String: Int] = [:]

    var windowCount: Int? { windows?.count }
    var duplicateCount: Int { duplicateGroups.reduce(0) { $0 + $1.copies.count } }
    var selectedDuplicates: [ChromeDuplicateGroup] {
        duplicateGroups.filter { selectedDuplicateIDs.contains($0.id) }
    }

    var chromeTabCount: Int? {
        switch chromeStatus {
        case .ready: tabs.count
        case .notRunning: 0
        default: nil
        }
    }

    func setWindows(_ windows: [WindowEntry]) {
        self.windows = windows
        updateResults(keepSelection: true)
    }

    func setTabs(_ tabs: [ChromeTab]) {
        var seen: Set<String> = []
        self.tabs = tabs.filter { seen.insert($0.id).inserted }
        tabsByWindow = self.tabs.reduce(into: [:]) { $0[$1.windowID, default: 0] += 1 }
        duplicateGroups = ChromeDuplicateGroup.find(in: self.tabs)
        updateResults(keepSelection: true)
    }

    func reviewDuplicates() {
        selectedDuplicateIDs = Set(duplicateGroups.map(\.id))
        isReviewingDuplicates = true
    }

    func showChromeTabs() {
        guard let firstTab = tabs.first else { return }
        if !query.isEmpty { query = "" }
        scope = .chromeTabs
        selection = .tab(firstTab.id)
    }

    func move(_ step: Int) {
        guard !results.isEmpty else { return }
        guard let index = results.firstIndex(where: { $0.id == selection }) else {
            selection = results.first?.id
            return
        }
        let next = (index + step + results.count) % results.count
        selection = results[next].id
    }

    private func updateResults(keepSelection: Bool) {
        let entries: [SearchResult] = switch scope {
        case .all: (windows ?? []).map(SearchResult.window) + tabs.map(SearchResult.tab)
        case .windows: (windows ?? []).map(SearchResult.window)
        case .chromeTabs: tabs.map(SearchResult.tab)
        }
        results = Self.ranked(entries, query: query)
        if !keepSelection || !results.contains(where: { $0.id == selection }) {
            selection = results.first?.id
        }
    }

    static func ranked(_ entries: [SearchResult], query: String) -> [SearchResult] {
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return entries }
        let phrase = words.joined(separator: " ")
        return entries.enumerated().compactMap { offset, entry -> (Int, Int, SearchResult)? in
            let title = normalized(entry.title)
            let detail = normalized(entry.searchableDetail)
            var score = title == phrase ? 40 : 0
            for word in words {
                if title.hasPrefix(word) {
                    score += 12
                } else if title.contains(word) {
                    score += 8
                } else if detail.contains(word) {
                    score += 3
                } else {
                    return nil
                }
            }
            return (score, offset, entry)
        }.sorted { lhs, rhs in
            lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 > rhs.0
        }.map { $0.2 }
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }
}

struct SearchView: View {
    @Bindable var model: SearchModel
    let picker: PickerModel
    let chromeIcon: NSImage?
    let size: CGSize
    let select: (SearchResult.ID) -> Void
    let chromeAction: () -> Void
    let closeDuplicates: () -> Void
    let close: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        Group {
            if model.isReviewingDuplicates {
                duplicateReview
            } else {
                searchContent
            }
        }
        .padding(16)
        .frame(width: size.width, height: size.height)
        .modifier(PickerSurface())
    }

    private var searchContent: some View {
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("Search windows and Chrome tabs", text: $model.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 17))
                        .focused($fieldFocused)
                        .accessibilityLabel("Search windows and Chrome tabs")
                    Button(action: close) {
                        Text("esc")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close search")
                }
                .padding(10)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        scopePicker
                        Spacer(minLength: 0)
                        totals(scroll: scroll).fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        scopePicker
                        totals(scroll: scroll)
                    }
                }

                if model.results.isEmpty {
                    Text(emptyMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    resultList(scroll: scroll)
                }
                footer
            }
        }
        .onAppear { fieldFocused = true }
    }

    private var duplicateReview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Back") { model.isReviewingDuplicates = false }
                    .disabled(model.isClosingDuplicates)
                Spacer()
                Text("Review Duplicate Tabs").font(.headline)
                Spacer()
            }
            Text("Copies share the exact web address in one Chrome window. Window Relay keeps the first copy and skips any tab that’s currently selected.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.duplicateGroups) { group in
                        Toggle(isOn: Binding(
                            get: { model.selectedDuplicateIDs.contains(group.id) },
                            set: { selected in
                                if selected {
                                    model.selectedDuplicateIDs.insert(group.id)
                                } else {
                                    model.selectedDuplicateIDs.remove(group.id)
                                }
                            }
                        )) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(group.keeper.displayTitle).font(.system(size: 13, weight: .semibold))
                                    Text(group.keeper.url)
                                    if !group.keeper.windowTitle.isEmpty {
                                        Text("In \(group.keeper.windowTitle)")
                                    }
                                }
                                .lineLimit(1)
                                Spacer()
                                Text(group.copies.count == 1 ? "1 extra copy" : "\(group.copies.count) extra copies")
                                    .foregroundStyle(.secondary)
                            }
                            .font(.system(size: 11))
                        }
                        .toggleStyle(.checkbox)
                        .help(group.keeper.url)
                    }
                }
            }
            .disabled(model.isClosingDuplicates)
            HStack {
                if model.isClosingDuplicates {
                    ProgressView().controlSize(.small)
                    Text("Closing duplicates…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close Selected Copies", role: .destructive, action: closeDuplicates)
                    .disabled(model.isClosingDuplicates || model.selectedDuplicateIDs.isEmpty)
            }
        }
    }

    private var scopePicker: some View {
        Picker("Search in", selection: $model.scope) {
            ForEach(SearchModel.Scope.allCases, id: \.self) { scope in
                Text(scope.rawValue).tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Search in")
        .frame(width: 232)
        .onChange(of: model.scope) { _, _ in fieldFocused = true }
    }

    private var emptyMessage: String {
        if model.scope == .chromeTabs && model.chromeStatus != .ready { return "No Chrome tabs to show" }
        let hasQuery = !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch model.scope {
        case .all: return hasQuery ? "No matches" : "No open windows or loaded tabs"
        case .windows: return hasQuery ? "No matching windows" : "No open windows"
        case .chromeTabs: return hasQuery ? "No matching Chrome tabs" : "No open Chrome tabs"
        }
    }

    private func totals(scroll: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            if let count = model.windowCount {
                Text(count == 1 ? "1 open window" : "\(count) open windows")
            }
            if let count = model.chromeTabCount {
                if model.windowCount != nil { Text("·").accessibilityHidden(true) }
                if count > 0 {
                    Button(count == 1 ? "1 Chrome tab" : "\(count) Chrome tabs") {
                        model.showChromeTabs()
                        if let id = model.selection { scroll.scrollTo(id, anchor: .top) }
                        fieldFocused = true
                    }
                    .buttonStyle(.link)
                    .help("Clear the search and jump to the Chrome tabs")
                } else {
                    Text("0 Chrome tabs")
                }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(minHeight: 14, alignment: .leading)
    }

    private func resultList(scroll: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(spacing: 3) {
                ForEach(model.results) { result in
                    row(result)
                }
            }
        }
        .onChange(of: model.selection, initial: true) { _, selection in
            if let selection { scroll.scrollTo(selection) }
        }
    }

    private func row(_ result: SearchResult) -> some View {
        let selected = model.selection == result.id
        return Button {
            select(result.id)
        } label: {
            HStack(spacing: 10) {
                icon(result)
                VStack(alignment: .leading, spacing: 3) {
                    Text(result.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(result.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.72))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if case .tab(let tab) = result, let count = model.tabsByWindow[tab.windowID] {
                    Text(count == 1 ? "1 tab" : "\(count) tabs")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel(count == 1 ? "1 tab in this Chrome window" : "\(count) tabs in this Chrome window")
                }
                Label(result.typeLabel, systemImage: result.typeIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                    .fixedSize()
                Image(systemName: "return")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .background(selected ? Color(red: 0.15, green: 0.25, blue: 0.41) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isOpeningTab)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func icon(_ result: SearchResult) -> some View {
        let image: NSImage? = switch result {
        case .window(let window): picker.icons[window.pid]
        case .tab: chromeIcon
        }
        return Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "macwindow").foregroundStyle(.secondary)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let message = model.message {
                Text(message).foregroundStyle(.secondary)
            } else if model.isOpeningTab {
                Text("Opening tab…").foregroundStyle(.secondary)
            } else if model.scope == .windows {
                Text("↑ ↓ Move    ↵ Switch").foregroundStyle(.secondary)
            } else {
                switch model.chromeStatus {
                case .notRunning:
                    Text("Open Chrome to search its tabs").foregroundStyle(.secondary)
                case .disabled:
                    Button("Enable Chrome Tabs", action: chromeAction).buttonStyle(.link)
                case .loading:
                    ProgressView().controlSize(.small)
                    Text("Loading Chrome tabs…").foregroundStyle(.secondary)
                case .ready:
                    Text("↑ ↓ Move    ↵ Switch").foregroundStyle(.secondary)
                case .permission:
                    Button("Allow Google Chrome in Automation Settings", action: chromeAction).buttonStyle(.link)
                case .unavailable:
                    Button("Retry loading Chrome tabs", action: chromeAction).buttonStyle(.link)
                }
            }
            Spacer(minLength: 0)
            if model.scope != .windows, model.chromeStatus == .ready, model.duplicateCount > 0 {
                Button("Review Duplicates (\(model.duplicateCount))", action: model.reviewDuplicates)
                    .buttonStyle(.link)
                    .disabled(model.isOpeningTab)
            }
            if !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(model.results.count == 1 ? "1 match" : "\(model.results.count) matches")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
        .frame(minHeight: 18)
    }
}
